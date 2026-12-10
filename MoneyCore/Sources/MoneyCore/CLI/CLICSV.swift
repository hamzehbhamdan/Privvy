// CSV as RFC 4180 describes it: CRLF after every row, a header row, and quotes around any field that needs them.
import Foundation

enum CLICSV {
    static func render(header: [String], rows: [[String]]) -> String {
        ([header] + rows).map { $0.map(field).joined(separator: ",") + "\r\n" }.joined()
    }

    static func field(_ text: String) -> String {
        let needsQuotes = text.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\r" || $0 == "\n" }
        return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }

    /// Cents as plain dollars with two places and no symbol (`-12.50`), which spreadsheets read as a number.
    static func dollars(_ cents: Int64) -> String {
        let magnitude = cents.magnitude
        let fraction = magnitude % 100
        return "\(cents < 0 ? "-" : "")\(magnitude / 100).\(fraction < 10 ? "0" : "")\(fraction)"
    }

    static func dollars(orBlank cents: Int64?) -> String {
        cents.map { dollars($0) } ?? ""
    }
}
