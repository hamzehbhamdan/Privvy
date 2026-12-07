// Makes made-up statements for trying the import flow: a UK-style PDF (two pages, three money columns,
// dates only on the first row of each day, a wrapped description) and a US-bank-style CSV. Synthetic data only.
// Usage: swift tools/make_sample_statements.swift tools/fixtures
import AppKit
import CoreText
import Foundation

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

struct Row { let date: String; let desc: [String]; let out: String; let inn: String; let bal: String }

let page1: [Row] = [
    Row(date: "01 Nov 26", desc: ["BALANCE BROUGHT FORWARD"], out: "", inn: "", bal: "2,450.00"),
    Row(date: "03 Nov 26", desc: ["VIS GREENLEAF MARKET"], out: "84.20", inn: "", bal: ""),
    Row(date: "", desc: ["DD MAPLE COURT APARTMENTS"], out: "1,850.00", inn: "", bal: "515.80"),
    Row(date: "05 Nov 26", desc: ["CR ACME PAYROLL LTD"], out: "", inn: "3,120.45", bal: "3,636.25"),
    Row(date: "08 Nov 26", desc: ["VIS CORNER COFFEE CO", "REF 88412 CARD 4471"], out: "6.75", inn: "", bal: ""),
    Row(date: "", desc: ["VIS NORTHLINE TRANSIT"], out: "32.00", inn: "", bal: "3,597.50"),
    Row(date: "12 Nov 26", desc: ["DD SKYLINE FIBER"], out: "65.00", inn: "", bal: "3,532.50"),
]
let page2: [Row] = [
    Row(date: "15 Nov 26", desc: ["VIS GREENLEAF MARKET"], out: "112.48", inn: "", bal: ""),
    Row(date: "", desc: ["BP TRANSFER FROM SAVINGS"], out: "", inn: "200.00", bal: "3,620.02"),
    Row(date: "20 Nov 26", desc: ["VIS PAGE & PLATE BOOKS"], out: "27.99", inn: "", bal: "3,592.03"),
    Row(date: "28 Nov 26", desc: ["SO RAINY DAY SAVINGS"], out: "500.00", inn: "", bal: "3,092.03"),
    Row(date: "30 Nov 26", desc: ["BALANCE CARRIED FORWARD"], out: "", inn: "", bal: "3,092.03"),
]

let W: CGFloat = 595, H: CGFloat = 842
let url = URL(fileURLWithPath: outDir).appendingPathComponent("sample-uk-statement.pdf")
var box = CGRect(x: 0, y: 0, width: W, height: H)
let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!

func draw(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat = 9, bold: Bool = false, right: Bool = false) {
    let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    let attr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.black])
    let line = CTLineCreateWithAttributedString(attr)
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    ctx.textPosition = CGPoint(x: right ? x - CGFloat(width) : x, y: H - y)
    CTLineDraw(line, ctx)
}

func header(_ n: Int) {
    draw("BARCLAYS BANK UK PLC", x: 40, y: 50, size: 20, bold: true)
    draw("Your Statement", x: 40, y: 72, size: 11)
    draw("Account Name  MR A SAMPLE", x: 330, y: 50)
    draw("Sortcode 00-00-00   Account Number 00000000", x: 330, y: 64)
    draw("01 November to 30 November 2026", x: 330, y: 78)
    draw("Page \(n) of 2", x: 520, y: 800)
    draw("Date", x: 40, y: 120, bold: true)
    draw("Payment type and details", x: 110, y: 120, bold: true)
    draw("Paid out", x: 400, y: 120, bold: true, right: true)
    draw("Paid in", x: 470, y: 120, bold: true, right: true)
    draw("Balance", x: 550, y: 120, bold: true, right: true)
}

func rows(_ list: [Row]) {
    var y: CGFloat = 142
    for r in list {
        draw(r.date, x: 40, y: y)
        for (i, d) in r.desc.enumerated() {
            draw(d, x: 110, y: y + CGFloat(i) * 13)
        }
        draw(r.out, x: 400, y: y, right: true)
        draw(r.inn, x: 470, y: y, right: true)
        draw(r.bal, x: 550, y: y, right: true)
        y += CGFloat(r.desc.count) * 13 + 6
    }
}

for (i, list) in [page1, page2].enumerated() {
    ctx.beginPDFPage(nil)
    header(i + 1)
    rows(list)
    if i == 0 {
        draw("Opening Balance 2,450.00", x: 40, y: 700)
    } else {
        draw("Closing Balance 3,092.03", x: 40, y: 700)
    }
    ctx.endPDFPage()
}
ctx.closePDF()

