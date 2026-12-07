import Foundation

enum BalanceEngine {
    /// How many printed running balances agree with the amounts, for balance = previous + direction * amount.
    static func matchCount(_ rows: [ParsedRow], direction d: Int) -> Int {
        var last: Int64?
        var cum: Int64 = 0
        var m = 0
        for r in rows {
            cum += r.amountCents
            if let b = r.balanceCents {
                if let l = last, b == l + Int64(d) * cum { m += 1 }
                last = b; cum = 0
            }
        }
        return m
    }

    /// Rows oldest first. Statements printed newest first are reversed, judged by the running balances, else by the dates.
    static func chronological(_ rows: [ParsedRow], directions: [Int] = [1, -1]) -> [ParsedRow] {
        guard rows.count > 1 else { return rows }
        let reversed = Array(rows.reversed())
        let f = directions.map { matchCount(rows, direction: $0) }.max() ?? 0
        let r = directions.map { matchCount(reversed, direction: $0) }.max() ?? 0
        if r > f { return reversed }
        if r == f, rows[0].day > rows[rows.count - 1].day { return reversed }
        return rows
    }

    /// +1 when balance = previous + amount (amounts owed), -1 when balance = previous - amount (bank account), nil if unknown.
    static func direction(_ chron: [ParsedRow]) -> Int? {
        let plus = matchCount(chron, direction: 1), minus = matchCount(chron, direction: -1)
        if plus == minus { return nil }
        return plus > minus ? 1 : -1
    }

    static func statementBalances(_ source: ImportSource, rows: [ParsedRow]) -> (opening: Cents?, closing: Cents?) {
        var opening: Cents?, closing: Cents?
        if case .pdf(let lines) = source { (opening, closing) = PDFEngine.printedBalances(lines) }
        guard opening == nil || closing == nil, rows.contains(where: { $0.balanceCents != nil }) else { return (opening, closing) }
        let chron = chronological(rows)
        let d = Int64(direction(chron) ?? -1)
        if opening == nil, let fi = chron.firstIndex(where: { $0.balanceCents != nil }) {
            let sum = chron[0...fi].reduce(Int64(0)) { $0 + $1.amountCents }
            opening = chron[fi].balanceCents! - d * sum
        }
        if closing == nil, let li = chron.lastIndex(where: { $0.balanceCents != nil }) {
            let sum = chron[(li + 1)...].reduce(Int64(0)) { $0 + $1.amountCents }
            closing = chron[li].balanceCents! + d * sum
        }
        return (opening, closing)
    }

    static func check(rows: [ParsedRow], opening: Cents?, closing: Cents?, owed: Bool) -> BalanceCheckResult {
        guard let o = opening, let c = closing else {
            return BalanceCheckResult(status: .unavailable, openingCents: opening, closingCents: closing)
        }
        let d: Int64 = owed ? 1 : -1
        let sum = rows.reduce(Int64(0)) { $0 + $1.amountCents }
        let computed = o + d * sum
        let diff = computed - c
        if abs(diff) <= 1 { return BalanceCheckResult(status: .matches, openingCents: o, closingCents: c) }

        let chron = chronological(rows, directions: [Int(d)])
        var lastBal: Int64? = o
        var cum: Int64 = 0
        var bad: Int?
        for r in chron {
            cum += r.amountCents
            if let b = r.balanceCents {
                if let l = lastBal, abs(b - (l + d * cum)) > 1 { bad = r.id; break }
                lastBal = b; cum = 0
            }
        }
        return BalanceCheckResult(status: .mismatch(diffCents: diff, firstBadRowID: bad), openingCents: o, closingCents: c)
    }
}
