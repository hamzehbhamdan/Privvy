import Foundation
@testable import MoneyCore

/// Made-up statements laid out like real ones: words with x positions as fractions of the page width.
enum StmtFx {
    static let cw = 0.009

    static func words(_ text: String, x: Double) -> [TextWord] {
        var out: [TextWord] = []
        var cx = x
        for part in text.split(separator: " ") {
            let w = Double(part.count) * cw
            out.append(TextWord(text: String(part), x: cx, width: w))
            cx += w + cw
        }
        return out
    }

    static func right(_ text: String, edge: Double) -> [TextWord] {
        words(text, x: edge - Double(text.count) * cw)
    }

    static func line(_ page: Int, _ y: Double, _ parts: [[TextWord]]) -> TextLine {
        TextLine(page: page, y: y, words: parts.flatMap { $0 }.sorted { $0.x < $1.x })
    }

    static func text(_ page: Int, _ y: Double, _ s: String, x: Double = 0.06) -> TextLine {
        line(page, y, [words(s, x: x)])
    }

    // MARK: UK style: Date | Payment type and details | Paid out | Paid in | Balance

    struct Entry {
        var date: String?
        var desc: String
        var out: String?
        var inn: String?
        var bal: String?
        var wrap: String?
        init(_ date: String?, _ desc: String, out: String? = nil, inn: String? = nil, bal: String? = nil, wrap: String? = nil) {
            self.date = date; self.desc = desc; self.out = out; self.inn = inn; self.bal = bal; self.wrap = wrap
        }
    }

    struct UKStatementPage {
        var bf: String
        var entries: [Entry]
        var cf: String
    }

    static let outEdge = 0.62, inEdge = 0.74, balEdge = 0.90, descX = 0.22

    static func ukStatement(pages: [UKStatementPage], statementDate: String, opening: String) -> [TextLine] {
        var lines: [TextLine] = []
        for (p, page) in pages.enumerated() {
            var y = 0.05
            func add(_ parts: [[TextWord]]) { lines.append(line(p, y, parts)); y += 0.025 }
            add([words("BARCLAYS BANK UK PLC", x: 0.06)])
            add([words("Your Statement", x: 0.06)])
            if p == 0 {
                add([words("Statement date: \(statementDate)", x: 0.06)])
                add([words("Sort code 40-12-34 Account number 12345678", x: 0.06)])
                add([words("Opening Balance", x: 0.06), right(opening, edge: balEdge)])
            }
            y = 0.20
            add([words("Date", x: 0.06), words("Payment type and details", x: descX), right("Paid out", edge: outEdge),
                 right("Paid in", edge: inEdge), right("Balance", edge: balEdge)])
            add([words("BALANCE BROUGHT FORWARD", x: descX), right(page.bf, edge: balEdge)])
            for e in page.entries {
                var parts: [[TextWord]] = []
                if let d = e.date { parts.append(words(d, x: 0.06)) }
                parts.append(words(e.desc, x: descX))
                if let o = e.out { parts.append(right(o, edge: outEdge)) }
                if let i = e.inn { parts.append(right(i, edge: inEdge)) }
                if let b = e.bal { parts.append(right(b, edge: balEdge)) }
                add(parts)
                if let w = e.wrap { add([words(w, x: descX)]) }
            }
            add([words("BALANCE CARRIED FORWARD", x: descX), right(page.cf, edge: balEdge)])
            lines.append(text(p, 0.95, "Page \(p + 1) of \(pages.count)"))
        }
        return lines
    }

    static func ukNovember() -> [TextLine] {
        ukStatement(pages: [
            UKStatementPage(bf: "1,200.00", entries: [
                Entry("03 Nov 26", "VIS TESCO STORES 3214", out: "45.20"),
                Entry(nil, "DD NETFLIX.COM", out: "10.99", bal: "1,143.81"),
                Entry("05 Nov 26", "CR ACME PAYROLL LTD", inn: "2,500.00"),
                Entry(nil, "TFR J SMITH RENT", out: "750.00", wrap: "NOVEMBER 2026 REF 8841"),
                Entry(nil, "ATM LLOYDS BANK HIGH ST", out: "50.00", bal: "2,843.81"),
            ], cf: "2,843.81"),
            UKStatementPage(bf: "2,843.81", entries: [
                Entry("12 Nov 26", "VIS AMAZON UK MARKETPLACE", out: "23.99"),
                Entry(nil, "VIS SHELL 4451", out: "40.00", bal: "2,779.82"),
                Entry("28 Nov 26", "CR HMRC TAX REFUND", inn: "120.00", bal: "2,899.82"),
                Entry("30 Nov 26", "DR VODAFONE LTD", out: "35.00", bal: "2,864.82"),
            ], cf: "2,864.82"),
        ], statementDate: "30 November 2026", opening: "1,200.00")
    }

