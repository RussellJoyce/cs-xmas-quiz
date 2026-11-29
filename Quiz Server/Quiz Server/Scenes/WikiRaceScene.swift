//
//  WikiRaceScene.swift
//  Quiz Server
//
//  Created by Ian Gray on 2026-09-05.
//  Copyright © 2026 Russell Joyce & Ian Gray. All rights reserved.
//

import Foundation
import Cocoa
import SpriteKit

class WikiRaceScene: QuizScene {

	/// Where one team has got to.
	struct Progress {
		var title = ""
		var hops = 0
		var away = -1
		var finishedIn: Int?
		var hasStarted: Bool { return !title.isEmpty }
	}

	private(set) var progress = [Progress]()
	/// Teams from first to last, once the host has revealed the standings. Empty until then.
	private(set) var revealedOrder = [Int]()
	private var teamBoxes = [TeamAnswerNode]()
	private var participating = [Bool]()

	private let titleLabel = OutlinedLabelNode(text: "Wikirace", fontNamed: ".AppleSystemUIFontBold", fontSize: 44, fontColor: .white)
	private let targetLabel = OutlinedLabelNode(text: "", fontNamed: ".AppleSystemUIFontBold", fontSize: 72, fontColor: NSColor(calibratedRed: 0.27, green: 0.84, blue: 0.65, alpha: 1.0))

	private let blopSound = Sound.effect("blop")
	private let arrivedSound = Sound.effect("tada")

	var showDistance = false {
		didSet { refreshAll() }
	}

	private var startTitle = ""
	private var targetTitle = ""


	private var bg1, bg2, bg3 : SKEmitterNode?
	
	override func buildScene() {
		self.backgroundColor = NSColor(calibratedRed: 0.2, green: 0.5, blue: 0.6, alpha: 1.0)
		bg1 = addBokehBackground(replacing: bg1, textureName: "flare1", zPosition: 1, particleSpeedRange: 30)
		bg2 = addBokehBackground(replacing: bg2, textureName: "flare2", zPosition: 1, particleSpeedRange: 20)
		bg3 = addBokehBackground(replacing: bg3, textureName: "spark", zPosition: 1, particleSpeedRange: 20)

		titleLabel.position = CGPoint(x: self.centrePoint.x, y: self.size.height - 62)
		titleLabel.zPosition = 10
		self.addChild(titleLabel)

		targetLabel.position = CGPoint(x: self.centrePoint.x, y: self.size.height - 138)
		targetLabel.zPosition = 10
		self.addChild(targetLabel)

		reset()
	}

	// MARK: - Types and Structures
	
	struct WikiRacePuzzle {
		let start: Int
		let target: Int
		let startTitle: String
		let targetTitle: String
		let hops: Int
		let route: [String]
		/// A few more of the equally short routes, and how many there are altogether.
		/// Absent from puzzle files made before stage5 recorded them.
		var moreRoutes = [[String]]()
		var routeCount = 0.0
		/// Whatever the quizmaster wrote when picking it with tools/wiki/explore.js
		var note = ""
		var menuTitle: String {
			return "\(startTitle)  →  \(targetTitle)   (\(hops) hops)"
		}
	}
	
	struct WikiRaceStanding {
		let team: Int
		let rank: Int
		let finished: Bool
		let seconds: Int //When the team first got as close as `away`; its finishing time if it arrived
		let hops: Int //Where the team ended up
		let away: Int //The closest the team ever got. Zero for a team that arrived.
	}
	
	var raceTrails = [Int: [String]]()
	var raceStandings = [WikiRaceStanding]()
	var raceBestRoute = [String]()
	var puzzles = [WikiRacePuzzle]()
	
	// MARK: - Puzzles and Paths

	func loadPuzzles(from directory: String) {
		guard !directory.isEmpty else { return }
		let file = "\(directory)/puzzles.json"
		guard let data = FileManager.default.contents(atPath: file) else {return }

		guard let raw = try? JSONSerialization.jsonObject(with: data),
			  let rows = raw as? [[String: Any]] else {
			print("puzzles.json in \(directory) could not be read.")
			return
		}

		for row in rows {
			guard let start = row["start"] as? Int,
				  let target = row["target"] as? Int,
				  let startTitle = row["startTitle"] as? String,
				  let targetTitle = row["targetTitle"] as? String else { continue }
			let route = row["route"] as? [String] ?? []
			puzzles.append(WikiRacePuzzle(start: start, target: target, startTitle: startTitle, targetTitle: targetTitle, hops: row["hops"] as? Int ?? 0, route: route,
										  moreRoutes: row["moreRoutes"] as? [[String]] ?? [], routeCount: row["routeCount"] as? Double ?? 0,
										  note: row["note"] as? String ?? ""))
		}
	}
	
