//
//  Settings.swift
//  Quiz Server
//
//  Created by Ian Gray on 2025-10-24.
//  Copyright © 2025 Russell Joyce & Ian Gray. All rights reserved.
//

import SpriteKit
import AVFoundation


// MARK: - Settings

final class Settings {
	static let shared = Settings()
	private init() {}

	var debug: Bool = false

	/// True when the app was launched with QUIZ_MUTE set, as the end-to-end tests do.
	/// Fixed at launch: sounds are built when each scene is created, so it cannot change later.
	let muted = ProcessInfo.processInfo.environment["QUIZ_MUTE"] != nil
	
	/// The very first time the websocket connects, this is set to true and left true
	var websocketHasPreviouslyConnected = false
	
	/// Root of the cs-xmas-quiz checkout
	///  From this we read question files, music, video etc.
	///  and also look into the nodeserver to pull out the wiki corpus, geography files, and whatever other nonsense we put there
	var quizRoot: String = ""

	var questionsPath: String { path(under: "Questions") }
	var musicPath: String { path(under: "Questions/Music") }
	var uniquePath: String { path(under: "Questions/Unique") }
	var pointlessPath: String { path(under: "Questions/Pointless") }
	var onlyConnectPath: String { path(under: "Questions/OnlyConnect") }
	var categoriesPath: String { path(under: "Questions/Categories") }
	var geographyImagesPath: String { path(under: "nodeserver/static/geography") }
	var wikiCorpusPath: String { path(under: "nodeserver/static/wiki") }

	/// Empty while no root is set, which the loaders treat as "no questions"
	private func path(under relative: String) -> String {
		quizRoot.isEmpty ? "" : (quizRoot as NSString).appendingPathComponent(relative)
	}

	/// How many teams the controller window can actually drive
	static let maxTeams = 15

	var numTeams: Int = 14

	/// The screen the quiz display is shown on, and whether it runs windowed rather than
	/// taking that screen exclusively fullscreen
	var quizScreen: NSScreen?
	var windowedMode = true

	// MARK: Lights
	// Set from the Quiz Admin panel. Kept for as long as the app runs, not saved.

	/// Played on the LED string by every idle scene
	var idleStringAnimation = QuizWebSocket.StringAnimation.megamas
	/// Played on the LED string while a round is blank, waiting for a question or answer
	var questionStringAnimation = QuizWebSocket.StringAnimation.off
	/// Played on the desk trees by every idle scene
	var idleTreeAnimation = QuizWebSocket.TreeAnimation.megamasTrees
	/// Global brightness of every tree, 0-255, in every round. The firmware starts at 128.
	var treeBrightness = 128
}

// MARK: - Global enums
enum BuzzerType {
	case test
	case button
	case websocket
	case disabled
}

/// The controller's buzzer-related toggles, gathered up so that every round shares one `buzzerPressed` signature.
struct BuzzerOptions {
	var buzzcocksMode = false
	var buzzerQueueMode = false
	var quietMode = false
	var buzzerSounds = false
	var blankVideo = false
}

enum RoundType {
	case none
	case idle
	case idleCeefax
	case idleSnow
	case test
	case buzzers
	case music
	case trueFalse
	case timer
	case geography
	case text
	case numbers
	case scores
	case pointless
	case wavelength
	case multichoice
	case wikirace
	case onlyConnect
	case categories

	/// The idle rounds all light up as the Quiz Admin panel says
	var isIdle: Bool {
		switch self {
		case .idle, .idleCeefax, .idleSnow: return true
		default: return false
		}
	}

	/// Which view the teams' phones should show while this round is live.
	/// Sent as the argument of the "vi" command, so it must match a view name the client knows.
	var clientView: String {
		switch self {
		case .trueFalse:   return "higherlower"
		case .geography:   return "geo"
		case .text:        return "text"
		case .numbers:     return "numbers"
		case .pointless:   return "text"
		case .wavelength:  return "wavelength"
		case .multichoice: return "multi"
		case .wikirace:    return "wikirace"
		case .onlyConnect: return "onlyconnect"
		case .none, .idle, .idleCeefax, .idleSnow, .test, .buzzers, .music, .timer, .scores, .categories:
			return "buzzer"
		}
	}
}


// MARK: - Utils
final class Utils {
	
	static func createFilterPulse(upTime : TimeInterval, downTime : TimeInterval, filterNode : SKEffectNode, extraAction : SKAction? = nil, filterKey : String = "inputEV") -> SKAction {
		
		let exAc : SKAction = (extraAction == nil ? SKAction() : extraAction!)
		let restingEffects = filterNode.shouldEnableEffects
		
		let pulseupaction = SKAction.customAction(withDuration: upTime, actionBlock: {(node, time) -> Void in
			(node as! SKEffectNode).filter!.setValue((time*3), forKey: filterKey)
		})
		let pulsednaction = SKAction.customAction(withDuration: downTime, actionBlock: {(node, time) -> Void in
			(node as! SKEffectNode).filter!.setValue((downTime - time)*3, forKey: filterKey)
		})
		pulseupaction.timingMode = .easeInEaseOut
		pulsednaction.timingMode = .easeInEaseOut
		let pulseAction = SKAction.sequence([
			SKAction.run({ () -> Void in
				filterNode.shouldEnableEffects = true
				filterNode.shouldRasterize = false
			}),
			pulseupaction,
			exAc,
			pulsednaction,
			SKAction.run({ () -> Void in
				filterNode.shouldEnableEffects = restingEffects
				filterNode.shouldRasterize = true
			})
		])
		
		return pulseAction
	}
	

