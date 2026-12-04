//
//  GeographyScene.swift
//  Quiz Server
//
//  Created by Russell Joyce on 28/11/2016.
//  Copyright © 2016 Russell Joyce & Ian Gray. All rights reserved.
//

import Cocoa
import SpriteKit

class GeographyScene: QuizScene {
	
	var answering = false
	var teamguesses : [(x : Int, y: Int)?] = []

	var teamStrip: TeamStripNode!
	/// Which teams are in this question, from the controller's team checkboxes.
	/// Does not actually affect any logic, just the display
	private var participating = [Bool]()

	let text = SKLabelNode(fontNamed: ".AppleSystemUIFontBold")
	let mainImage = SKSpriteNode(imageNamed: "geostart")
	let answersText = SKLabelNode(fontNamed: ".AppleSystemUIFontBold")
	
	var geogReveal = -1
	
	override func buildScene() {
		let bgImage = addBackground(imageNamed: "snowflakes-background")

		mainImage.position = CGPoint(x: 150, y: 50.0)
		mainImage.size.width = 1300.0
		mainImage.size.height = 867.0
		mainImage.zPosition = 1.0
		bgImage.addChild(mainImage)
		
		let border = SKShapeNode(rect: mainImage.frame)
		border.fillColor = NSColor.clear
		border.strokeColor = NSColor.black
		border.lineWidth = 5
		border.zPosition = 1000.0
		bgImage.addChild(border)
		
		text.fontSize = 70
		text.fontColor = NSColor.black
		text.horizontalAlignmentMode = .left
		text.verticalAlignmentMode = .baseline
		text.zPosition = 6.0
		text.position = CGPoint(x: 50, y: 220)
		text.numberOfLines = 0
		
		answersText.fontSize = 55
		answersText.fontColor = NSColor.black
		answersText.horizontalAlignmentMode = .left
		answersText.verticalAlignmentMode = .top
		answersText.zPosition = 6.0
		answersText.position = CGPoint(x: 50, y: self.frame.height - 100)
		answersText.numberOfLines = 10

		
		self.addChild(text)
		self.addChild(answersText)

		teamStrip = TeamStripNode(mode: .remaining, width: self.size.width,
								  timing: TeamStripNode.Timing(fadeIn: 0,
															   popScale: 1.25,
															   popDuration: 0.2,
															   colourDelay: 0,
															   colourDuration: 0.4,
															   fadeDelay: 0.8,
															   fadeOut: 1.0))
		self.addChild(teamStrip)

		reset() //Will set up the teamStrip
	}


	override func setParticipating(_ teams: [Bool]) {
		participating = teams
		refreshStrip()
	}

	private func isParticipating(_ team: Int) -> Bool {
		return team < participating.count ? participating[team] : true
	}

	private func refreshStrip() {
		teamStrip.setLit { team in
			isParticipating(team) && (team < teamguesses.count ? teamguesses[team] == nil : true)
		}
	}
	
	/// The image the round sits on when no question is up. The phones load it by name, and the
	/// node server finds it in nodeserver/static/geography when the questions folder has none;
	/// the main display uses the bundled "geostart" asset for this state.
	static let startImage = "start.jpg"

	/// What the question picker will offer from the geography folder.
	static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif"]

	/// Shows one image from the geography folder, named as the host picked it.
	func setQuestion(file: String) {
		let imagePath = "\(Settings.shared.geographyPath)/\(file)"
		if let image = NSImage(contentsOfFile: imagePath) {
			mainImage.texture = SKTexture(image: image)
		}
		else {
			print("Geography: could not load \(imagePath)")
			mainImage.texture = SKTexture(imageNamed: "geostart")
		}
	}
	
	
	func percentToCoords(coord : (x: Int, y: Int)) -> CGPoint {
		let vx = Double(mainImage.size.width) * Double(coord.x) / 100
		let vy = Double(mainImage.size.height) * Double(coord.y) / 100
		return CGPoint(x: CGFloat(vx) - CGFloat(mainImage.size.width / 2), y: -(CGFloat(vy) - CGFloat(mainImage.size.height / 2)))
	}
	
	
	func addSplash(point : CGPoint, col : NSColor) {
		mainImage.addEmitter(named: "location", at: point, zPosition: 10.0) {
			$0.particleColor = col
			$0.particleColorSequence = nil
			$0.particleSpeed = 150
			$0.particleBirthRate = 4000
			$0.numParticlesToEmit = 2000
		}
	}
	
	func addPositionMarker(point: CGPoint, col: NSColor, team: Int) {
		mainImage.addEmitter(named: "location", at: point, zPosition: 10.0, autoRemove: false) {
			$0.particleColor = col
			$0.particleColorSequence = nil
		}

		if team > 0 && team <= 19 {
			mainImage.addEmitter(named: "locationnumber", at: point, zPosition: 9.0, autoRemove: false) {
				$0.particleTexture = SKTexture(imageNamed: "number\(team)")
			}
		}
	}
	
	
	var sorted : [(d : Double, team : Int)] = []
	
