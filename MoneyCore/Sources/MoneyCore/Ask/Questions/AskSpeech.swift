// Text for speech: what Siri says for a typed question's outcome and for a spending result. Neither shows anything
// under its words, so a list of places to review is said as where to choose them instead.
import Foundation

extension TypedOutcome {
    /// Text for speech: each run of bullet lines becomes one sentence where it stands
    /// ("Rent $1,850 on Dec 10; Netflix $15.49 on Dec 12."), so a line after the list stays after it.
    static func speech(_ text: String) -> String {
        var parts: [String] = [], items: [String] = []
        func flush() {
            guard !items.isEmpty else { return }
            parts.append(items.joined(separator: "; ") + ".")
            items = []
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if let marker = ["- ", "• ", "* "].first(where: { line.hasPrefix($0) }) {
                items.append(String(line.dropFirst(marker.count)))
            } else {
                flush()
                parts.append(line)
            }
        }
        flush()
        return parts.joined(separator: " ").replacingOccurrences(of: "**", with: "")
    }
}

extension AskResult {
    /// What a guess about which places count ends with where its list isn't shown to review.
    static let choosePlaces = "You can choose the places that count in Finances."

    /// What Siri says for this result: its sentence as speech (`TypedOutcome.speech`), with a pointer at the list of
    /// places to review (`pointers`) saying where places are chosen instead.
    public var spoken: String {
        let alone = Self.pointers.reduce(sentence) { $0.replacingOccurrences(of: $1, with: Self.choosePlaces) }
        let text = TypedOutcome.speech(alone)
        return text.isEmpty ? "I couldn't answer that. Try asking in a different way." : text
    }
}
