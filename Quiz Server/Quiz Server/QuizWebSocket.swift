//
//  QuizWebSocket.swift
//  Quiz Server
//
//  Replaces Starscream WebSocket + LEDWebSocket extension with native URLSessionWebSocketTask.
//

import Foundation

protocol QuizWebSocketDelegate: AnyObject {
	func webSocketDidConnect()
	func webSocketDidDisconnect()
	func webSocket(didReceive message: QuizMessage)
}

class QuizWebSocket: NSObject, URLSessionWebSocketDelegate {

	static var shared: QuizWebSocket?

	weak var delegate: QuizWebSocketDelegate?

	private enum ConnectionState {
		case disconnected
		case connecting
		case connected
	}

	private let url: URL
	private var session: URLSession!
	private var task: URLSessionWebSocketTask?
	private var state: ConnectionState = .disconnected
	private var reconnectScheduled = false
	private var pingTimer: Timer?
	private var connectWatchdog: Timer? //Add a watchdog so that connecting can be aborted and retried
	private var intentionalDisconnect = false
	private let connectTimeout: TimeInterval = 10.0

	var isConnected: Bool { state == .connected && task != nil }

	/// The trees on USB. Every tree command goes to them as well as to the node server (for
	/// trees on WiFi), and to them even while the node server is not connected.
	let trees = TreeLink()

	init(url: URL) {
		self.url = url
		super.init()
		self.session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
	}

	/// True only for the task we are currently using.
	/// Deals with callbacks from old connections
	private func isCurrent(_ candidate: URLSessionTask?) -> Bool {
		guard let candidate = candidate, let current = task else { return false }
		return candidate === current
	}

	func connect() {
		guard state == .disconnected else { return }
		state = .connecting
		intentionalDisconnect = false
		task = session.webSocketTask(with: url)
		startConnectWatchdog()
		task?.resume()
	}

	func disconnect() {
		intentionalDisconnect = true
		stopPing()
		stopConnectWatchdog()
		task?.cancel(with: .goingAway, reason: nil)
		task = nil
		state = .disconnected
	}

	/// Send a text message, silently dropping it if not connected.
	/// Sends one quiz command. The LED commands below build their own wire strings; every
	/// other outbound message goes through `QuizCommand` so the vocabulary lives in one file.
	func send(_ command: QuizCommand) {
		send(command.wire)
	}

	/// Private, so every outbound message has to go through `QuizCommand` or one of the
	/// LED helpers below rather than being spelled out at the call site.
	private func send(_ text: String) {
		//Any other string command replaces the waiting animation; the team count does not show
		if text.hasPrefix("le") && !text.hasPrefix("len") {
			stringIsWaiting = false
		}
		sendToUSBTrees(text)
		guard state == .connected, let current = task else { return }
		current.send(.string(text)) { [weak self] error in
			guard let self = self, let error = error else { return }
			print("WebSocket send error: \(error.localizedDescription)")
			guard self.isCurrent(current) else { return }
			self.handleConnectionLost()
		}
	}

	/// The tree commands, "lt" + command, and the team count, "len", which the node server
	/// also forwards to the trees. Not "ltu", the firmware update over WiFi: a tree on USB has
	/// its WiFi off, and is flashed by USB instead.
	private func sendToUSBTrees(_ text: String) {
		if text.hasPrefix("lt") {
			let command = String(text.dropFirst(2))
			if command != "u" { trees.send(command) }
		} else if text.hasPrefix("len") {
			trees.send(String(text.dropFirst(2)))
		}
	}

	// MARK: - URLSessionWebSocketDelegate

