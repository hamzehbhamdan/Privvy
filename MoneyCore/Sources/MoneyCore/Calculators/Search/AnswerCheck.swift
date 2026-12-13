import Foundation

/// Checks the dollar figures in a written answer against the figures the calculators produced, so an answer
/// never shows a number that didn't come from the data.
public enum AnswerCheck {
    /// A dollar amount as written, and how far from the exact figure its rounding allows it to be.
    struct Written: Equatable {
        var cents: Cents
        var tolerance: Cents
    }

    /// Every dollar amount written in `text`, in cents: "$1,472.38", "-$5", "$111K", "$1.2M". Signs are dropped.
    public static func amounts(in text: String) -> [Cents] { written(in: text).map(\.cents) }

    static func written(in text: String) -> [Written] {
        guard let re = try? NSRegularExpression(pattern: #"\$\s?(\d[\d,]*(?:\.\d+)?)\s?([kKmM](?![a-zA-Z]))?"#) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let digits = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
            guard let value = Decimal(string: digits) else { return nil }
            let decimals = digits.split(separator: ".").dropFirst().first?.count ?? 0
            var unit: Decimal = 100
            if m.range(at: 2).location != NSNotFound {
                unit *= ns.substring(with: m.range(at: 2)).lowercased() == "k" ? 1_000 : 1_000_000
            }
            let cents = Cents(truncating: NSDecimalNumber(decimal: (value * unit).rounded()))
            // "$35" may be $34.80 rounded or $35.40 cut short; "$1.2K" is anything from $1,150 to $1,250.
            let tolerance: Cents
            if m.range(at: 2).location != NSNotFound {
                var step = unit
                for _ in 0..<decimals { step /= 10 }
                tolerance = Cents(truncating: NSDecimalNumber(decimal: step / 2))
            } else {
                tolerance = decimals == 0 ? 99 : 0
            }
            return Written(cents: cents, tolerance: tolerance)
        }
    }

    /// The figures in `answer` that match none of `known` (as written or rounded the way people round).
    public static func unsupported(in answer: String, known: [Cents]) -> [Cents] {
        unsupported(in: answer, known: known, pairs: [])
    }

    /// The same, and a figure written to the cent also counts when it is exactly the sum or the difference of two
    /// `pairs` (two different entries): "$787.72 - $600 = $187.72". `pairs` are this question's figures only; `known`
    /// (the chat's earlier figures) count for direct matches only, as do `pairs` themselves. Whole-dollar and rounded
    /// figures still need a known figure, or invented round numbers would get through.
    public static func unsupported(in answer: String, known: [Cents] = [], pairs: [Cents]) -> [Cents] {
        let direct = (known + pairs).map { abs($0) }
        let figures = pairs.map { abs($0) }
        let set = Set(figures)
        var counts: [Cents: Int] = [:]
        for f in figures { counts[f, default: 0] += 1 }
        return written(in: answer).filter { w in
            if direct.contains(where: { abs(w.cents - $0) <= w.tolerance }) { return false }
            guard w.tolerance == 0 else { return true }
            for a in set {
                // a + b = w, or a - b = w, or b - a = w; b must be another entry (a twice when b == a).
                for b in [w.cents - a, a - w.cents, w.cents + a] where set.contains(b) && (b != a || counts[a, default: 0] > 1) {
                    return false
                }
            }
            return true
        }.map(\.cents)
    }

    /// A model's answer without the workings a small model sometimes leaves in it: a tool call written out as JSON, a
    /// sentence about calling tools ("To compare, we need to call the tools..."), or a tool's raw result pasted in (a
    /// line with the tools' "Answer:" marker partway through). `tools` are the tool names, which never belong in an
    /// answer. Empty when nothing is left.
    public static func withoutWorkings(_ text: String, tools: Set<String>) -> String {
        var text = text
        for object in JSONValue.objects(in: text).reversed() { text.removeSubrange(object.range) }
        var lines: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Answer:") { line = String(line.dropFirst("Answer:".count)).trimmingCharacters(in: .whitespaces) }
            if line.contains("Answer:") || line.hasPrefix("```") { continue }
            line = sentences(in: line).filter { !aboutTools($0, tools: tools) }.joined(separator: " ")
            if !line.isEmpty { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    /// The sentences of one line, each with its own end mark.
    static func sentences(in line: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"(?<=[.!?])\s+(?=[A-Z$\-"])"#) else { return [line] }
        let ns = line as NSString
        var out: [String] = [], start = 0
        for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: start, length: m.range.location - start)))
            start = m.range.location + m.range.length
        }
        out.append(ns.substring(from: start))
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Whether a sentence talks about the model's own tools rather than the person's money.
    static func aboutTools(_ sentence: String, tools: Set<String>) -> Bool {
        let lower = sentence.lowercased()
        if lower.range(of: #"\btools?\b|\bfunction calls?\b|\b(let me|i'll|i will|we need to|i need to) call\b"#,
                       options: .regularExpression) != nil { return true }
        // Names like categoryBreakdown; a plain word such as "spending" or "income" can't tell.
        return tools.contains { $0.contains(where: \.isUppercase) && sentence.contains($0) }
    }

    /// Whether `answer` mentions `figure`, exactly or rounded.
    public static func mentions(_ answer: String, _ figure: Cents) -> Bool {
        written(in: answer).contains { abs($0.cents - abs(figure)) <= $0.tolerance }
    }

    /// Whether `answer` states a headline. Money is matched by its amount without a sign ("$40" for a fall of $40,
    /// and "$0" or "$0.00" for nothing). A count is matched as the whole number in digits, or as a word from one to
    /// twenty.
    public static func mentions(_ answer: String, _ headline: AskHeadline) -> Bool {
        switch headline.value {
        case .money(let cents): return mentions(answer, cents)
        case .count(let n): return mentionsCount(answer, n)
        }
    }

    private static let numberWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
                                      "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
                                      "nineteen", "twenty"]

    private static func mentionsCount(_ answer: String, _ n: Int) -> Bool {
        let n = abs(n)
        // The digits, not part of a longer number, a decimal or an amount ("13", "3.5", "$3").
        let digits = n.formatted(.number.grouping(.never))
        let grouped = n.formatted(.number.grouping(.automatic))
        for shown in Set([digits, grouped]) {
            let pattern = #"(?<![\d$.,])"# + NSRegularExpression.escapedPattern(for: shown) + #"(?![\d]|[.,]\d)"#
            if answer.range(of: pattern, options: .regularExpression) != nil { return true }
        }
        if (1...20).contains(n) {
            let word = numberWords[n - 1]
            return answer.range(of: #"(?<![A-Za-z$-])"# + word + #"(?![A-Za-z])"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        return false
    }
}

private extension Decimal {
    func rounded() -> Decimal {
        var source = self, out = Decimal()
        NSDecimalRound(&out, &source, 0, .plain)
        return out
    }
}
