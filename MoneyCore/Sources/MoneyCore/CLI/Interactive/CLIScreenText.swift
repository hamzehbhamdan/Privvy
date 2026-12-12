// Text measuring for the session's screen. Width is counted in terminal columns (`columns`, the wcwidth rules), as
// CLITable counts it in a pane; the `ESC [ … m` style codes the CLI adds itself take none. This is the one place that
// logic lives.
import Foundation

public struct CLIFrame: Equatable, Sendable {
    public var lines: [String]
    /// Zero-based, within `lines`; nil hides the cursor.
    public var cursorRow: Int?
    public var cursorColumn: Int?

    public init(lines: [String], cursorRow: Int? = nil, cursorColumn: Int? = nil) {
        self.lines = lines; self.cursorRow = cursorRow; self.cursorColumn = cursorColumn
    }
}

public enum CLIScreenText {
    private static let esc: Character = "\u{1B}"
    private static let reset = "\u{1B}[0m"

    /// The length of the style code starting at `i`, or nil when there isn't one there.
    private static func styleCode(_ chars: [Character], at i: Int) -> Int? {
        guard chars[i] == esc, i + 1 < chars.count, chars[i + 1] == "[" else { return nil }
        var j = i + 2
        while j < chars.count, chars[j].isASCII, chars[j].isNumber || chars[j] == ";" { j += 1 }
        guard j < chars.count, chars[j] == "m" else { return nil }
        return j - i + 1
    }

    /// The terminal columns `c` takes, by the wcwidth rules: none for a Character made only of marks and format
    /// characters (a combining mark, a zero-width joiner, a variation selector); two for an East Asian wide or
    /// fullwidth character and for an emoji (a ZWJ family or a flag is one Character); one for anything else.
    public static func columns(_ c: Character) -> Int {
        let scalars = c.unicodeScalars
        guard let base = scalars.first(where: { !isZeroWidth($0) }) else { return 0 }
        if base.properties.isEmojiPresentation || (base.properties.isEmoji && scalars.contains("\u{FE0F}")) { return 2 }
        return wide.contains { $0.contains(base.value) } ? 2 : 1
    }