	func renderPath(for team : Int) -> String {
		var lines = [String]()

		let trail = raceTrails[team] ?? []
		if trail.isEmpty {
			lines.append("Team \(team + 1) has not moved yet.")
		} else {
			let hops = trail.count - 1
			lines.append("Team \(team + 1) — \(hops) hop\(hops == 1 ? "" : "s")")
			for (step, title) in trail.enumerated() {
				lines.append(step == 0 ? "     \(title)" : "  \(step). \(title)")
			}
		}

		if let standing = raceStandings.first(where: { $0.team == team }) {
			lines.append("")
			if standing.finished {
				lines.append("Arrived in \(timeString(standing.seconds)), placed \(standing.rank).")
			} else {
				lines.append("Did not arrive. Closest: \(standing.away) link\(standing.away == 1 ? "" : "s") away, first reached at \(timeString(standing.seconds)). Placed \(standing.rank).")
			}
		}
		return lines.joined(separator: "\n")
	}
	
	
	func shortestPath() -> String {
		var lines = [String]()
		if !raceBestRoute.isEmpty {
			lines.append("Shortest possible (\(raceBestRoute.count - 1) hops):")
			lines.append("  " + raceBestRoute.joined(separator: " → "))
		}
		return lines.joined(separator: "\n")
	}
	

	// MARK: - Round state

	/// Names the race on the display and resets data structures. Called when the host starts one.
	func setRace(start: String, target: String) {
		raceTrails.removeAll()
		raceStandings.removeAll()
		raceBestRoute.removeAll()
		
		//Every team starts on the same article
		for team in 0..<Settings.shared.numTeams {
			raceTrails[team] = [start]
		}
		
		showRace(start: start, target: target)
	}

	/// Puts the start and target up on the display without starting anything, so the host
	/// can introduce the race before the phones get it.
	func showRace(start: String, target: String) {
		startTitle = start
		targetTitle = target
		titleLabel.text = "From \(start) to..."
		targetLabel.text = target
		//Step down font size til it fits
		targetLabel.fontSize = 72
		while targetLabel.calculateAccumulatedFrame().width > self.size.width - 120 && targetLabel.fontSize > 32 {
			targetLabel.fontSize -= 4
		}
		resetTeams()
	}

	private func resetTeams() {
		revealedOrder = []
		progress = Array(repeating: Progress(), count: Settings.shared.numTeams)
		rebuildBoxes()
		refreshAll()
	}

	private struct RaceLayout {
		let boxWidth: Int
		let boxHeight: Int
		let fontSize: CGFloat
		let positions: [CGPoint]
	}

	/// Height kept clear at the top of the screen for the header.
	private static let headerHeight: CGFloat = 220

	private func raceLayout() -> RaceLayout {
		let teams = max(1, Settings.shared.numTeams)
		let perColumn = Int((Double(teams) / 2).rounded(.up))

		let top = self.size.height - WikiRaceScene.headerHeight
		let bottom: CGFloat = 60
		let rowSpacing = (top - bottom) / CGFloat(perColumn)

		//Boxes are wider than the other rounds' because article titles are much longer
		//than the answers those boxes were built for.
		let boxWidth = 680
		let boxHeight = Int(min(rowSpacing - 18, 110))

		var positions = [CGPoint]()
		for team in 0..<teams {
			let row = (team < perColumn) ? team : (team - perColumn)
			let side: CGFloat = (team < perColumn) ? -1 : 1
			positions.append(CGPoint(x: self.centrePoint.x + side * 480,
									 y: top - rowSpacing * (CGFloat(row) + 0.5)))
		}

		return RaceLayout(boxWidth: boxWidth, boxHeight: boxHeight,
						  fontSize: boxHeight >= 100 ? 38 : 32, positions: positions)
	}

	/// A team that has arrived keeps a recoloured box and a pile of spent emitters, and
	/// TeamAnswerNode owns its own labels, so the cheapest way back to a clean row is a new
	/// box in the same place rather than picking the old one apart.
	private func rebuildBoxes() {
		let layout = raceLayout()
		for box in teamBoxes {
			box.removeFromParent()
		}
		teamBoxes.removeAll()
		for team in 0..<Settings.shared.numTeams {
			let box = TeamAnswerNode(team: team, width: layout.boxWidth, height: layout.boxHeight,
									 position: layout.positions[team], fontSize: layout.fontSize,
									 showsRoundLabel: true, outlineColour: .black)
			box.zPosition = 1
			teamBoxes.append(box)
			self.addChild(box)
		}
	}


