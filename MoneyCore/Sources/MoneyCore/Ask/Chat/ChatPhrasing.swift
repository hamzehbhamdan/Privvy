import Foundation

/// Whatever writes the one short, warm line shown before code's message.
/// It never decides anything: code's message always stands, with or without the line.
/// `turn` is one of "answer", "guesses", "askBack", "confirm", "cantAnswer", "notMatched", "reply".
public protocol ChatPhrasing: Sendable {
    func line(turn: String, message: String, words: String) async -> String?
}

public enum ChatLine {
    public static let maxWords = 25
    public static let deadline: Double = 2

    /// Whether a line may be shown before code's message. The line is only ever added in front,
    /// so nothing can be removed from code's message; these rules keep it short, plain and free
    /// of new figures or names.
    public static func keep(_ line: String, message: String, words typed: String,
                            names: Set<String> = []) -> Bool {
        dropReason(line, message: message, words: typed, names: names) == nil
    }

    /// Why `keep` refuses a line (the first rule that does), or nil when it keeps it. The line is read as `friendly`
    /// reads it, with one pair of surrounding quotes removed. Reasons: "empty", "newline", "exclamation", "dollar",
    /// "digit", "tooLong", "newNameOrFigureWord".
    public static func dropReason(_ line: String, message: String, words typed: String, names: Set<String> = []) -> String? {
        let text = unquote(line)
        if text.isEmpty { return "empty" }
        if text.contains(where: { $0.isNewline }) { return "newline" }
        if text.contains("!") { return "exclamation" }
        if text.contains("$") { return "dollar" }
        if text.contains(where: { $0.isNumber }) { return "digit" }
        if text.split(whereSeparator: { $0.isWhitespace }).count > maxWords { return "tooLong" }

        let linePieces = pieces(in: text)
        let known = Set(pieces(in: message) + pieces(in: typed))
        let knownLower = Set(known.map { $0.lowercased() })
        let allowedI: Set<String> = ["I", "I'm", "I'll", "I've", "I'd"]
        for (i, piece) in linePieces.enumerated() {
            let lower = piece.lowercased()
            if figureWords.contains(lower) { return "newNameOrFigureWord" }
            // A date the message and the words don't have, even as the first word. "may" is a month only capitalized.
            if dateWords.contains(lower), !knownLower.contains(lower), lower != "may" || piece.first?.isUppercase == true {
                return "newNameOrFigureWord"
            }
            if i > 0, piece.first?.isUppercase == true, !allowedI.contains(piece), !known.contains(piece) {
                return "newNameOrFigureWord"
            }
        }

        // "greenleaf's" is the name Greenleaf.
        let lowerLine = linePieces.map { unpossessive($0.lowercased()) }
        let lowerGiven = pieces(in: message).map { unpossessive($0.lowercased()) } + [""] + pieces(in: typed).map { unpossessive($0.lowercased()) }
        for name in names {
            let n = pieces(in: name).map { unpossessive($0.lowercased()) }
            if !n.isEmpty, contains(lowerLine, n), !contains(lowerGiven, n) { return "newNameOrFigureWord" }
        }
        return nil
    }

    private static func unpossessive(_ w: String) -> String { w.hasSuffix("'s") ? String(w.dropLast(2)) : w }

    /// Months and weekdays: a date the line names must be one code's message or the person's words already name.
    private static let dateWords: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
        "december", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    private static let figureWords: Set<String> = [
        "zero", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy",
        "eighty", "ninety", "hundred", "thousand", "million", "billion", "half", "dozen",
        "dollar", "dollars", "buck", "bucks", "cent", "cents"
    ]

    private static func contains(_ hay: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, hay.count >= needle.count else { return false }
        for i in 0...(hay.count - needle.count) where Array(hay[i..<(i + needle.count)]) == needle { return true }
        return false
    }

    /// Splits on every character that is not a letter or digit, except an apostrophe between two letters.
    private static func pieces(in s: String) -> [String] {
        let chars = Array(s)
        var out: [String] = []
        var cur = ""
        for (i, c) in chars.enumerated() {
            let inner = (c == "'" || c == "\u{2019}") && i > 0 && i + 1 < chars.count
                && chars[i - 1].isLetter && chars[i + 1].isLetter
            if c.isLetter || c.isNumber { cur.append(c) }
            else if inner { cur.append("'") }
            else if !cur.isEmpty { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Asks the model for a line and keeps it only if it arrives within the deadline and passes `keep`.
    public static func friendly(_ p: (any ChatPhrasing)?, turn: String, message: String, words: String, names: Set<String> = [],
                                within seconds: Double = ChatLine.deadline) async -> String? {
        guard let p else { return nil }
        guard let raw = await race(seconds, { await p.line(turn: turn, message: message, words: words) }) else { return nil }
        let line = unquote(raw)
        return keep(line, message: message, words: words, names: names) ? line : nil
    }

    private static func unquote(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("'", "'")]
        if t.count >= 2, let f = t.first, let l = t.last, pairs.contains(where: { $0.0 == f && $0.1 == l }) {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    /// Unstructured race: a model that ignores cancellation cannot hold the caller past the deadline.
    private static func race(_ seconds: Double, _ work: @escaping @Sendable () async -> String?) async -> String? {
        let once = Once()
        return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let model = Task {
                let r = await work()
                if once.claim() { c.resume(returning: r) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                if once.claim() {
                    c.resume(returning: nil)
                    model.cancel()
                }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}
