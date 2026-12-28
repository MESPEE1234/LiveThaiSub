import Foundation

enum SubtitleArea: String, CaseIterable {
    case bottom, top, whole
}

/// Works out which way up the captured screen really is, from the text on it.
/// The orientation ReplayKit reports can't be relied on when the phone is sideways.
enum ScreenTurn {
    struct Line {
        var weight: Int     // number of letters
        var dx: Double      // reading direction, in pixels, y pointing UP
        var dy: Double
    }

    /// EXIF orientation values in clockwise quarter-turn order.
    private static let order: [UInt8] = [1, 6, 3, 8]

    static func rotate(_ orientation: UInt8, by quarterTurns: Int) -> UInt8 {
        let index = order.firstIndex(of: orientation) ?? 0
        return order[(index + quarterTurns % 4 + 4) % 4]
    }

    /// Extra clockwise quarter turns needed to make the text upright, or nil without enough evidence.
    static func needed(_ lines: [Line]) -> Int? {
        var votes = [0, 0, 0, 0]
        for line in lines where line.weight >= 4 && (line.dx != 0 || line.dy != 0) {
            if abs(line.dx) >= abs(line.dy) {
                votes[line.dx > 0 ? 0 : 2] += line.weight
            } else {
                votes[line.dy > 0 ? 1 : 3] += line.weight
            }
        }
        let total = votes.reduce(0, +)
        guard total >= 8, let best = votes.max(), Double(best) >= 0.7 * Double(total) else { return nil }
        return votes.firstIndex(of: best)
    }

    /// `y` is measured from the top, 0...1.
    static func contains(_ y: Double, area: SubtitleArea, fraction: Double) -> Bool {
        switch area {
        case .whole: return true
        case .bottom: return y >= 1 - fraction
        case .top: return y <= fraction
        }
    }
}
