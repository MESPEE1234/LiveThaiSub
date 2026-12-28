import Foundation

/// A speech recogniser returns one ever-growing string. This keeps only the recent part.
struct SpeechSegmenter {
    static let maxCharacters = 110
    static let keepCharacters = 45
    static let silence = 1.2

    private var consumed = 0
    private var lastLive = ""
    private(set) var lastChange = 0.0

    var hasText: Bool { !lastLive.isEmpty }

    mutating func reset() {
        consumed = 0
        lastLive = ""
    }

    /// Returns the text to translate now, or nil when nothing changed.
    mutating func update(_ full: String, now: Double) -> String? {
        // The recogniser sometimes starts over after a pause.
        if full.count < consumed { consumed = 0 }
        var live = String(full.dropFirst(consumed))
        if live.count > Self.maxCharacters {
            var drop = live.count - Self.keepCharacters
            let tail = live.dropFirst(drop)
            // Cut on a word boundary where the language has spaces.
            if let space = tail.firstIndex(of: " ") {
                drop += tail.distance(from: tail.startIndex, to: space) + 1
            }
            consumed += drop
            live = String(live.dropFirst(drop))
        }
        live = live.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !live.isEmpty, live != lastLive else { return nil }
        lastLive = live
        lastChange = now
        return live
    }

    /// True once the speaker has paused: time to start a fresh recognition request.
    func shouldRestart(now: Double) -> Bool {
        hasText && now - lastChange > Self.silence
    }
}
