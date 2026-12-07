import Foundation

/// Formatting and parsing of integer-cent money. No Double is ever used for the stored value.
public enum MoneyFormat {
    /// "$1,234.56", "-$12.00", "+$5.00". `signed` adds "+" to positive amounts.
    public static func string(_ cents: Cents, showCents: Bool = true, signed: Bool = false,
                              locale: Locale = .current) -> String {
        let magnitude = cents.magnitude
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = locale
        formatter.minimumFractionDigits = showCents ? 2 : 0
        formatter.maximumFractionDigits = showCents ? 2 : 0
        formatter.roundingMode = .halfUp
        let dollars = Decimal(magnitude) / 100
        let body = formatter.string(from: NSDecimalNumber(decimal: dollars)) ?? "\(dollars)"
        // A value that rounds to zero dollars gets no sign.
        let isZero = magnitude == 0 || (!showCents && magnitude < 50)
        if isZero { return body }
        if cents < 0 { return "-" + body }
        return signed ? "+" + body : body
    }

    /// Short form for tight spaces: "$850", "$1.2K", "$12K", "$1.2M". Whole-dollar precision.
    public static func compact(_ cents: Cents, locale: Locale = .current) -> String {
        let symbol = locale.currencySymbol ?? "$"
        let magnitude = cents.magnitude
        let dollars = (magnitude + 50) / 100
        let sign = (cents < 0 && dollars > 0) ? "-" : ""
        func scaled(_ tenths: UInt64, _ suffix: String) -> String {
            let whole = tenths / 10, frac = tenths % 10
            return frac == 0 ? "\(whole)\(suffix)" : "\(whole).\(frac)\(suffix)"
        }
        if dollars < 1_000 { return "\(sign)\(symbol)\(dollars)" }
        if dollars < 10_000 {
            let tenths = (dollars + 50) / 100          // tenths of thousands
            return "\(sign)\(symbol)\(scaled(tenths, "K"))"
        }
        if dollars < 999_500 {
            let thousands = (dollars + 500) / 1_000
            return "\(sign)\(symbol)\(thousands)K"
        }
        if dollars < 10_000_000 {
            let tenths = (dollars + 50_000) / 100_000  // tenths of millions
            return "\(sign)\(symbol)\(scaled(tenths, "M"))"
        }
        return "\(sign)\(symbol)\((dollars + 500_000) / 1_000_000)M"
    }

    /// Parses user input like "1,234.5", "$12", "-3.99", "(12.00)" into cents. Extra decimals round half up.
    public static func parse(_ text: String) -> Cents? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast())
        }
        s = s.replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
        if s.hasPrefix("-") { negative.toggle(); s.removeFirst() }
        else if s.hasPrefix("+") { s.removeFirst() }
        guard !s.isEmpty else { return nil }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let whole = String(parts[0]), frac = parts.count == 2 ? String(parts[1]) : ""
        guard whole.allSatisfy(\.isASCIIDigit), frac.allSatisfy(\.isASCIIDigit),
              !(whole.isEmpty && frac.isEmpty), whole.count <= 15 else { return nil }
        var cents = (Int64(whole.isEmpty ? "0" : whole) ?? 0) * 100
        let digits = Array(frac)
        if digits.count >= 1 { cents += Int64(String(digits[0]))! * 10 }
        if digits.count >= 2 { cents += Int64(String(digits[1]))! }
        if digits.count >= 3, let third = Int64(String(digits[2])), third >= 5 { cents += 1 }
        return negative ? -cents : cents
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
