import Foundation

struct OCRLine: Equatable {
    var text: String
    var confidence: Float
    var x: Double       // left edge, 0...1
    var y: Double       // centre measured from the TOP, 0...1
}

enum TextTools {
    static func containsThai(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0E00...0x0E7F).contains($0.value) }
    }

    /// Lowercased letters and digits only, so spacing and OCR punctuation noise don't matter.
    static func key(_ s: String) -> String {
        String(String.UnicodeScalarView(s.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }))
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let x = Array(a), y = Array(b)
        if x.isEmpty || y.isEmpty { return 0 }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...y.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (x[i - 1] == y[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count))
    }
}

/// Decides, from noisy per-frame OCR, when the subtitle on screen has really changed.
struct SubtitleTracker {
    enum Event: Equatable { case none, show(String), clear }

    var ignoreThai = true
    /// Whole-screen reading also sees menus and logos; those stay put, subtitles don't.
    var ignoreStaticText = false
    /// Our own floating window is part of the captured screen; never translate it again.
    var ownText = ""

    static let clearAfter = 1.5
    static let staticAfter = 8.0
    static let maxCharacters = 280

    private struct Sighting { var first: Double; var last: Double }
    private var sightings: [String: Sighting] = [:]
    private var currentKey = ""
    private var currentLineKeys: [String] = []
    private var lastSeen = 0.0

    mutating func reset() {
        sightings = [:]
        currentKey = ""
        currentLineKeys = []
    }

    mutating func update(_ lines: [OCRLine], now: Double) -> Event {
        let own = TextTools.key(ownText)
        let readable = lines.filter { line in
            let k = TextTools.key(line.text)
            guard line.confidence >= 0.3, k.count >= 2, k.contains(where: \.isLetter) else { return false }
            if ignoreThai && TextTools.containsThai(line.text) { return false }
            if k.count >= 3 && own.contains(k) { return false }
            return true
        }
        let readableKeys = readable.map { TextTools.key($0.text) }

        var chosen: [OCRLine] = []
        for (line, k) in zip(readable, readableKeys) {
            let id = "\(k)@\(Int(line.y * 20))"
            var seen = sightings[id] ?? Sighting(first: now, last: now)
            if now - seen.last > 5 { seen.first = now }
            seen.last = now
            sightings[id] = seen
            if ignoreStaticText && now - seen.first > Self.staticAfter { continue }
            chosen.append(line)
        }
        sightings = sightings.filter { now - $0.value.last <= 5 }

        // Keep the lowest lines when there is too much text: that is where subtitles sit.
        chosen.sort { $0.y > $1.y }
        var total = 0
        chosen = Array(chosen.prefix { total += $0.text.count; return total <= Self.maxCharacters })
        chosen.sort { abs($0.y - $1.y) > 0.012 ? $0.y < $1.y : $0.x < $1.x }

        let text = chosen.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        let key = TextTools.key(text)

        if key.isEmpty {
            // A paused video keeps its subtitle on screen: keep the translation too.
            let stillThere = currentLineKeys.contains { c in
                readableKeys.contains { TextTools.similarity($0, c) > 0.8 }
            }
            if stillThere { lastSeen = now }
            if !currentKey.isEmpty && now - lastSeen > Self.clearAfter {
                currentKey = ""
                currentLineKeys = []
                return .clear
            }
            return .none
        }
        lastSeen = now
        if TextTools.similarity(key, currentKey) > 0.86 { return .none }
        currentKey = key
        currentLineKeys = chosen.map { TextTools.key($0.text) }
        return .show(text)
    }
}