	/// Hue identifying a team: an equal slice of the wheel per team, team 0 red.
	static func teamHue(_ team: Int) -> CGFloat {
		let n = max(1, Settings.shared.numTeams)
		return CGFloat(team % n) / CGFloat(n)
	}

	/// A team's identifying colour. Saturation and brightness vary with the use
	static func teamColour(_ team: Int, saturation: CGFloat = 1.0, brightness: CGFloat = 1.0, alpha: CGFloat = 1.0) -> NSColor {
		return NSColor(calibratedHue: teamHue(team), saturation: saturation, brightness: brightness, alpha: alpha)
	}


	/// Lists the files in one of the question folders under the quiz repository
	/// - Parameter extensions: lowercased extensions to keep, or nil to keep every file.
	static func questionFiles(in path: String, extensions: Set<String>? = nil) -> [String] {
		guard !path.isEmpty else {
			return []
		}

		let files: [String]
		do {
			files = try FileManager.default.contentsOfDirectory(atPath: path)
		} catch {
			print("Error while enumerating files \(path): \(error.localizedDescription)")
			return []
		}

		return files.sorted().filter { file in
			guard !file.hasPrefix(".") else {
				return false
			}
			guard let extensions else {
				return true
			}
			return extensions.contains((file as NSString).pathExtension.lowercased())
		}
	}


	/// Reads one of the question files off disk, however it was saved.
	/// Looks for a UTF-16 byte order mark, if it isnt seen uses UTF-8, or then falls back to Windows-1252
	/// - Returns: the file's contents, or nil if it could not be read at all.
	static func readQuestionFile(_ path: String) -> String? {
		guard let data = FileManager.default.contents(atPath: path) else {
			print("Could not read question file '\(path)'")
			return nil
		}
		let marks: [(bom: [UInt8], encoding: String.Encoding)] = [
			([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)
		]
		for mark in marks where data.starts(with: mark.bom) {
			if let text = String(data: data.dropFirst(mark.bom.count), encoding: mark.encoding) {
				return text
			}
		}
		if let text = String(data: data, encoding: .utf8) {
			return text
		}
		for (encoding, name) in [(String.Encoding.windowsCP1252, "Windows-1252"), (.isoLatin1, "Latin-1")] {
			if let text = String(data: data, encoding: encoding) {
				print("Question file '\(path)' is not UTF-8, so has been read as \(name)")
				return text
			}
		}
		print("Could not read question file '\(path)'")
		return nil
	}


	/// The most characters a typed answer may have
	static let longestTypedAnswer = 60

	/// A typed answer as it arrives from a phone, made safe to show and to compare
	static func cleanTypedAnswer(_ input: String) -> String {
		var out = ""
		var spaced = true //So that leading spaces go
		for character in input {
			if character.isWhitespace {
				if !spaced { out.append(" ") }
				spaced = true
				continue
			}
			//A zero-width joiner holds an emoji sequence together, and means nothing anywhere else
			let emoji = character.unicodeScalars.contains { $0.value > 0x7F && $0.properties.isEmoji }
			var kept = String.UnicodeScalarView()
			var accents = 0
			for scalar in character.unicodeScalars {
				switch scalar.properties.generalCategory {
				case .control, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned:
					continue
				case .format where !(emoji && scalar.value == 0x200D):
					continue
				case .nonspacingMark, .enclosingMark, .spacingMark:
					accents += 1
					if accents > 3 { continue }
				default:
					break
				}
				kept.append(scalar)
			}
			if !kept.isEmpty {
				out.unicodeScalars.append(contentsOf: kept)
				spaced = false
			}
		}
		return String(out.prefix(longestTypedAnswer)).trimmingCharacters(in: .whitespaces)
	}

	static func sanitiseString(_ input : String) -> String {
		var str = input.lowercased()
		str = str.trimmingCharacters(in: .whitespacesAndNewlines)
		str = str.trimmingCharacters(in: .punctuationCharacters)
		str = str.trimmingCharacters(in: .symbols)
		str = str.replacingOccurrences(of: "\"", with: "")
		str = str.replacingOccurrences(of: "\'", with: "")
		str = str.replacingOccurrences(of: "-", with: " ")
		str = str.replacingOccurrences(of: "&", with: " ")
		str = str.replacingOccurrences(of: "(", with: "")
		str = str.replacingOccurrences(of: ")", with: "")
		return str
	}
	
	
	static func numberAsEmoji(_ n: Int) -> String {
		func conv(_ n: Int) -> String {
			switch n {
			case 0: return "0️⃣"
			case 1: return "1️⃣"
			case 2: return "2️⃣"
			case 3: return "3️⃣"
			case 4: return "4️⃣"
			case 5: return "5️⃣"
			case 6: return "6️⃣"
			case 7: return "7️⃣"
			case 8: return "8️⃣"
			case 9: return "9️⃣"
			default: return ""
			}
		}
		if n >= 10 {
			return conv(n/10) + conv(n%10)
		} else {
			return conv(n)
		}
	}
	
}

// MARK: - Extensions

// Extension to safely reload NSTableView data on main thread
extension NSTableView {
	func safeReloadData() {
		DispatchQueue.main.async {
			self.reloadData()
		}
	}
}

// Add a centrePoint convenience method
extension SKNode {
	var centrePoint: CGPoint {
		return CGPoint(x:self.frame.midX, y:self.frame.midY)
	}

