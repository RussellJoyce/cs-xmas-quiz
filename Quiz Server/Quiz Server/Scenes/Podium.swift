//
//  Podium.swift
//  Quiz Server
//
//  Scoring shared by the rounds that judge on how close a guess came: Wavelength and Numbers.

import Cocoa

/// Gold, silver and bronze for the three closest distinct distances, then a plain tier for the rest
/// of the top half. Everyone else does not score.
enum Podium {

	/// Best first: gold, silver, bronze, and then everything else that made the top half.
	static let colours = [
		NSColor(calibratedRed: 1.00, green: 0.84, blue: 0.00, alpha: 1),
		NSColor(calibratedRed: 0.85, green: 0.87, blue: 0.90, alpha: 1),
		NSColor(calibratedRed: 0.80, green: 0.50, blue: 0.20, alpha: 1),
		NSColor(calibratedRed: 0.70, green: 0.80, blue: 1.00, alpha: 1)
	]

	static let count = colours.count

	private static let names = ["1st", "2nd", "3rd", "Top half"]

	static func name(_ tier: Int?) -> String {
		guard let tier = tier, names.indices.contains(tier) else { return "no score" }
		return names[tier]
	}

	/// For the host's list
	private static let marks = ["🥇", "🥈", "🥉", "🔵"]

	static func mark(_ tier: Int?) -> String {
		guard let tier = tier, marks.indices.contains(tier) else { return "⚪️" }
		return marks[tier]
	}

	/// The tier of each of `distances`, which must already be sorted closest first. 0 is the
	/// closest, 1 and 2 the next two distinct distances, and 3 the rest of the top half by count.
	/// nil for those outside the top half. A tie on the cut takes everyone tied.
	static func tiers(sortedDistances distances: [Int]) -> [Int?] {
		guard !distances.isEmpty else { return [] }

		var cut = max(1, distances.count / 2)
		while cut < distances.count && distances[cut] == distances[cut - 1] {
			cut += 1
		}

		var result = [Int?]()
		var tier = 0
		for i in distances.indices {
			if i > 0 && distances[i] > distances[i - 1] {
				tier += 1
			}
			result.append(i < cut ? min(tier, count - 1) : nil)
		}
		return result
	}
}