let csv = """
Date,Description,Amount,Balance
11/01/2026,"Opening balance",,1500.00
11/02/2026,"COSTCO WHSE #0412, SAMPLE CITY",-142.18,1357.82
11/04/2026,PAYROLL ACME INC,2400.00,3757.82
11/09/2026,NETFLOW STREAMING,-15.49,3742.33
11/15/2026,"SHELL OIL 5544, SAMPLE",-48.10,3694.23
11/22/2026,ZELLE FROM J SAMPLE,60.00,3754.23
11/28/2026,CITY WATER UTILITY,-71.35,3682.88
"""
try! csv.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("sample-bank.csv"), atomically: true, encoding: .utf8)
print("wrote \(url.path) and sample-bank.csv")

// Two made-up quarterly retirement statements (balance only): a summary with beginning/ending balances and a fund
// table whose values add up to the ending balance.
struct Quarter { let file: String; let period: String; let begin: String; let contrib: String; let change: String
                 let end: String; let funds: [(String, String, String, String)] }
let quarters = [
    Quarter(file: "sample-retirement-q3.pdf", period: "07/01/2026 - 09/30/2026", begin: "$48,210.55", contrib: "$3,000.00",
            change: "$1,422.10", end: "$52,632.65",
            funds: [("Sample 2055 Target Date Fund", "812.442", "$41.20", "$33,472.61"),
                    ("Sample S&P 500 Index Fund", "145.110", "$132.04", "$19,160.04")]),
    Quarter(file: "sample-retirement-q2.pdf", period: "04/01/2026 - 06/30/2026", begin: "$45,000.00", contrib: "$3,000.00",
            change: "$210.55", end: "$48,210.55",
            funds: [("Sample 2055 Target Date Fund", "790.115", "$39.02", "$30,830.29"),
                    ("Sample S&P 500 Index Fund", "139.870", "$124.26", "$17,380.26")]),
]
for q in quarters {
    let u = URL(fileURLWithPath: outDir).appendingPathComponent(q.file)
    var b = CGRect(x: 0, y: 0, width: W, height: H)
    let c = CGContext(u as CFURL, mediaBox: &b, nil)!
    func t(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat = 9, bold: Bool = false, right: Bool = false) {
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.black]))
        let w = CTLineGetTypographicBounds(line, nil, nil, nil)
        c.textPosition = CGPoint(x: right ? x - CGFloat(w) : x, y: H - y)
        CTLineDraw(line, c)
    }
    c.beginPDFPage(nil)
    t("SAMPLE RETIREMENT SERVICES", x: 40, y: 50, size: 16, bold: true)
    t("Quarterly 401(k) Statement", x: 40, y: 70, size: 11)
    t("Sample Company Retirement Savings Plan", x: 330, y: 50)
    t("Participant  A SAMPLE", x: 330, y: 64)
    t("Statement period: \(q.period)", x: 330, y: 78)
    t("Account Summary", x: 40, y: 120, size: 12, bold: true)
    let summary = [("Beginning Balance", q.begin), ("Contributions", q.contrib), ("Change in Value", q.change),
                   ("Ending Balance", q.end), ("Vested Balance", q.end)]
    for (i, row) in summary.enumerated() {
        t(row.0, x: 40, y: 142 + CGFloat(i) * 18, bold: row.0 == "Ending Balance")
        t(row.1, x: 300, y: 142 + CGFloat(i) * 18, bold: row.0 == "Ending Balance", right: true)
    }
    t("Your Investments", x: 40, y: 260, size: 12, bold: true)
    t("Fund", x: 40, y: 282, bold: true); t("Units", x: 330, y: 282, bold: true, right: true)
    t("Price", x: 420, y: 282, bold: true, right: true); t("Balance", x: 550, y: 282, bold: true, right: true)
    for (i, f) in q.funds.enumerated() {
        let y = 302 + CGFloat(i) * 18
        t(f.0, x: 40, y: y); t(f.1, x: 330, y: y, right: true); t(f.2, x: 420, y: y, right: true); t(f.3, x: 550, y: y, right: true)
    }
    t("Personal rate of return this quarter 2.9%", x: 40, y: 360)
    t("Page 1 of 1", x: 520, y: 800)
    c.endPDFPage()
    c.closePDF()
}
print("wrote retirement statements")