	/// Loads an emitter from the named .sks file, positions it, and attaches it as a child.
	/// - Parameters:
	///   - configure: applied before the node is attached, for textures, colours,
	///     `numParticlesToEmit` and so on.
	///   - autoRemove: call `removeWhenDone()` once configured, so that finite bursts
	///     tidy themselves up. Pass false for continuous emitters whose lifetime the
	///     caller manages (by holding a reference and setting `particleBirthRate`).
	@discardableResult
	func addEmitter(named name: String,
					at position: CGPoint,
					zPosition: CGFloat,
					autoRemove: Bool = true,
					configure: ((SKEmitterNode) -> Void)? = nil) -> SKEmitterNode {
		let emitter = SKEmitterNode(fileNamed: name)!
		emitter.position = position
		emitter.zPosition = zPosition
		configure?(emitter)
		if autoRemove {
			emitter.removeWhenDone()
		}
		self.addChild(emitter)
		return emitter
	}
}

// Convenience to remove emitters when they are done
extension SKEmitterNode {
	func removeWhenDone() {
		if (self.numParticlesToEmit != 0) {
			let ttl = TimeInterval((CGFloat(self.numParticlesToEmit) / self.particleBirthRate) + (self.particleLifetime + (self.particleLifetimeRange / 2.0)))
			let removeAction = SKAction.sequence([SKAction.wait(forDuration: ttl), SKAction.removeFromParent()])
			self.run(removeAction)
		}
	}
}

// Linear interpolate colour
func lerp(a : CGFloat, b : CGFloat, fraction : CGFloat) -> CGFloat {
	return (b-a) * fraction + a
}

struct ColorComponents {
	var red = CGFloat(0)
	var green = CGFloat(0)
	var blue = CGFloat(0)
	var alpha = CGFloat(0)
}

// NSColour extension to use the ColorComponents struct
extension NSColor {
	func toComponents() -> ColorComponents {
		var components = ColorComponents()
		//getRed throws for a colour that is not already RGB, such as NSColor.white, which is grey
		let rgb = usingColorSpace(.genericRGB) ?? self
		rgb.getRed(&components.red, green: &components.green, blue: &components.blue, alpha: &components.alpha)
		return components
	}
}

// SKAction to transition colours
extension SKAction {
	static func colorTransitionAction(fromColor : NSColor, toColor : NSColor, duration : Double = 0.4) -> SKAction {
		return SKAction.customAction(withDuration: duration, actionBlock: { (node : SKNode!, elapsedTime : CGFloat) -> Void in
			let fraction = CGFloat(elapsedTime / CGFloat(duration))
			let startColorComponents = fromColor.toComponents()
			let endColorComponents = toColor.toComponents()
			let transColor = NSColor(red: lerp(a: startColorComponents.red, b: endColorComponents.red, fraction: fraction),
									 green: lerp(a: startColorComponents.green, b: endColorComponents.green, fraction: fraction),
									 blue: lerp(a: startColorComponents.blue, b: endColorComponents.blue, fraction: fraction),
									 alpha: lerp(a: startColorComponents.alpha, b: endColorComponents.alpha, fraction: fraction))
			(node as? SKShapeNode)?.fillColor = transColor
		}
		)
	}
}

// MARK: - Sound

enum Sound {
	/// A fire-and-forget sound effect, or a do-nothing action when muted.
	static func effect(_ name: String) -> SKAction {
		if Settings.shared.muted {
			return SKAction.wait(forDuration: 0)
		}
		return SKAction.playSoundFileNamed(name, waitForCompletion: false)
	}

	/// An `AVAudioPlayer` for `url`, silenced when muted. Nil if the file cannot be opened.
	static func player(contentsOf url: URL) -> AVAudioPlayer? {
		do {
			let player = try AVAudioPlayer(contentsOf: url)
			if Settings.shared.muted {
				player.volume = 0
			}
			return player
		} catch {
			print(error.localizedDescription)
			return nil
		}
	}
}
