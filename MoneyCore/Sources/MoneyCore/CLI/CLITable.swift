// Plain-text tables for the terminal: columns split by two spaces, numbers flush right. Widths are counted by Character
// with no width (one-shot output, byte for byte as it always was), and in terminal columns once fitted to one.
// Lines are runs of text with an optional style; colour, when on, wraps a run's text once it has been made safe.
import Foundation

/// How a run of text looks on a colour terminal. These codes are the only control characters a table ever prints,
/// and only around text that has already been made safe.
enum CLIStyle: Sendable {
    case bold, dim, good, warn, bad

    var code: String {
        switch self {
        case .bold: "\u{1B}[1m"
        case .dim: "\u{1B}[2m"
        case .good: "\u{1B}[32m"
        case .warn: "\u{1B}[33m"
        case .bad: "\u{1B}[31m"
        }
    }

    static let reset = "\u{1B}[0m"
}

/// A run of text on a line, and how it looks.
struct CLISpan {
    var text: String
    var style: CLIStyle?

    init(_ text: String, _ style: CLIStyle? = nil) {
        self.text = text
        self.style = style
    }
}

/// One printed line (or, for prose, one run that may hold newlines).
struct CLILine {
    var spans: [CLISpan]
    /// A table's header or row, laid out by its fit: never wrapped.
    var isTableRow = false

    init(_ text: String, _ style: CLIStyle? = nil) { spans = [CLISpan(text, style)] }
    init(spans: [CLISpan]) { self.spans = spans }

    static let blank = CLILine("")

    /// Every run made safe for the terminal (newlines kept, for prose); with colour, its style's code around it.
    func printed(color: Bool) -> String {
        spans.map { span in
            let text = CLIText.safe(span.text)
            guard color, let style = span.style, !text.isEmpty else { return text }
            return style.code + text + CLIStyle.reset
        }.joined()
    }

    /// Without the spaces at its end.
    func trimmed() -> CLILine {
        var spans = spans
        while let last = spans.last {
            let kept = String(last.text.reversed().drop { $0 == " " }.reversed())
            if kept.isEmpty { spans.removeLast(); continue }
            spans[spans.count - 1].text = kept
            break
        }
        return CLILine(spans: spans)
    }
}

struct CLITable {
    enum Align { case left, right }

    var columns: [(title: String, align: Align)]
    var rows: [(cells: [String], styles: [Int: CLIStyle])] = []
    /// Set by `fit`: the width the lines should stay within, and the column titles to drop to get there, in order.
    private var fitWidth: Int?
    private var dropOrder: [String] = []

    init(_ columns: [(String, Align)]) {
        self.columns = columns.map { (title: $0.0, align: $0.1) }
    }

    /// One row; `styles` picks a look for some of its cells, by column.
    mutating func add(_ cells: [String], styles: [Int: CLIStyle?] = [:]) {
        rows.append((cells: cells, styles: styles.compactMapValues { $0 }))
    }

    /// Asks for lines no wider than `width` columns (nil: no limit, and nothing changes): columns named in `order`
    /// are dropped, first to last, until the table fits. If it still doesn't, the widest text (left-aligned) column is
    /// narrowed a column at a time, the leftmost when two are as wide, its longer cells cut and ending in "…".
    /// A column is never narrower than its title, and money and numbers (right-aligned) are never cut, so a table
    /// that still doesn't fit is left to the caller's clip.
    mutating func fit(_ width: Int?, dropping order: [String]) {
        fitWidth = width
        dropOrder = order
    }

    /// One line per row, header first (bold); no line ends in spaces.
    func lines() -> [CLILine] {
        let header = columns.map { Self.clean($0.title) }
        let body = rows.map { row in columns.indices.map { $0 < row.cells.count ? Self.clean(row.cells[$0]) : "" } }
        func measure(_ s: String) -> Int { fitWidth == nil ? s.count : CLIScreenText.width(s) }
        var widths = columns.indices.map { c in ([header[c]] + body.map { $0[c] }).map(measure).max() ?? 0 }
        var shown = Array(columns.indices)
        if let limit = fitWidth {
            func total() -> Int { shown.map { widths[$0] }.reduce(0, +) + 2 * max(0, shown.count - 1) }
            for title in dropOrder where total() > limit {
                if let c = shown.first(where: { header[$0] == title }), c != 0 { shown.removeAll { $0 == c } }
            }
            while total() > limit {
                var widest: Int?
                for c in shown where columns[c].align == .left && widths[c] > measure(header[c]) {
                    if widest.map({ widths[c] > widths[$0] }) ?? true { widest = c }
                }
                guard let c = widest else { break }
                widths[c] -= 1
            }
        }
        func line(_ cells: [String], style: (Int) -> CLIStyle?) -> CLILine {
            var spans: [CLISpan] = []
            for (n, c) in shown.enumerated() {
                if n > 0 { spans.append(CLISpan("  ")) }
                let cell = fitWidth == nil ? cells[c] : Self.cut(cells[c], to: widths[c])
                let gap = CLISpan(String(repeating: " ", count: widths[c] - measure(cell)))
                if columns[c].align == .right { spans.append(gap) }
                spans.append(CLISpan(cell, style(c)))
                if columns[c].align == .left { spans.append(gap) }
            }
            var row = CLILine(spans: spans).trimmed()
            row.isTableRow = true
            return row
        }
        return [line(header) { _ in .bold }] + zip(body, rows).map { cells, row in line(cells) { row.styles[$0] } }
    }

    /// `label  value` lines, with the labels padded to one width; `styles` picks a look for some values, by label.
    static func pairs(_ items: [(String, String)], styles: [String: CLIStyle?] = [:]) -> [CLILine] {
        let width = items.map { clean($0.0).count }.max() ?? 0
        return items.map { label, value in
            let l = clean(label)
            return CLILine(spans: [CLISpan(l + String(repeating: " ", count: width - l.count) + "  "),
                                   CLISpan(clean(value), styles[label] ?? nil)]).trimmed()
        }
    }

    /// What CLIFormat writes after a name. A cut name keeps it whole.
    static let pending = " (pending)", hidden = " (hidden)"
    static let marks = [pending, hidden]

    /// `text` in at most `width` columns: longer text keeps its start, without the spaces at its end, and "…", then
    /// its mark (see `marks`) when there's room for a Character of the name too.
    static func cut(_ text: String, to width: Int) -> String {
        guard CLIScreenText.width(text) > width else { return text }
        let mark = marks.first { text.hasSuffix($0) && $0.count + 2 <= width } ?? ""
        var kept = "", used = 0
        for c in text.dropLast(mark.count) {
            used += CLIScreenText.columns(c)
            if used > width - 1 - mark.count { break }
            kept.append(c)
        }
        return String(kept.reversed().drop { $0 == " " }.reversed()) + "…" + mark
    }

    /// A cell on one line: every control character (newline, tab, return, escape, …) becomes one space.
    static func clean(_ text: String) -> String {
        CLIText.safe(text, keep: [])
    }

    /// Like `clean`, but keeps newlines, for prose that is meant to span lines.
    static func cleanKeepingNewlines(_ text: String) -> String {
        CLIText.safe(text)
    }
}
