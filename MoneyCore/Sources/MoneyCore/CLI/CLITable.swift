// Plain-text tables for the terminal: columns split by two spaces, numbers flush right, widths counted by Character.
import Foundation

struct CLITable {
    enum Align { case left, right }

    var columns: [(title: String, align: Align)]
    var rows: [[String]] = []

    init(_ columns: [(String, Align)]) {
        self.columns = columns.map { (title: $0.0, align: $0.1) }
    }

    mutating func add(_ cells: [String]) {
        rows.append(cells)
    }

    /// One line per row, header first; no line ends in spaces.
    func lines() -> [String] {
        let header = columns.map { Self.clean($0.title) }
        let body = rows.map { row in columns.indices.map { $0 < row.count ? Self.clean(row[$0]) : "" } }
        let widths = columns.indices.map { c in ([header[c]] + body.map { $0[c] }).map(\.count).max() ?? 0 }
        func line(_ cells: [String]) -> String {
            let padded = columns.indices.map { c -> String in
                let gap = String(repeating: " ", count: widths[c] - cells[c].count)
                return columns[c].align == .right ? gap + cells[c] : cells[c] + gap
            }
            return Self.trimmed(padded.joined(separator: "  "))
        }
        return [line(header)] + body.map(line)
    }

    /// `label  value` lines, with the labels padded to one width.
    static func pairs(_ items: [(String, String)]) -> [String] {
        let width = items.map { clean($0.0).count }.max() ?? 0
        return items.map { label, value in
            let l = clean(label)
            return trimmed(l + String(repeating: " ", count: width - l.count) + "  " + clean(value))
        }
    }

    /// A cell on one line: every control character (newline, tab, return, …) becomes one space.
    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isBreak(scalar) { out.append(" ") } else { out.append(scalar) }
        }
        return String(out)
    }

    /// Like `clean`, but keeps newlines, for prose that is meant to span lines.
    static func cleanKeepingNewlines(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" || !isBreak(scalar) { out.append(scalar) } else { out.append(" ") }
        }
        return String(out)
    }

    private static func isBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }

    private static func trimmed(_ line: String) -> String {
        var s = Substring(line)
        while s.last == " " { s.removeLast() }
        return String(s)
    }
}
