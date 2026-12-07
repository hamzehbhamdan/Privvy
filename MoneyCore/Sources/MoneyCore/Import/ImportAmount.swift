import Foundation

/// A money amount as printed on a statement.
struct AmountToken: Hashable, Sendable {
    enum Marker: Hashable, Sendable { case credit, debit }
    /// Signed as printed: a leading or trailing minus or parentheses make it negative.
    var cents: Int64
    var marker: Marker?
    var fractionDigits: Int

    /// For running balances: "DR" means overdrawn.
    var balanceValue: Int64 { marker == .debit ? -abs(cents) : cents }
}

enum AmountParser {
    /// `decimalComma`: true when the file writes 1.234,56; false for 1,234.56; nil to guess from the text.
    static func parse(_ raw: String, decimalComma: Bool? = nil) -> AmountToken? {
        var s = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 32 else { return nil }
        var marker: AmountToken.Marker?
        let lower = s.lowercased()
        if lower.hasSuffix("cr") { marker = .credit; s.removeLast(2) } else if lower.hasSuffix("dr") { marker = .debit; s.removeLast(2) }
        s = s.trimmingCharacters(in: .whitespaces)
        for sym in ["$", "£", "€", "¥"] { s = s.replacingOccurrences(of: sym, with: "") }
        for code in ["USD", "GBP", "EUR"] { s = s.replacingOccurrences(of: code, with: "", options: .caseInsensitive) }
        s = s.trimmingCharacters(in: .whitespaces)
        var negative = false
        if s.hasPrefix("("), s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("-") { negative = true; s.removeFirst() } else if s.hasPrefix("+") { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("-") { negative = true; s.removeLast() } else if s.hasSuffix("+") { s.removeLast() }
        s = s.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        var body = ""
        for ch in s {
            if (ch >= "0" && ch <= "9") || ch == "." || ch == "," { body.append(ch) }
            else if ch == " " || ch == "'" || ch == "\u{2019}" { continue }
            else { return nil }
        }
        guard body.contains(where: { $0 >= "0" && $0 <= "9" }) else { return nil }

        let dot = body.lastIndex(of: "."), comma = body.lastIndex(of: ",")
        var decimalChar: Character?
        if let d = dot, let c = comma {
            decimalChar = d > c ? "." : ","
        } else if comma != nil {
            let parts = body.split(separator: ",", omittingEmptySubsequences: false)
            if let hint = decimalComma {
                decimalChar = (hint && parts.count == 2) ? "," : nil
            } else {
                decimalChar = (parts.count == 2 && parts[1].count != 3) ? "," : nil
            }
        } else if dot != nil {
            let parts = body.split(separator: ".", omittingEmptySubsequences: false)
            if decimalComma == true {
                decimalChar = (parts.count == 2 && parts[1].count != 3) ? "." : nil
            } else {
                decimalChar = parts.count == 2 ? "." : nil
            }
        }
        var whole = "", frac = ""
        if let dc = decimalChar, let idx = body.lastIndex(of: dc) {
            whole = String(body[..<idx]).filter { $0 >= "0" && $0 <= "9" }
            frac = String(body[body.index(after: idx)...])
            guard frac.allSatisfy({ $0 >= "0" && $0 <= "9" }), !(whole.isEmpty && frac.isEmpty) else { return nil }
        } else {
            whole = body.filter { $0 >= "0" && $0 <= "9" }
        }
        var fracDigits = frac.count
        if fracDigits > 2 {
            guard frac.dropFirst(2).allSatisfy({ $0 == "0" }) else { return nil }
            frac = String(frac.prefix(2)); fracDigits = 2
        }
        // At most 11 whole digits (under $100 billion) so sums over a capped file can't overflow Int64.
        guard whole.drop(while: { $0 == "0" }).count <= 11 else { return nil }
        let w = Int64(whole.isEmpty ? "0" : whole) ?? 0
        let f = Int64(frac.isEmpty ? "0" : frac) ?? 0
        let fc = fracDigits == 1 ? f * 10 : f
        let v = w * 100 + fc
        return AmountToken(cents: negative ? -v : v, marker: marker, fractionDigits: fracDigits)
    }

    /// A printed amount in running text: exactly two decimals ("1,234.56", "12,50", "45.00 CR", "(12.00)").
    static func looksLikeAmount(_ raw: String) -> Bool {
        guard let t = parse(raw) else { return false }
        return t.fractionDigits == 2
    }

    /// True when the numbers in the file use a decimal comma (1.234,56 or 12,50).
    static func detectDecimalComma(_ strings: [String]) -> Bool {
        var commaVotes = 0, dotVotes = 0
        for s in strings {
            let t = s.filter { ($0 >= "0" && $0 <= "9") || $0 == "." || $0 == "," }
            guard t.contains(where: { $0 >= "0" && $0 <= "9" }) else { continue }
            guard let i = t.lastIndex(where: { $0 == "." || $0 == "," }) else { continue }
            let after = t[t.index(after: i)...]
            guard after.count == 2, i != t.startIndex else { continue }
            if t[i] == "," { commaVotes += 1 } else { dotVotes += 1 }
        }
        return commaVotes > dotVotes
    }
}