	// MARK: - Live updates

	/// A team has moved to another article. `away` is how many links it still has to go,
	/// which is only shown if the host has asked for it.
	func teamMoved(team: Int, title: String, hops: Int, away: Int) {
		guard team >= 0 && team < progress.count, isParticipating(team) else { return }
		guard progress[team].finishedIn == nil else { return }

		progress[team].title = title
		progress[team].hops = hops
		progress[team].away = away

		raceTrails[team, default: []].append(title)
		
		self.run(blopSound)
		QuizWebSocket.shared?.pulseTeamColour(team)
		refresh(team)
		teamBoxes[team].emphasise()
	}

	/// A team has reached the target. Its box gives up on the article title and says so.
	func teamArrived(team: Int, hops: Int, seconds: Int) {
		guard team >= 0 && team < progress.count, isParticipating(team) else { return }
		guard progress[team].finishedIn == nil else { return }

		progress[team].hops = hops
		progress[team].away = 0
		progress[team].finishedIn = seconds

		self.run(arrivedSound)
		QuizWebSocket.shared?.pulseTeamColourQuick(team)
		refresh(team)
		celebrate(team: team)
	}

	/// Fireworks over the box of a team that has just arrived, in their own colour.
	private func celebrate(team: Int) {
		guard team < teamBoxes.count else { return }
		let box = teamBoxes[team]
		let colour = Utils.teamColour(team)

		box.bgBox.fillColor = NSColor(calibratedRed: 0.15, green: 0.62, blue: 0.42, alpha: 0.95)
		box.guessLabel.fontColor = .white
		box.roundLabel.fontColor = NSColor(calibratedWhite: 0.85, alpha: 1.0)
		box.teamNoLabel.fontColor = .white

		box.addEmitter(named: "fireworks", at: CGPoint(x: 0, y: 0), zPosition: 20) {
			$0.particleColor = colour
			$0.particleColorSequence = nil
			$0.numParticlesToEmit = 260
		}
		box.addEmitter(named: "SparksUp", at: CGPoint(x: -(CGFloat(box.width) / 2) + 40, y: 0), zPosition: 21) {
			$0.particleColor = colour
			$0.particleColorSequence = nil
			$0.numParticlesToEmit = 180
		}

		//A bigger pop than a normal move, so an arrival is unmistakable across the room.
		let grow = SKAction.scale(to: 1.35, duration: 0.12)
		grow.timingMode = .easeOut
		let settle = SKAction.scale(to: 1.0, duration: 0.35)
		settle.timingMode = .easeIn
		box.run(SKAction.sequence([grow, settle]))
	}

	
	func raceStanding(team: Int, rank: Int, finished: Bool, secs: Int, hops: Int, away: Int) {
		let wr = WikiRaceStanding(team: team, rank: rank, finished: finished, seconds: secs, hops: hops, away: away)
		raceStandings.append(wr)
		refreshAll()
	}

	// MARK: - The reveal

	/// Moves every box to its place in the standings, first at the top of the left column and
	/// down from there, in the same grid the boxes stand in during the race. The order is the
	/// server's: closest the team ever got, ties to whoever got there first. Teams sitting
	/// this round out go to the end, and so does any team the server sent no standing for.
	func revealStandings() {
		guard !raceStandings.isEmpty else { return }
		let ranked = raceStandings.sorted { $0.rank < $1.rank }.map { $0.team }
			.filter { $0 >= 0 && $0 < teamBoxes.count }
		var order = [Int]()
		for team in ranked where !order.contains(team) { order.append(team) }
		for team in 0..<teamBoxes.count where !order.contains(team) { order.append(team) }
		order = order.filter { isParticipating($0) } + order.filter { !isParticipating($0) }
		revealedOrder = order

		showDistance = true
		self.run(blopSound)
		let layout = raceLayout()
		for (place, team) in order.enumerated() where place < layout.positions.count {
			//A short cascade down the standings, so the eye can follow the boxes moving
			let move = SKAction.move(to: layout.positions[place], duration: 0.9)
			move.timingMode = .easeInEaseOut
			teamBoxes[team].run(SKAction.sequence([SKAction.wait(forDuration: 0.06 * Double(place)), move]))
		}
	}

	// MARK: - Drawing a box