    private static func isZeroWidth(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: true
        default: (0x1160 ... 0x11FF).contains(s.value)   // Hangul vowels and finals, drawn with the syllable's start
        }
    }

    /// East Asian Wide and Fullwidth, as wcwidth groups them.
    private static let wide: [ClosedRange<UInt32>] = [
        0x1100 ... 0x115F, 0x2329 ... 0x232A, 0x2E80 ... 0x303E, 0x3041 ... 0x33FF, 0x3400 ... 0x4DBF,
        0x4E00 ... 0x9FFF, 0xA000 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE10 ... 0xFE19,
        0xFE30 ... 0xFE6F, 0xFF00 ... 0xFF60, 0xFFE0 ... 0xFFE6, 0x20000 ... 0x2FFFD, 0x30000 ... 0x3FFFD,
    ]

    public static func width(_ s: String) -> Int {
        let chars = Array(s)
        var n = 0, i = 0
        while i < chars.count {
            if let len = styleCode(chars, at: i) { i += len } else { n += columns(chars[i]); i += 1 }
        }
        return n
    }

    /// At most `width` columns: longer text is cut and ends in "…" (a wide character that doesn't fit before it is
    /// left out whole); a style left open is closed.
    public static func clip(_ s: String, to width: Int) -> String {
        guard width > 0 else { return "" }
        guard Self.width(s) > width else { return s }
        let chars = Array(s)
        var out = "", open = false, shown = 0, i = 0
        while i < chars.count {
            if let len = styleCode(chars, at: i) {
                let code = String(chars[i ..< i + len])
                out += code
                open = code != reset && code != "\u{1B}[m"
                i += len
            } else {
                guard shown + columns(chars[i]) <= width - 1 else { break }
                out.append(chars[i]); shown += columns(chars[i]); i += 1
            }
        }
        out += "…"
        if open { out += reset }
        return out
    }

    /// Clipped, then filled with spaces to exactly `width` columns.
    public static func pad(_ s: String, to width: Int) -> String {
        let clipped = clip(s, to: width)
        return clipped + String(repeating: " ", count: max(0, width - Self.width(clipped)))
    }

    /// `s` as lines of at most `width` columns, for prose (an answer, a question) in a pane: broken at spaces where
    /// it can be, a word longer than a line cut, and each line after the first indented as the first one is (or by
    /// `hanging`, when that's less than half the width). A style open where a line breaks is closed at its end and
    /// opened again on the next. A line that fits comes back as it is.
    public static func wrap(_ s: String, to width: Int, hanging requested: Int? = nil) -> [String] {
        guard width > 0 else { return [] }
        guard Self.width(s) > width else { return [s] }

        // Each shown Character with the style codes in force where it is (all those since the last reset).
        var cells: [(c: Character, style: String)] = []
        let chars = Array(s)
        var style = "", i = 0
        while i < chars.count {
            if let len = styleCode(chars, at: i) {
                let code = String(chars[i ..< i + len])
                style = code == reset || code == "\u{1B}[m" ? "" : style + code
                i += len
            } else {
                cells.append((chars[i], style)); i += 1
            }
        }
        let indent = cells.prefix { $0.c == " " }.count
        let hanging = (requested ?? indent) < width / 2 ? (requested ?? indent) : indent < width / 2 ? indent : 0

        var pieces: [ArraySlice<(c: Character, style: String)>] = []
        var rest = cells[...]
        var room = width
        while !rest.isEmpty {
            // The cells that fit in `room` columns; at least one, so a character wider than the line still moves on.
            var fit = 0, used = 0
            for cell in rest {
                used += columns(cell.c)
                if used > room { break }
                fit += 1
            }
            var take = max(fit, 1)
            if fit < rest.count {
                // The last space that leaves something on this line and the rest of the word for the next.
                let start = rest.startIndex
                let shown = rest.prefix { $0.c == " " }.count
                var j = fit
                while j > shown {
                    if rest[start + j].c == " " { take = j; break }
                    j -= 1
                }
            }
            var piece = rest.prefix(take)
            while let last = piece.last, last.c == " ", piece.count > 1 { piece = piece.dropLast() }
            pieces.append(piece)
            rest = rest.dropFirst(take).drop { $0.c == " " }
            room = width - hanging
        }

        return pieces.enumerated().map { n, piece in
            var out = n > 0 ? String(repeating: " ", count: hanging) : ""
            var open = ""
            for cell in piece {
                if cell.style != open {
                    if !open.isEmpty { out += reset }
                    out += cell.style
                    open = cell.style
                }
                out.append(cell.c)
            }
            if !open.isEmpty { out += reset }
            return out
        }
    }

    /// The session's own text (a `/help` page) as lines of at most `width` columns, for a pane. A paragraph (lines
    /// that start at the margin, up to a blank or an indented line) is joined and wrapped as one, so the page's own
    /// line breaks leave no short lines behind. An indented line (an option or a key, then what it does) is wrapped
    /// on its own, its later lines starting under what it does. Blank lines stay.
    public static func reflow(_ text: String, to width: Int) -> [String] {
        var out: [String] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            out += wrap(paragraph.joined(separator: " "), to: width)
            paragraph = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let cells = shown(line)
            if cells.allSatisfy({ $0 == " " }) {
                flush()
                out.append(line)
            } else if cells.first == " " {
                flush()
                out += wrap(line, to: width, hanging: descriptionColumn(cells))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return out
    }

    /// The Characters a line shows, without the style codes.
    private static func shown(_ s: String) -> [Character] {
        let chars = Array(s)
        var out: [Character] = [], i = 0
        while i < chars.count {
            if let len = styleCode(chars, at: i) { i += len } else { out.append(chars[i]); i += 1 }
        }
        return out
    }

    /// The column where an indented row's description starts: after the first gap of two or more spaces that follows
    /// its first word. Nil for a row without one.
    private static func descriptionColumn(_ cells: [Character]) -> Int? {
        var i = cells.prefix { $0 == " " }.count
        while i < cells.count {
            if cells[i] == " ", i + 1 < cells.count, cells[i + 1] == " " {
                var j = i
                while j < cells.count, cells[j] == " " { j += 1 }
                return j < cells.count ? cells[..<j].reduce(0) { $0 + columns($1) } : nil
            }
            i += 1
        }
        return nil
    }

    /// What an input line shows in `room` columns, with the cursor (a Character index) in view and one column kept
    /// for it, and the cursor's column within what shows. A Character that can't be drawn shows as "·".
    public static func editorView(_ text: String, cursor: Int, room: Int) -> (shown: String, cursorColumn: Int) {
        let chars = Array(text).map(drawable)
        var start = min(cursor, chars.count), before = 0
        while start > 0, before + columns(chars[start - 1]) <= room - 1 {
            start -= 1
            before += columns(chars[start])
        }
        var shown = "", used = 0
        for c in chars[start...] {
            used += columns(c)
            if used > room { break }
            shown.append(c)
        }
        return (shown, before)
    }

    /// A Character that holds a control scalar (C0, C1) or a bidi formatting scalar is drawn as "·", so what the
    /// person typed can't carry a terminal code or reorder the line. One Character in, one out: the cursor holds.
    public static func drawable(_ c: Character) -> Character {
        let bidi: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                 0x2066, 0x2067, 0x2068, 0x2069]
        let bad = c.unicodeScalars.contains {
            $0.properties.generalCategory == .control || bidi.contains($0.value)
        }
        return bad ? "·" : c
    }
}