	func showWinner(answerx: Int, answery: Int) {
		if(answerx > 100 || answery > 100) {
			return;
		}
		
		if answering == false {
			answering = true;
			mainImage.removeAllChildren()
			
			var distances : [(d : Double, team : Int)] = []
			for i in 0 ..< teamguesses.count {
				if let g = teamguesses[i], isParticipating(i) {
					
					let dx = abs(g.x - answerx)
					let dy = abs(g.y - answery)
					let dist : Double = sqrt(Double(dx*dx + dy*dy))
					
					distances += [(d: dist, team: i)]
				}
			}
			sorted = distances.sorted(by: {$0.d < $1.d})

			geogReveal = sorted.count - 1
			
			
			let homecoords = percentToCoords(coord: (x: answerx, y: answery))
			mainImage.addEmitter(named: "locationstar", at: homecoords, zPosition: 5.0, autoRemove: false)
			
			addPositionMarker(point: homecoords, col: NSColor(calibratedHue: 0.0, saturation: 0.0, brightness: 0.0, alpha: 1.0), team: 0)
			addPositionMarker(point: homecoords, col: NSColor(calibratedHue: 0.0, saturation: 0.0, brightness: 1.0, alpha: 1.0), team: 0)
			addSplash(point: homecoords, col: NSColor(calibratedHue: 0.0, saturation: 0.0, brightness: 1.0, alpha: 1.0))
			
			text.fontSize = 70
			text.text = "The answer is..."
		} else {
			if geogReveal >= 0 && geogReveal < sorted.count {
				teamAnswer(id: sorted[geogReveal].team, order: geogReveal + 1)
				geogReveal -= 1
			}
		}
	}
	
	func teamAnswer(id : Int, order : Int) {

		if(order == sorted.count) {
			text.text = ""
			answersText.text = Utils.numberAsEmoji(order) + ": Team " + String(id + 1) + "\n"
		} else {
			if(order == 1) {
				answersText.text! += Utils.numberAsEmoji(order) + ": Team " + String(id + 1) + " ⭐️\n"
			} else if(order <= 3) {
				answersText.text! += Utils.numberAsEmoji(order) + ": Team " + String(id + 1) + " 🎉\n"
			} else if(order <= sorted.count / 2) {
				answersText.text! += Utils.numberAsEmoji(order) + ": Team " + String(id + 1) + " 👍\n"
			} else {
				answersText.text! += Utils.numberAsEmoji(order) + ": Team " + String(id + 1) + "\n"
			}
		}
		
		if teamguesses[id] != nil {
			let teampos = percentToCoords(coord : (
				x: (teamguesses[id]?.x)!,
				y: (teamguesses[id]?.y)!
			))
			let pcol = Utils.teamColour(id)
			
			addPositionMarker(point: teampos, col: pcol, team: id+1)
			addSplash(point: teampos, col: pcol)
		} else {
			print("ERROR teamguesses[team.id] is nil")
		}
	}
	
	
	
	/// `x` and `y` are percentages across and down the map
	func teamAnswered(team: Int, x: Int, y: Int) {
		//The page clamps its guesses to the map, but a hand-made one need not be
		guard (0...100).contains(x) && (0...100).contains(y) else {
			print("Geography guess off the map from team \(team + 1): \(x), \(y)")
			return
		}
		if !answering {
			print("Team: " + String(team) + " X: " + String(x) + " Y: " + String(y))
			var firstAnswer = false
			if(team < teamguesses.count) {
				firstAnswer = (teamguesses[team] == nil)
				teamguesses[team] = (x, y)
			}
			if firstAnswer && isParticipating(team) {
				teamStrip.trigger(team: team)
			}
			QuizWebSocket.shared?.pulseTeamColour(team)
		}
	}


	override func reset() {
		QuizWebSocket.shared?.waitingLights()
		answering = false
		teamguesses = []
		for _ in 0 ..< Settings.shared.numTeams {
			teamguesses += [nil]
		}
		refreshStrip()
		text.text = ""
		answersText.text = ""
		mainImage.removeAllChildren()
		mainImage.texture = SKTexture(imageNamed: "geostart")
	}
}


// MARK: - Controller window

class GeographyPanel: NSObject, RoundPanel, NSTextFieldDelegate {

	let round = RoundType.geography
	weak var host: ControllerWindowController!

	@IBOutlet weak var answerX: NSTextField!
	@IBOutlet weak var answerY: NSTextField!
	@IBOutlet weak var questionSelector: NSPopUpButton!
	@IBOutlet weak var preview: GeographyPreviewView!