	func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
		guard isCurrent(webSocketTask) else {
			print("websocket ignoring open from a stale task")
			webSocketTask.cancel(with: .abnormalClosure, reason: nil)
			return
		}
		state = .connected
		reconnectScheduled = false
		stopConnectWatchdog()
		print("websocket is connected")
		delegate?.webSocketDidConnect()
		listenForMessages()
		startPing()
	}

	func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
		let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "unknown"
		print("websocket is disconnected: \(reasonStr) with code: \(closeCode.rawValue)")
		guard isCurrent(webSocketTask) else { return }
		handleConnectionLost()
	}

	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
		// `task` here is the parameter, not the property.
		if let error = error {
			print("websocket encountered an error: \(error.localizedDescription)")
		}
		guard isCurrent(task) else { return }
		handleConnectionLost()
	}

	// MARK: - Private

	private func handleConnectionLost() {
		guard state != .disconnected else { return }
		stopPing()
		stopConnectWatchdog()
		state = .disconnected
		task = nil
		delegate?.webSocketDidDisconnect()
		if !intentionalDisconnect {
			scheduleReconnect()
		}
	}

	/// Unconditional return to a known state
	private func forceReset(_ why: String) {
		print("WebSocket forcing a reset: \(why)")
		stopPing()
		stopConnectWatchdog()
		task?.cancel(with: .abnormalClosure, reason: nil)
		task = nil
		let wasConnected = (state == .connected)
		state = .disconnected
		if wasConnected {
			delegate?.webSocketDidDisconnect()
		}
		if !intentionalDisconnect {
			scheduleReconnect()
		}
	}

	private func listenForMessages() {
		guard let current = task else { return }
		current.receive { [weak self] result in
			// Once this task is no longer ours, stop reading from it and stop reporting it
			guard let self = self, self.isCurrent(current) else { return }
			switch result {
			case .success(.string(let text)):
				//Decoding happens here
				if let message = QuizMessage(text) {
					self.delegate?.webSocket(didReceive: message)
				} else {
					print("Unknown message: " + text)
				}
				self.listenForMessages()
			case .success(.data(_)):
				self.listenForMessages()
			case .failure(let error):
				print("WebSocket receive error: \(error.localizedDescription)")
				self.handleConnectionLost()
			@unknown default:
				self.listenForMessages()
			}
		}
	}

	private func scheduleReconnect() {
		guard !reconnectScheduled else { return }
		reconnectScheduled = true
		DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
			guard let self = self else { return }
			self.reconnectScheduled = false
			self.connect()
		}
	}

	private func startPing() {
		stopPing()
		pingTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
			guard let self = self else { return }

			if self.state == .connected && self.task == nil {
				self.forceReset("connected with no task")
				return
			}

			guard self.state == .connected, let current = self.task else { return }
			current.sendPing { [weak self] error in
				guard let self = self, let error = error else { return }
				print("WebSocket ping failed: \(error.localizedDescription)")
				guard self.isCurrent(current) else { return }
				self.handleConnectionLost()
			}
		}
	}

	/// Gives up on a connection attempt that never finished
	private func startConnectWatchdog() {
		stopConnectWatchdog()
		connectWatchdog = Timer.scheduledTimer(withTimeInterval: connectTimeout, repeats: false) { [weak self] _ in
			guard let self = self, self.state == .connecting else { return }
			self.forceReset("connect timed out after \(self.connectTimeout)s")
		}
	}

	private func stopConnectWatchdog() {
		connectWatchdog?.invalidate()
		connectWatchdog = nil
	}

	private func stopPing() {
		pingTimer?.invalidate()
		pingTimer = nil
	}

	// MARK: - LED Commands
	// Some commands also send their equivalent to the trees, some do not.

	func ledsOff() {
		send("lea00")
		treeAnimation(.off)
	}

	func megamas() {
		send("lea01")
		treeAnimation(.megamasTrees)
	}

	/// Only used while a question runs with no timer; the trees chase instead
	func timertwinkle() {
		send("lea02")
		treeAnimation(.chase)
	}

	/// A slow, dim amber wave travelling along the strip
	func swell() {
		send("lea03")
	}

	/// A mostly dark strip with a few warm glows rising and fading
	func embers() {
		send("lea04")
	}

	/// A string of old coloured incandescent bulbs, a few of them flashing
	func oldChristmasLights() {
		send("lea05")
	}

	/// The string's canned animations, numbered as the LED protocol has them (see quizleds/src/string/web.cpp)
	enum StringAnimation: Int {
		case off = 0, megamas, timerTwinkle, swell, embers, oldLights
	}

	/// One of the canned animations on the string only
	func stringAnimation(_ animation: StringAnimation) {
		send("lea" + String(format: "%02d", animation.rawValue))
	}

	/// The idle animations chosen on the Quiz Admin panel, on both the string and the trees
	func idleLights() {
		stringAnimation(Settings.shared.idleStringAnimation)
		treeAnimation(Settings.shared.idleTreeAnimation)
	}

	/// True while the string shows the waiting animation, so that a new choice on the Quiz
	/// Admin panel can replace it. Cleared by any later string command.
	private(set) var stringIsWaiting = false

	/// A round gone blank, waiting for a question or an answer: the string plays the animation
	/// chosen on the Quiz Admin panel (which may be off) and the trees go dark
	func waitingLights() {
		stringAnimation(Settings.shared.questionStringAnimation)
		treeAnimation(.off)
		stringIsWaiting = true
	}

	/// Trigger a random buzzer animation for team (0-based)
	func buzz(team: Int) {
		if team >= 0 && team < 50 {
			send("leb" + String(format: "%02d", team))
		}
		treeBuzz(team: team)
	}

	/// Set leds to an R G B colour (0-255)
	func setColour(r: UInt8, g: UInt8, b: UInt8) {
		send("lec" + String(format: "%03d", r) + String(format: "%03d", g) + String(format: "%03d", b))
	}

	/// Tell the leds how many teams to share the hue wheel between, to match Utils.teamHue
	func setTeamCount(_ count: Int) {
		if count >= 1 && count < 100 {
			send("len" + String(format: "%02d", count))
		}
	}

	/// Set leds to the colour of a specified team (0-based)
	func setTeamColour(_ team: Int) {
		if team >= 0 && team < 50 {
			send("let" + String(format: "%02d", team))
		}
		treeTeamColour(team)
	}

	/// Megamas on the string drifts towards the team's colour; the trees pulse it over their own Megamas
	func setTargetTeam(_ team: Int) {
		if team >= 0 && team < 50 {
			send("lee" + String(format: "%02d", team))
		}
		treePulseTeamColour(team)
	}

	func pulseWhite() {
		send("lep00")
		treePulseWhite()
	}

	func pulseRed() {
		send("lep01")
		treePulseRed()
	}

	func pulseGreen() {
		send("lep02")
		treePulseGreen()
	}

	/// Pulse leds the colour of a specified team (0-based)
	func pulseTeamColour(_ team: Int) {
		if team >= 0 && team < 50 {
			send("leq" + String(format: "%02d", team))
		}
		treePulseTeamColour(team)
	}

	/// Pulse leds the colour of a specified team (0-based) quickly
	func pulseTeamColourQuick(_ team: Int) {
		if team >= 0 && team < 50 {
			send("leq" + String(format: "%02d", team + 50))
		}
		treePulseTeamColour(team, quick: true)
	}

	/// Set music levels on LEDs
	func setMusicLevels(leftAvg: Int, leftPeak: Int, rightAvg: Int, rightPeak: Int) {
		send("lem" + String(format: "%03d", leftAvg) + String(format: "%03d", leftPeak) + String(format: "%03d", rightAvg) + String(format: "%03d", rightPeak))
	}

	/// Set the leds to a value from 0 to NUM_LEDS. String only: the wavelength sweep uses this
	/// as a bar filling up, which is no countdown. See `countdown(_:)`.
	func setCounterValue(_ val: Int) {
		send("ler" + String(format: "%03d", val))
	}

	/// A countdown on both
	func countdown(_ val: Int) {
		setCounterValue(val)
		if val > 0 {
			treeCountdown(percent: max(1, val / 2))
		} else {
			treeAnimation(.off)
		}
	}

	/// The trees' ambient animations, numbered as their protocol has them (see quizleds/src/tree/tree_main.cpp)
	enum TreeAnimation: Int {
		case off = 0, twinkle, rainbow, candle, roomWave, chase, megamasBlocks, megamasTrees, treeOrder
	}

	func treeAnimation(_ animation: TreeAnimation) {
		send("lta" + String(format: "%02d", animation.rawValue))
	}

	/// Spin up in a team's colour and hold it. Trees start one after another. Team is 0-based.
	func treeBuzz(team: Int) {
		if team >= 0 && team < 50 {
			send("ltb" + String(format: "%02d", team))
		}
	}

	func treeColour(r: UInt8, g: UInt8, b: UInt8) {
		send("ltc" + String(format: "%03d", r) + String(format: "%03d", g) + String(format: "%03d", b))
	}

	/// Team is 0-based
	func treeTeamColour(_ team: Int) {
		if team >= 0 && team < 50 {
			send("ltt" + String(format: "%02d", team))
		}
	}

	/// Ring filled to a percentage, green to red, flashing red at 0
	func treeCountdown(percent: Int) {
		send("ltk" + String(format: "%03d", max(0, min(100, percent))))
	}

	/// Pulses fade in and out over whatever the trees were showing
	func treePulseWhite() { send("ltp00") }
	func treePulseRed() { send("ltp01") }
	func treePulseGreen() { send("ltp02") }

	/// Team is 0-based
	func treePulseTeamColour(_ team: Int, quick: Bool = false) {
		if team >= 0 && team < 50 {
			send("ltq" + String(format: "%02d", quick ? team + 50 : team))
		}
	}

	/// A white flash that ripples across the trees, `stepMs` apart
	func treeWave(stepMs: Int = 100) {
		send("ltw" + String(format: "%03d", max(0, min(999, stepMs))))
	}

	/// Global brightness of every tree, 0-255
	func treeBrightness(_ value: Int) {
		send("ltg" + String(format: "%03d", max(0, min(255, value))))
	}
}