	private func refreshAll() {
		for team in 0..<min(progress.count, teamBoxes.count) {
			refresh(team)
		}
	}

	private func refresh(_ team: Int) {
		guard team < teamBoxes.count && team < progress.count else { return }
		let box = teamBoxes[team]
		let state = progress[team]

		box.resetTextSize()

		if let seconds = state.finishedIn {
			box.guessLabel.text = "🏁 Finished!"
			box.roundLabel.text = "\(state.hops) hop\(state.hops == 1 ? "" : "s") in \(timeString(seconds))"
			box.singleLabel.text = ""
			styleForReveal(team)
			return
		}

		box.guessLabel.text = state.hasStarted ? state.title : ""
		box.singleLabel.text = ""

		//var detail = "\(state.hops) hop\(state.hops == 1 ? "" : "s")    "
		var detail = ""
		if let standing = raceStandings.first(where: { $0.team == team }), standing.away >= 0 {
			//Once the race is over a team is scored on the closest it got, so that is what is shown
			if showDistance {
				detail += "Got to \(standing.away) away at \(timeString(standing.seconds))"
			}
		} else if showDistance && state.away >= 0 {
			detail += "\(state.away) away"
		}
		box.roundLabel.text = state.hasStarted ? detail : ""
		styleForReveal(team)
	}

	/// Once the standings are up the boxes are out of team order, so each says which team
	/// it is in words and takes the team's colour. Teams sitting the round out stay grey.
	private func styleForReveal(_ team: Int) {
		let box = teamBoxes[team]
		if !revealedOrder.isEmpty {
			box.labelAsTeam()
			if isParticipating(team) {
				box.fillWithTeamColour()
			}
		}
		shrinkToFit(box)
	}

	/// Some article titles are far longer than the answers these boxes were built for, and
	/// the line under them can be long too once it says how close the team got
	private func shrinkToFit(_ box: TeamAnswerNode) {
		let available = CGFloat(box.width) / 2 - box.guessLabel.position.x - 30
		var size = box.fontSize
		while box.guessLabel.frame.width > available && size > 18 {
			size -= 2
			box.setTextSize(size: size)
		}
		while box.roundLabel.frame.width > available && box.roundLabel.fontSize > 16 {
			box.roundLabel.fontSize -= 2
		}
	}

	private func timeString(_ seconds: Int) -> String {
		return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
	}


	// MARK: - QuizScene

	override func setParticipating(_ teams: [Bool]) {
		participating = teams
		for team in 0..<min(Settings.shared.numTeams, teamBoxes.count) {
			teamBoxes[team].setPlaying(isParticipating(team))
		}
		//setPlaying puts the plain colours back, which after the reveal are the wrong ones
		if !revealedOrder.isEmpty {
			refreshAll()
		}
	}

	private func isParticipating(_ team: Int) -> Bool {
		//Defaults to in, for the window before the controller has said anything
		return team < participating.count ? participating[team] : true
	}

	override func reset() {
		QuizWebSocket.shared?.waitingLights()
		startTitle = ""
		targetTitle = ""
		titleLabel.text = ""
		targetLabel.text = ""
		resetTeams()
		setParticipating(participating)
	}
}


// MARK: - Controller window

class WikiRacePanel: NSObject, RoundPanel {

	let round = RoundType.wikirace
	weak var host: ControllerWindowController!

	@IBOutlet weak var questionSelector: NSPopUpButton!
	@IBOutlet weak var teamSelector: NSPopUpButton!
	@IBOutlet weak var clockLabel: NSTextField!
	@IBOutlet weak var pathView: NSScrollView!
	@IBOutlet var pathViewText: NSTextView!
	@IBOutlet weak var showDistances: NSButton!
	@IBOutlet weak var showButton: NSButton!
	@IBOutlet weak var startButton: NSButton!
	@IBOutlet weak var endButton: NSButton!
	@IBOutlet weak var revealButton: NSButton!
	@IBOutlet var bestRouteText: NSTextView!

	private var raceStarted: Date?
	private var clockTimer: Timer?

	private var scene: WikiRaceScene { host.quizDisplay.wikiRaceScene }

	/// Asks the round to load the puzzles, then fills the two pickers from them
	func setUp() {
		scene.loadPuzzles(from: Settings.shared.wikiCorpusPath)

		questionSelector.removeAllItems()
		scene.puzzles.forEach { questionSelector.addItem(withTitle: $0.menuTitle) }
		questionSelector.selectItem(at: 0)
		questionSelectorChanged(questionSelector!)
		startButton.isEnabled = !scene.puzzles.isEmpty
		showButton.isEnabled = !scene.puzzles.isEmpty

		teamSelector.removeAllItems()
		for i in 0...Settings.maxTeams {
			teamSelector.addItem(withTitle: "Team \(i+1)")
		}
	}

