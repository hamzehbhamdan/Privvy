import Foundation

/// Formatting of integer-cent money (reading typed dollars is `Cents(dollars:)`). No Double is ever used for the stored
/// value.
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

    /// An amount as a field shows it to edit: "1234.50", "1200" for whole dollars, "-3.07". No symbol, grouping or
    /// locale, so `Cents(dollars:)` reads it back as the same cents on any device.
    public static func typed(_ cents: Cents) -> String {
        let sign = cents < 0 ? "-" : ""
        let whole = cents.magnitude / 100, frac = cents.magnitude % 100
        return frac == 0 ? "\(sign)\(whole)" : "\(sign)\(whole).\(frac < 10 ? "0" : "")\(frac)"
    }

    /// A transaction as lists show it, from its Plaid-sign amount: money in with a plus ("+$2,900.00"), money out
    /// without a sign ("$12.00").
    public static func transaction(_ amountCents: Cents, locale: Locale = .current) -> String {
        amountCents < 0 ? string(-amountCents, signed: true, locale: locale) : string(amountCents, locale: locale)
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
}
