import Foundation

/// Works out simple arithmetic a model asks for ("1,240.50 - 980", "(412.30 + 88) / 3"), exactly, in decimal.
/// The model never does sums itself: it asks, and the app's answer becomes a figure the answer may use.
///
/// Numbers may carry "$" and thousands commas. Supports + - * / and parentheses, nothing else. Nil for anything it
/// can't read, division by zero, or an expression longer than 200 characters.
public enum Arithmetic {
    public static func evaluate(_ expression: String) -> Decimal? {
        guard expression.count <= 200 else { return nil }
        var parser = Parser(tokens: tokens(expression) ?? [])
        guard !parser.tokens.isEmpty, let value = parser.expression(), parser.atEnd else { return nil }
        return value
    }

    /// The result rounded to cents (half away from zero), for showing as money.
    public static func cents(_ expression: String) -> Cents? {
        guard var value = evaluate(expression) else { return nil }
        value *= 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)   // .plain: halves go away from zero
        return Cents(truncating: NSDecimalNumber(decimal: rounded))
    }

    /// The numbers an expression uses, in order; nil when it can't be read.
    public static func numbers(in expression: String) -> [Decimal]? {
        guard expression.count <= 200, let t = tokens(expression) else { return nil }
        return t.compactMap { if case .number(let d) = $0 { d } else { nil } }
    }

    /// The first number in `expression` that is neither one of `known` (to within a dollar, so a figure written
    /// without its cents still counts) nor a small whole number such as a count of months or 100 for a percentage.
    /// Nil when every number is one of those. A model's arithmetic must only use figures tools gave it.
    public static func unknownNumber(in expression: String, known: [Cents]) -> Decimal? {
        let figures = known.map { abs($0) }
        for number in numbers(in: expression) ?? [] {
            var source = number, whole = Decimal(), scaled = number * 100, cents = Decimal()
            NSDecimalRound(&whole, &source, 0, .plain)
            NSDecimalRound(&cents, &scaled, 0, .plain)
            if number == whole, number <= 366 { continue }
            let c = Cents(truncating: NSDecimalNumber(decimal: cents))
            if figures.contains(where: { abs($0 - c) <= 100 }) { continue }
            return number
        }
        return nil
    }

    enum Token: Equatable { case number(Decimal), op(Character), open, close }

    static func tokens(_ text: String) -> [Token]? {
        var out: [Token] = []
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c.isWhitespace || c == "$" { i = text.index(after: i); continue }
            if "+-*/×÷".contains(c) {
                out.append(.op(c == "×" ? "*" : c == "÷" ? "/" : c))
                i = text.index(after: i)
            } else if c == "(" {
                out.append(.open); i = text.index(after: i)
            } else if c == ")" {
                out.append(.close); i = text.index(after: i)
            } else if c.isNumber || c == "." {
                var j = i
                var digits = ""
                while j < text.endIndex, text[j].isNumber || text[j] == "." || text[j] == "," {
                    if text[j] != "," { digits.append(text[j]) }
                    j = text.index(after: j)
                }
                guard digits.filter({ $0 == "." }).count <= 1, digits != ".",
                      let d = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
                out.append(.number(d))
                i = j
            } else {
                return nil
            }
        }
        return out
    }

    struct Parser {
        var tokens: [Token]
        var pos = 0
        var atEnd: Bool { pos == tokens.count }

        mutating func peek() -> Token? { pos < tokens.count ? tokens[pos] : nil }

        // expression := term (('+' | '-') term)*
        mutating func expression() -> Decimal? {
            guard var value = term() else { return nil }
            while case .op(let o)? = peek(), o == "+" || o == "-" {
                pos += 1
                guard let rhs = term() else { return nil }
                value = o == "+" ? value + rhs : value - rhs
            }
            return value
        }

        // term := factor (('*' | '/') factor)*
        mutating func term() -> Decimal? {
            guard var value = factor() else { return nil }
            while case .op(let o)? = peek(), o == "*" || o == "/" {
                pos += 1
                guard let rhs = factor() else { return nil }
                if o == "*" { value *= rhs } else {
                    guard rhs != 0 else { return nil }
                    value /= rhs
                }
            }
            return value
        }

        // factor := number | '(' expression ')' | '-' factor | '+' factor
        mutating func factor() -> Decimal? {
            guard let t = peek() else { return nil }
            pos += 1
            switch t {
            case .number(let d): return d
            case .op("-"): return factor().map { -$0 }
            case .op("+"): return factor()
            case .open:
                guard let v = expression(), peek() == .close else { return nil }
                pos += 1
                return v
            default: return nil
            }
        }
    }
}
