//
//  TextScene.swift
//  Quiz Server
//
//  Created by Ian Gray on 13/11/2017.
//  Copyright © 2017 Russell Joyce & Ian Gray. All rights reserved.
//

import Foundation
import Cocoa
import SpriteKit

class TextScene: QuizScene {
	
	var teamGuesses = [(roundid: Int, guess: String)?]()
	var teamBoxes = [TeamAnswerNode]()
	let blopSound = Sound.effect("blop")
	//let hornSound = Sound.effect("airhorn")
	let hornSound = Sound.effect("drums")
	var uniques: [String]?
	var emitters = [SKEmitterNode]()
	
	override func buildScene() {
		teamGuesses = [(roundid: Int, guess: String)?]()
		
		addBackground(imageNamed: "background2")

		let layout = teamGridLayout()
		for team in 0..<Settings.shared.numTeams {
			let box = TeamAnswerNode(team: team, width: 700, height: layout.boxHeight,
									 position: layout.positions[team], fontSize: layout.fontSize, showsRoundLabel: true)

			box.zPosition = 1
			teamBoxes.append(box)
			self.addChild(box)
			
			teamGuesses.append(nil)
		}
	}
	
	/// Which teams are playing, from the enable buttons at the top of the controller window.
	private var participating = [Bool]()

	override func setParticipating(_ teams: [Bool]) {
		participating = teams
		refreshBoxes()
	}

	private func isParticipating(_ team: Int) -> Bool {
		//Defaults to in, for the window before the controller has said anything
		return team < participating.count ? participating[team] : true
	}

	private func refreshBoxes() {
		for team in 0..<min(Settings.shared.numTeams, teamBoxes.count) {
			teamBoxes[team].setPlaying(isParticipating(team))
			if let revealedWithRoundNumbers {
				showGuess(team: team, showroundno: revealedWithRoundNumbers)
			}
		}
	}

	/// Whether the answers are on screen, and if so how they were put there
	private var revealedWithRoundNumbers: Bool?

	var isRevealed: Bool { revealedWithRoundNumbers != nil }
	var hasGuesses: Bool { teamGuesses.contains { $0 != nil } }

	func roundPoints(_ roundid : Int) -> String {
		switch(roundid) {
		case 1:
			return "4 pts"
		case 2:
			return "3 pts"
		case 3:
			return "2 pts"
		case 4:
			return "1 pt"
		default:
			return "0 pts"
		}
	}
	
	func teamGuess(teamid : Int, guess : String, roundid : Int, showroundno : Bool) {
		if teamid >= 0 && teamid < Settings.shared.numTeams && isParticipating(teamid) {
			self.run(blopSound)
			QuizWebSocket.shared?.pulseTeamColour(teamid)
			teamGuesses[teamid] = (roundid, guess)
			teamBoxes[teamid].resetTextSize()
			if showroundno {
				teamBoxes[teamid].guessLabel.text = "••••••••"
				teamBoxes[teamid].roundLabel.text = "(at Clue \(roundid) - "  + roundPoints(roundid) + ")"
				teamBoxes[teamid].singleLabel.text = ""
			} else {
				teamBoxes[teamid].guessLabel.text = ""
				teamBoxes[teamid].roundLabel.text = ""
				teamBoxes[teamid].singleLabel.text = "••••••••"
			}
			teamBoxes[teamid].emphasise()
		}
	}
	
	func initUnique(file: String) {
		uniques = nil
		guard let data = Utils.readQuestionFile(file) else {
			return
		}
		uniques = data.components(separatedBy: .newlines)
			.map { Utils.sanitiseString($0) }
			.filter { $0 != "" }
	}
	
	func showGuesses(showroundno : Bool) {
		self.run(hornSound)
		QuizWebSocket.shared?.pulseWhite()
		
		let emoji = ["tree", "santa", "spaceinvader", "robot", "snowman", "present", "floppydisk", "snowflake"]
		
		for i in 0..<100 {
			self.addEmitter(named: "Shower",
							at: CGPoint(x: self.centrePoint.x, y: self.centrePoint.y+100),
							zPosition: CGFloat(100 + i)) {
				$0.particleTexture = SKTexture(imageNamed: emoji[Int(arc4random_uniform(UInt32(emoji.count)))])
			}
		}
		
		revealedWithRoundNumbers = showroundno
		for team in 0..<Settings.shared.numTeams {
			showGuess(team: team, showroundno: showroundno)
		}
	}

	/// Puts one team's answer in its box
	private func showGuess(team: Int, showroundno: Bool) {
		guard isParticipating(team), let tg = teamGuesses[team] else {
			teamBoxes[team].guessLabel.text = ""
			teamBoxes[team].roundLabel.text = ""
			teamBoxes[team].singleLabel.text = ""
			return
		}

		//Long answers shrink so they fit across the box
		let preferredSize : CGFloat = (tg.guess.count > 13) ? 40 : 60
		teamBoxes[team].setTextSize(size: min(preferredSize, teamBoxes[team].fontSize))

		if showroundno {
			teamBoxes[team].guessLabel.text = "\(tg.guess)"
			teamBoxes[team].roundLabel.text = "(at Clue \(tg.roundid) - " + roundPoints(tg.roundid) + ")"
			teamBoxes[team].singleLabel.text = ""
		} else {
			teamBoxes[team].singleLabel.text = "\(tg.guess)"
			teamBoxes[team].guessLabel.text = ""
			teamBoxes[team].roundLabel.text = ""
		}
		teamBoxes[team].fitText()
	}
	