    /// Same bank, next month: different rows, same layout.
    static func ukDecember() -> [TextLine] {
        ukStatement(pages: [
            UKStatementPage(bf: "2,864.82", entries: [
                Entry("02 Dec 26", "VIS WAITROSE 0042", out: "62.10"),
                Entry("04 Dec 26", "CR ACME PAYROLL LTD", inn: "2,500.00", bal: "5,302.72"),
                Entry("06 Dec 26", "DD GYM MEMBERSHIP", out: "30.00", bal: "5,272.72"),
            ], cf: "5,272.72"),
        ], statementDate: "31 December 2026", opening: "2,864.82")
    }

    // MARK: Single amount column

    /// Rows are (date, description, amount text, optional balance text).
    static func singleColumn(title: String, period: String, header: [String], preface: [String], rows: [(String, String, String)],
                             trailer: [String], amountEdge: Double = 0.88) -> [TextLine] {
        var lines: [TextLine] = []
        var y = 0.05
        func add(_ parts: [[TextWord]]) { lines.append(line(0, y, parts)); y += 0.025 }
        add([words(title, x: 0.06)])
        add([words(period, x: 0.06)])
        for p in preface {
            let parts = p.components(separatedBy: "|")
            add(parts.count == 2 ? [words(parts[0], x: 0.06), right(parts[1], edge: amountEdge)] : [words(p, x: 0.06)])
        }
        y += 0.025
        add([words(header[0], x: 0.06), words(header[1], x: 0.16), right(header[2], edge: amountEdge)])
        for r in rows { add([words(r.0, x: 0.06), words(r.1, x: 0.16), right(r.2, edge: amountEdge)]) }
        for t in trailer {
            let parts = t.components(separatedBy: "|")
            add(parts.count == 2 ? [words(parts[0], x: 0.06), right(parts[1], edge: amountEdge)] : [words(t, x: 0.06)])
        }
        return lines
    }

    static func usBank() -> [TextLine] {
        singleColumn(title: "FIRST CITY BANK Checking", period: "Statement period 11/01/2026 - 11/30/2026",
                     header: ["Date", "Description", "Amount"], preface: ["Beginning balance|3,000.00"],
                     rows: [("11/02", "ACH DEPOSIT ACME PAYROLL", "2,000.00"), ("11/03", "WHOLE FOODS MARKET", "-64.12"),
                            ("11/10", "NETFLIX.COM", "-15.49"), ("11/15", "TRANSFER TO SAVINGS", "-500.00"),
                            ("11/29", "INTEREST PAID", "0.85")],
                     trailer: ["Ending balance|4,421.24"])
    }

    static func creditCard() -> [TextLine] {
        singleColumn(title: "Orchard Rewards Card", period: "Billing period 11/01/2026 - 11/30/2026",
                     header: ["Date", "Description", "Amount"],
                     preface: ["Previous balance|$1,200.00", "Minimum payment due|$35.00"],
                     rows: [("11/04", "AMAZON MKTPLACE", "$54.20"), ("11/06", "PAYMENT THANK YOU", "-$500.00"),
                            ("11/09", "UBER TRIP", "$23.45"), ("11/12", "SHELL OIL", "$41.10"),
                            ("11/18", "TRADER JOES", "$87.63"), ("11/25", "RESTAURANT LUNA", "$120.00"),
                            ("11/27", "RETURN AMAZON", "-$12.50")],
                     trailer: ["New balance|$1,013.88"])
    }

    // MARK: Amount and balance columns without recognizable headings

    /// "Metro Bank": Date | Details | Total (running balance) | Money (the amount). Neither column heading says which is which.
    static func oddColumns(rows: [(String, String, String, String)], firstLine: String = "Metro Bank statement") -> [TextLine] {
        var lines: [TextLine] = []
        var y = 0.05
        func add(_ parts: [[TextWord]]) { lines.append(line(0, y, parts)); y += 0.025 }
        add([words(firstLine, x: 0.06)])
        y = 0.15
        add([words("Date", x: 0.06), words("Details", x: 0.16), right("Total", edge: 0.70), right("Money", edge: 0.88)])
        for r in rows { add([words(r.0, x: 0.06), words(r.1, x: 0.16), right(r.2, edge: 0.70), right(r.3, edge: 0.88)]) }
        return lines
    }
}