	/// The image the phones are currently showing (which is not the same as the one selected in `questionSelector`)
	private var currentImage = GeographyScene.startImage

	private var scene: GeographyScene { host.quizDisplay.geographyScene }

	/// Where on each image the answer is, by image file name, as `answersFile` gives them
	private var answers = [String: (x: Int, y: Int)]()

	/// Sits beside the images, one line for each: "geo1.jpg: 42, 63", with x and y as
	/// percentages of the image from its top left, and anything after a # ignored
	static let answersFile = "answers.txt"

	func setUp() {
		//The start image is the round's blank state, not a question
		let images = Utils.questionFiles(in: Settings.shared.geographyPath, extensions: GeographyScene.imageExtensions)
			.filter { $0 != GeographyScene.startImage }
		images.forEach { questionSelector.addItem(withTitle: $0) }

		answers = GeographyPanel.loadAnswers(from: Settings.shared.geographyPath)
		for file in images where answers[file] == nil {
			print("Geography: \(GeographyPanel.answersFile) has no answer for \(file)")
		}
		for file in answers.keys.sorted() where !images.contains(file) {
			print("Geography: \(GeographyPanel.answersFile) has an answer for \(file), but there is no such image")
		}
		updatePreview()
	}

	/// Reads the answers file in `folder`, saying in the log what it could not make sense of.
	static func loadAnswers(from folder: String) -> [String: (x: Int, y: Int)] {
		guard !folder.isEmpty else {
			return [:]
		}
		let path = (folder as NSString).appendingPathComponent(answersFile)
		guard FileManager.default.fileExists(atPath: path) else {
			print("Geography: no \(answersFile) in \(folder), so every answer must be typed in")
			return [:]
		}
		guard let text = Utils.readQuestionFile(path) else {
			return [:]
		}

		var found = [String: (x: Int, y: Int)]()
		for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
			let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
				.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
			if line.isEmpty {
				continue
			}
			let complain = { (why: String) in print("Geography: \(answersFile) line \(index + 1), '\(raw)': \(why)") }

			//The last colon, as a file name could have one in
			guard let colon = line.lastIndex(of: ":") else {
				complain("expected 'image: x, y'")
				continue
			}
			let file = line[..<colon].trimmingCharacters(in: .whitespaces)
			let numbers = line[line.index(after: colon)...].split(separator: ",")
				.map { Int($0.trimmingCharacters(in: .whitespaces)) }
			guard !file.isEmpty, numbers.count == 2, let x = numbers[0], let y = numbers[1] else {
				complain("expected 'image: x, y', with x and y whole numbers")
				continue
			}
			guard (0...100).contains(x), (0...100).contains(y) else {
				complain("x and y are percentages, so must be from 0 to 100")
				continue
			}
			if found[file] != nil {
				complain("\(file) already has an answer, so this one replaces it")
			}
			found[file] = (x: x, y: y)
		}
		return found
	}

	/// `GeographyScene.reset()` always returns the main display to the start image
	func reset(presenting: Bool) {
		if presenting && questionSelector.numberOfItems > 0 {
			questionSelector.selectItem(at: 0)
		}
		updatePreview()
		currentImage = GeographyScene.startImage
		host.send(.geographyImage(currentImage))
	}

	var clientRoundState: [ClientState] { [.geographyImage(currentImage)] }

	@IBAction func questionSelected(_ sender: Any) {
		updatePreview()
	}

	@IBAction func startQuestion(_ sender: Any) {
		guard let file = questionSelector.selectedItem?.title else {
			print("Geography: no image selected")
			return
		}
		host.enterRound(.geography, presenting: false)
		currentImage = file
		host.send(.geographyImage(file))
		scene.setQuestion(file: file)
	}

	@IBAction func showWinner(_ sender: Any) {
		scene.showWinner(answerx: Int(answerX.intValue), answery: Int(answerY.intValue))
	}

	/// Reloads the preview from the selected file, and puts its answer in the boxes
	private func updatePreview() {
		let file = questionSelector.selectedItem?.title
		if let file {
			preview.image = NSImage(contentsOfFile: "\(Settings.shared.geographyPath)/\(file)")
		} else {
			preview.image = nil
		}
		let answer = file.flatMap { answers[$0] }
		answerX.stringValue = answer.map { String($0.x) } ?? ""
		answerY.stringValue = answer.map { String($0.y) } ?? ""
		updateMarker()
	}

	/// Moves the preview's marker to the answer position currently typed in.
	private func updateMarker() {
		preview.marker = (x: Int(answerX.intValue), y: Int(answerY.intValue))
	}

	func controlTextDidChange(_ obj: Notification) {
		guard let field = obj.object as? NSTextField else { return }
		if field === answerX || field === answerY {
			updateMarker()
		}
	}
}