	func isTeamAnswerUnique(_ team : Int) -> Bool {
		if let ourguess = teamGuesses[team] {
			for tid in 0..<Settings.shared.numTeams {
				if tid != team && isParticipating(tid) {
					if let tg = teamGuesses[tid] {
						if tg.guess == ourguess.guess {
							return false
						}
					}
				}
			}
			return true
		} else {
			return false
		}
	}

	
	func scoreUnique() {
		if let uniques = uniques {
			print("Unique correct answers are: ", uniques)

			//Scoring again starts afresh, rather than adding a second star to each unique answer
			removeStars()

			//Convert team guesses to a comparable format
			for team in 0..<Settings.shared.numTeams {
				if teamGuesses[team] != nil {
					teamGuesses[team]!.guess = Utils.sanitiseString(teamGuesses[team]!.guess);
				}
			}
			
			
			//First mark all correct answers
			for team in 0..<Settings.shared.numTeams where isParticipating(team) {
				if let tg = teamGuesses[team] {
					if uniques.contains(tg.guess)  {
						//team is right but might not be unique
						teamBoxes[team].bgBox.run(SKAction.colorTransitionAction(fromColor: TeamAnswerNode.bgColour, toColor: NSColor(calibratedRed: 0.1, green: 1.0, blue: 0.3, alpha: 0.9)))
						teamBoxes[team].bgBox.run(SKAction.scale(to: 1.1, duration: 0.5))
						
						if isTeamAnswerUnique(team) {
							var starpoint : CGPoint = teamBoxes[team].bgBox.centrePoint
							starpoint.x -= 310
							emitters.append(teamBoxes[team].addEmitter(named: "locationstar", at: starpoint, zPosition: 5.0, autoRemove: false))
						}
					} else {
						//team is wrong
						teamBoxes[team].bgBox.run(SKAction.colorTransitionAction(fromColor: TeamAnswerNode.bgColour, toColor: NSColor(calibratedRed: 0.9, green: 0.2, blue: 0.2, alpha: 0.9)))
					}
				} else {
					//team is wrong
				}
			}
		}
	}
	
	override func reset() {
		QuizWebSocket.shared?.waitingLights()
		revealedWithRoundNumbers = nil
		for team in 0..<Settings.shared.numTeams {
			teamGuesses[team] = nil
			teamBoxes[team].guessLabel.text = ""
			teamBoxes[team].roundLabel.text = ""
			teamBoxes[team].singleLabel.text = ""
			teamBoxes[team].resetTextSize()
			teamBoxes[team].bgBox.fillColor = TeamAnswerNode.bgColour
			teamBoxes[team].bgBox.run(SKAction.scale(to: 1, duration: 0.2))
		}
		refreshBoxes()
		removeStars()
	}

	private func removeStars() {
		for e in emitters {
			e.removeFromParent()
		}
		emitters.removeAll()
	}

}


// MARK: - Controller window

class TextPanel: NSObject, RoundPanel {

	let round = RoundType.text
	weak var host: ControllerWindowController!

	@IBOutlet weak var allowAnswers: NSButton!
	@IBOutlet weak var showQuestionNumbers: NSButton!
	@IBOutlet weak var questionNumber: NSTextField!
	@IBOutlet weak var stepper: NSStepper!
	@IBOutlet weak var teamGuesses: NSTextField!
	@IBOutlet weak var uniqueFile: NSPopUpButton!

	private var scene: TextScene { host.quizDisplay.textScene }

	func setUp() {
		for file in Utils.questionFiles(in: Settings.shared.uniquePath) {
			uniqueFile.addItem(withTitle: file)
		}
		if uniqueFile.numberOfItems > 0 {
			chooseUniqueFile(uniqueFile)
		}
	}

	func reset(presenting: Bool) {
		if presenting { //If entering this round reset the question controls as well
			stepper.intValue = 1
			questionNumber.stringValue = "1"
		}
		teamGuesses.stringValue = ""
		allowAnswers.state = .on
	}

	var acceptingTextAnswers: Bool { allowAnswers.state == .on }

	/// Guesses are in but not revealed. Teams re-entering after a reset would be marked at the
	/// current clue, losing the points for answering early.
	var resetDiscardsWork: Bool { scene.hasGuesses && !scene.isRevealed }

	func receive(textGuess: String, from team: Int) {
		scene.teamGuess(teamid: team,
						guess: textGuess,
						roundid: Int(questionNumber.intValue),
						showroundno: showQuestionNumbers.state == .on)
		updateGuesses()
	}

	/// Redraws the host's list of what each team has typed this question
	private func updateGuesses() {
		teamGuesses.stringValue = (0..<Settings.shared.numTeams).compactMap { team -> String? in
			if let tg = scene.teamGuesses[team] {
				return "Team \(team + 1): \(tg.guess) (\(tg.roundid))"
			}
			return nil
		}.joined(separator: "\n")
	}

	@IBAction func stepperChanged(_ sender: Any) {
		questionNumber.stringValue = stepper.stringValue
	}

	@IBAction func showGuesses(_ sender: Any) {
		allowAnswers.state = .off
		scene.showGuesses(showroundno: showQuestionNumbers.state == .on)
	}

	@IBAction func scoreUnique(_ sender: Any) {
		scene.scoreUnique()
	}

	@IBAction func chooseUniqueFile(_ sender: NSPopUpButton) {
		guard let file = sender.selectedItem?.title else {
			print("Error choosing unique list")
			return
		}
		scene.initUnique(file: Settings.shared.uniquePath + "/" + file)
	}
}
