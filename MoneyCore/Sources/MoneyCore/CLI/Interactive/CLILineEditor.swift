// A one-line editor with history. Pure: the session feeds it keys and draws `text` and `cursor`.
import Foundation

public struct CLILineEditor: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case edited, submit(String), unhandled }

    public private(set) var text: String
    public private(set) var cursor: Int          // in Characters

    private var history: [String] = []
    private var browsing: Int?                   // index into history while walking it
    private var draft = ""                       // what was being typed when ↑ was first pressed
    private static let historyLimit = 500

    public init(text: String = "") {
        self.text = text
        self.cursor = text.count
    }

    public mutating func handle(_ key: CLIKey) -> Outcome {
        switch key {
        case .char(let c): replace(before: before + String(c), after: after)
        case .paste(let s): replace(before: before + Self.oneLine(s), after: after)
        case .left: moveTo(cursor - 1)
        case .right: moveTo(cursor + 1)
        case .wordLeft: moveTo(wordStart(from: cursor))
        case .wordRight: moveTo(wordEnd(from: cursor))
        case .home, .ctrl("a"): moveTo(0)
        case .end, .ctrl("e"): moveTo(text.count)
        case .backspace:
            if cursor > 0 { let c = Array(text); replace(before: String(c[..<(cursor - 1)]), after: after) }
        case .delete:
            let c = Array(text)
            if cursor < c.count { replace(before: before, after: String(c[(cursor + 1)...])) }
        case .ctrl("w"): replace(before: String(Array(text)[..<wordStart(from: cursor)]), after: after)
        case .ctrl("u"): replace(before: "", after: after)
        case .up: older()
        case .down: newer()
        case .enter: return submit()
        default: return .unhandled
        }
        return .edited
    }

    /// Replaces the line (a completed one, say); the cursor goes to the end. It ends any walk through history: the
    /// next ↑ starts again from the newest line, and ↓ comes back to this one.
    public mutating func set(_ text: String) {
        browsing = nil
        draft = ""
        load(text)
    }

    /// Shows `text` with the cursor at its end, leaving a history walk where it is.
    private mutating func load(_ text: String) {
        self.text = text
        cursor = text.count
    }

    public mutating func clear() { set("") }

    // MARK: Editing

    private var before: String { String(Array(text)[..<cursor]) }
    private var after: String { String(Array(text)[cursor...]) }

    /// The cursor is worked out from the new text so a combining mark that merges with the character before it
    /// can't leave it past the end.
    private mutating func replace(before: String, after: String) {
        text = before + after
        cursor = min(before.count, text.count)
    }

    private mutating func moveTo(_ position: Int) { cursor = max(0, min(position, text.count)) }

    private static func oneLine(_ s: String) -> String {
        var out = ""
        var lastWasBreak = false
        for c in s {
            if c.isNewline {
                if !lastWasBreak { out.append(" ") }
                lastWasBreak = true
            } else {
                lastWasBreak = false
                // A tab separates what's on either side ("Coffee⇥4.50"), so it's a space; other controls go.
                if c == "\t" {
                    out.append(" ")
                } else if !c.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                    out.append(c)
                }
            }
        }
        return out
    }

    // Words are runs of non-whitespace, as in the shell.
    private func wordStart(from position: Int) -> Int {
        let c = Array(text)
        var i = min(position, c.count)
        while i > 0, c[i - 1].isWhitespace { i -= 1 }
        while i > 0, !c[i - 1].isWhitespace { i -= 1 }
        return i
    }

    private func wordEnd(from position: Int) -> Int {
        let c = Array(text)
        var i = min(position, c.count)
        while i < c.count, c[i].isWhitespace { i += 1 }
        while i < c.count, !c[i].isWhitespace { i += 1 }
        return i
    }

    // MARK: History

    private mutating func submit() -> Outcome {
        let line = text
        if !line.allSatisfy(\.isWhitespace), history.last != line {
            history.append(line)
            if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        }
        browsing = nil
        draft = ""
        clear()
        return .submit(line)
    }

    private mutating func older() {
        guard !history.isEmpty else { return }
        if let i = browsing {
            browsing = max(0, i - 1)
        } else {
            draft = text
            browsing = history.count - 1
        }
        if let i = browsing { load(history[i]) }
    }

    private mutating func newer() {
        guard let i = browsing else { return }
        if i + 1 < history.count {
            browsing = i + 1
            load(history[i + 1])
        } else {
            let line = draft
            set(line)
        }
    }
}
