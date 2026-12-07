import Foundation

/// RFC 4180 CSV reader with delimiter detection.
public enum CSVParser {
    /// RFC 4180: quoted fields, embedded commas/newlines/"" escapes, UTF-8 BOM, CRLF. Detects the delimiter (comma, semicolon or tab)
    /// from the first lines. Drops fully empty rows.
    public static func parse(_ text: String) -> [[String]] {
        var scalars = Array(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        let delimiter = detectDelimiter(scalars)
        return split(scalars, delimiter: delimiter).filter { row in
            !row.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    static func detectDelimiter(_ scalars: [Unicode.Scalar]) -> Unicode.Scalar {
        let prefix = Array(scalars.prefix(20_000))
        var best: Unicode.Scalar = ","
        var bestScore = 0
        for d: Unicode.Scalar in [",", ";", "\t"] {
            var rows = split(prefix, delimiter: d).filter { !($0.count == 1 && $0[0].isEmpty) }
            if scalars.count > prefix.count, !rows.isEmpty { rows.removeLast() } // may be cut mid-row
            let sample = Array(rows.prefix(10))
            guard !sample.isEmpty else { continue }
            var freq: [Int: Int] = [:]
            for r in sample { freq[r.count, default: 0] += 1 }
            guard let modal = freq.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }), modal.key > 1 else { continue }
            let score = modal.value * 1000 + modal.key
            if score > bestScore { bestScore = score; best = d }
        }
        return best
    }

    static func split(_ s: [Unicode.Scalar], delimiter: Unicode.Scalar) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var i = 0
        let n = s.count
        while i < n {
            let c = s[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < n, s[i + 1] == "\"" { field.append("\""); i += 2; continue }
                    inQuotes = false
                    i += 1
                    continue
                }
                field.append(c)
                i += 1
            } else if c == "\"" {
                if field.allSatisfy({ $0 == " " }) { field = String.UnicodeScalarView(); inQuotes = true } else { field.append(c) }
                i += 1
            } else if c == delimiter {
                row.append(String(field)); field = String.UnicodeScalarView()
                i += 1
            } else if c == "\r" || c == "\n" {
                if c == "\r", i + 1 < n, s[i + 1] == "\n" { i += 1 }
                row.append(String(field)); field = String.UnicodeScalarView()
                rows.append(row); row = []
                i += 1
            } else {
                field.append(c)
                i += 1
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(String(field))
            rows.append(row)
        }
        return rows
    }
}
