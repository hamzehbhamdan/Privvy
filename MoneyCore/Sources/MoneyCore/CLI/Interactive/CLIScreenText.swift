// Text measuring for the session's screen. Width is counted in Characters, as CLITable counts it; the only
// zero-width things are the `ESC [ … m` style codes the CLI adds itself. This is the one place that logic lives.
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

    public static func width(_ s: String) -> Int {
        let chars = Array(s)
        var n = 0, i = 0
        while i < chars.count {
            if let len = styleCode(chars, at: i) { i += len } else { n += 1; i += 1 }
        }
        return n
    }

    /// At most `width` columns: longer text is cut and ends in "…"; a style left open is closed.
    public static func clip(_ s: String, to width: Int) -> String {
        guard width > 0 else { return "" }
        guard Self.width(s) > width else { return s }
        let chars = Array(s)
        var out = "", open = false, shown = 0, i = 0
        while i < chars.count, shown < width - 1 {
            if let len = styleCode(chars, at: i) {
                let code = String(chars[i ..< i + len])
                out += code
                open = code != reset && code != "\u{1B}[m"
                i += len
            } else {
                out.append(chars[i]); shown += 1; i += 1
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
            var take: Int
            if rest.count <= room {
                take = rest.count
            } else {
                // The last space that leaves something on this line and the rest of the word for the next.
                let start = rest.startIndex
                let shown = rest.prefix { $0.c == " " }.count
                take = room
                var j = room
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

    /// Where an indented row's description starts: after the first gap of two or more spaces that follows its first
    /// word. Nil for a row without one.
    private static func descriptionColumn(_ cells: [Character]) -> Int? {
        var i = cells.prefix { $0 == " " }.count
        while i < cells.count {
            if cells[i] == " ", i + 1 < cells.count, cells[i + 1] == " " {
                var j = i
                while j < cells.count, cells[j] == " " { j += 1 }
                return j < cells.count ? j : nil
            }
            i += 1
        }
        return nil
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
