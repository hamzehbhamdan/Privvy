import Foundation

/// Writes a table as CSV (RFC 4180): UTF-8 with a byte-order mark so Excel reads accents and symbols right, a header
/// row, and CRLF line ends. Amounts are plain numbers ("-12.34") and dates are yyyy-mm-dd, so spreadsheets sort and
/// add them up.
public enum CSVWriter {
    public static func data(_ table: ExportTable) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(text(table).utf8)
    }

    /// The same CSV without the byte-order mark, for programs that read it from standard output.
    public static func text(_ table: ExportTable) -> String {
        var lines = [table.columns.map { field($0.title) }.joined(separator: ",")]
        for row in table.rows { lines.append(row.map(field).joined(separator: ",")) }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func field(_ cell: ExportCell) -> String {
        switch cell {
        case .text(let s): field(s)
        case .money(let c): plain(Decimal(c) / 100, places: 2)
        case .dollars(let d): plain(d, places: nil)
        case .number(let d): plain(d, places: nil)
        case .day(let d): d.iso
        case .empty: ""
        }
    }

    /// Quoted when it holds a comma, quote or line break. Text a spreadsheet would run as a formula (it starts with
    /// =, +, -, @ or a tab) gets a leading apostrophe, so a merchant name can never run as one.
    static func field(_ s: String) -> String {
        var s = s
        if let first = s.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) { s = "'" + s }
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) || s.hasPrefix(" ") || s.hasSuffix(" ")
        else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// "1234.5" as "1234.50" with `places`, or as short as it can be without them. Never grouped, never in
    /// scientific notation, always with a dot.
    static func plain(_ value: Decimal, places: Int?) -> String {
        var v = value
        if let places {
            var rounded = Decimal()
            NSDecimalRound(&rounded, &v, places, .plain)
            v = rounded
        }
        var s = (v as NSDecimalNumber).description(withLocale: Locale(identifier: "en_US_POSIX"))
        if let places, places > 0 {
            let decimals = s.firstIndex(of: ".").map { s.distance(from: $0, to: s.endIndex) - 1 } ?? -1
            if decimals < 0 { s += "." + String(repeating: "0", count: places) }
            else if decimals < places { s += String(repeating: "0", count: places - decimals) }
        }
        return s
    }
}
