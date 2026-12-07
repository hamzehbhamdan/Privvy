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
