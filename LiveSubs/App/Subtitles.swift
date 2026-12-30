import Foundation

/// Turns the growing transcript into short subtitle lines. A closed line never changes, so nothing flickers.
struct SubtitleEngine {
    private(set) var lines: [String] = []
    private(set) var current = ""
    private var turn = ""
    static let maxLine = 95, minSentence = 14

    private static let filler = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}"'׳״])(?:הו|אה+|אהה|אממ*|המ+|אוי|נו)(?![\p{L}\p{N}"'׳״])[.,!?…]*\s*"#)

    static func clean(_ s: String) -> String {
        let t = filler.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func append(_ text: String) {
        guard !text.isEmpty else { return }
        // The server sends deltas; if it ever sends the whole turn again, take only the new tail.
        var d = text
        if turn.count > 12, text.count > turn.count, text.hasPrefix(turn) { d = String(text.dropFirst(turn.count)) }
        turn += d
        if turn.count > 6000 { turn = String(turn.suffix(3000)) }
        current += d.replacingOccurrences(of: "\n", with: " ")
        while let cut = cutPoint() {
            commit(String(current[..<cut]))
            current = String(current[cut...])
        }
    }

    mutating func endTurn() { turn = "" }

    mutating func flush() { commit(current); current = ""; turn = "" }

    private mutating func commit(_ s: String) {
        let c = Self.clean(s)
        if c.contains(where: { $0.isLetter || $0.isNumber }) { lines.append(c) }
    }

    private func cutPoint() -> String.Index? {
        var n = 0, lastSpace: String.Index?, lastComma: String.Index?
        var i = current.startIndex
        while i < current.endIndex {
            let next = current.index(after: i), ch = current[i]
            n += 1
            let spaceNext = next < current.endIndex && current[next].isWhitespace
            if ".!?…。？！".contains(ch), spaceNext, n >= Self.minSentence { return next }
            if ch.isWhitespace { lastSpace = next }
            if ",;:–、".contains(ch), spaceNext, n > 45 { lastComma = next }
            if n > Self.maxLine { return lastComma ?? lastSpace }
            i = next
        }
        return nil
    }

    /// Previous line and the one being spoken now.
    var shown: (previous: String, now: String) {
        let c = Self.clean(current)
        if c.isEmpty { return (lines.count > 1 ? lines[lines.count - 2] : "", lines.last ?? "") }
        return (lines.last ?? "", c)
    }
}
