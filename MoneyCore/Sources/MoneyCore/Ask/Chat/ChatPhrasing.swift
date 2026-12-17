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
    public static func keep(_ line: String, message: String, words typed: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return false }
        if text.contains(where: { $0.isNewline }) { return false }
        if text.contains("!") || text.contains("$") { return false }
        if text.contains(where: { $0.isNumber }) { return false }
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if tokens.count > maxWords { return false }

        let known = Set((words(in: message) + words(in: typed)).map(trimPunctuation))
        let allowedI: Set<String> = ["I", "I'm", "I'll", "I've", "I'd", "I’m", "I’ll", "I’ve", "I’d"]
        var atSentenceStart = true
        for raw in tokens {
            let word = trimPunctuation(raw)
            if !word.isEmpty, !atSentenceStart, word.first?.isUppercase == true,
               !allowedI.contains(word), !known.contains(word) {
                return false
            }
            if !word.isEmpty { atSentenceStart = false }
            if raw.hasSuffix(".") || raw.hasSuffix("?") { atSentenceStart = true }
        }
        return true
    }

    /// Asks the model for a line and keeps it only if it arrives within the deadline and passes `keep`.
    public static func friendly(_ p: (any ChatPhrasing)?, turn: String, message: String, words: String,
                                within seconds: Double = ChatLine.deadline) async -> String? {
        guard let p else { return nil }
        guard let raw = await race(seconds, { await p.line(turn: turn, message: message, words: words) }) else { return nil }
        let line = unquote(raw)
        return keep(line, message: message, words: words) ? line : nil
    }

    private static func words(in s: String) -> [String] {
        s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func trimPunctuation(_ s: String) -> String {
        let edge = CharacterSet.alphanumerics.inverted
        return s.trimmingCharacters(in: edge)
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