	func tearDown() {
		clockTimer?.invalidate()
		clockTimer = nil
	}

	func reset(presenting: Bool) {
		end(self)
		clockTimer = nil
		raceStarted = nil
		clockLabel.stringValue = "0:00"
		endButton.isEnabled = false
		revealButton.isEnabled = false
		startButton.isEnabled = !scene.puzzles.isEmpty
		showButton.isEnabled = !scene.puzzles.isEmpty
		if presenting {
			questionSelector.selectItem(at: 0)
		}
	}

	/// A race has started and its standings are not yet on screen. A reset mid-race ends it for everyone.
	var resetDiscardsWork: Bool { raceStarted != nil && scene.revealedOrder.isEmpty }

	/// Only the display changes: the phones and the server know nothing until Start Race.
	@IBAction func show(_ sender: Any) {
		let index = questionSelector.indexOfSelectedItem
		guard (index >= 0 && index < scene.puzzles.count) else { return }
		let p = scene.puzzles[index]
		scene.showRace(start: p.startTitle, target: p.targetTitle)
	}

	@IBAction func start(_ sender: Any) {
		let index = questionSelector.indexOfSelectedItem
		guard (index >= 0 && index < scene.puzzles.count) else { return }
		let p = scene.puzzles[index]
		scene.setRace(start: p.startTitle, target: p.targetTitle)
		scene.showDistance = showDistances.state == .on

		beginClock()
		host.pushTeamParticipation()
		host.send(.startRace(from: p.start, to: p.target))
		refreshPath()
		endButton.isEnabled = true
		revealButton.isEnabled = false
		//Either would wipe the boxes on the display while the server carries on with the race
		startButton.isEnabled = false
		showButton.isEnabled = false
	}

	@IBAction func end(_ sender: Any) {
		//The server freezes every client, works out the standings and sends them back as "wd" rows, and a "wt" trail per team
		host.send(.endRace)
		clockTimer?.invalidate()
		startButton.isEnabled = !scene.puzzles.isEmpty
		showButton.isEnabled = !scene.puzzles.isEmpty
	}

	func standingsArrived() {
		revealButton.isEnabled = raceStarted != nil
	}

	@IBAction func reveal(_ sender: Any) {
		scene.revealStandings()
	}

	@IBAction func showDistanceChanged(_ sender: Any) {
		scene.showDistance = showDistances.state == .on
	}

	@IBAction func teamSelectorChanged(_ sender: Any) {
		refreshPath()
	}

	@IBAction func questionSelectorChanged(_ sender: Any) {
		let index = questionSelector.indexOfSelectedItem
		guard (index >= 0 && index < scene.puzzles.count) else { return }
		bestRouteText.string = WikiRacePanel.describeRoutes(scene.puzzles[index])
	}

	/// The note, if any, then every shortest route the puzzle file records, one paragraph each
	static func describeRoutes(_ p: WikiRaceScene.WikiRacePuzzle) -> String {
		var lines = [String]()
		if !p.note.isEmpty {
			lines += [p.note, ""]
		}
		let routes = [p.route] + p.moreRoutes
		if p.routeCount > Double(routes.count) {
			let total = p.routeCount < 1e6 ? String(Int(p.routeCount)) : String(format: "%.1f million", p.routeCount / 1e6)
			lines += ["\(total) shortest routes of \(p.hops) hops. \(routes.count) of them:", ""]
		} else if routes.count > 1 {
			lines += ["All \(routes.count) shortest routes of \(p.hops) hops:", ""]
		}
		lines.append(routes.map { $0.joined(separator: " → ") }.joined(separator: "\n\n"))
		return lines.joined(separator: "\n")
	}

	/// The clock is not tracked by the round, because it is purely decorative for the quizmaster who ends the race manually
	private func beginClock() {
		clockTimer?.invalidate()
		raceStarted = Date()
		clockLabel.stringValue = "0:00"
		clockTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
			guard let self = self, let started = self.raceStarted else { return }
			let seconds = Int(Date().timeIntervalSince(started))
			self.clockLabel.stringValue = "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
		}
	}

	func refreshPath() {
		let team = teamSelector.indexOfSelectedItem
		guard team >= 0 else { return }
		pathViewText.string = scene.renderPath(for: team)
	}
}
