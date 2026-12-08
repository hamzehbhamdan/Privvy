import Foundation

/// Writes tables as an Excel workbook (.xlsx, Office Open XML), one sheet per table. Money is a number in a dollar
/// format, dates are real dates, the header row is bold and stays put while scrolling, and every column has a filter.
/// Text is stored as inline strings, so nothing in it is ever read as a formula.
public enum XLSXWriter {
    public static func data(_ tables: [ExportTable]) throws -> Data {
        let names = sheetNames(tables.map(\.name))
        var files: [(path: String, data: Data)] = [
            ("[Content_Types].xml", xml(contentTypes(count: tables.count))),
            ("_rels/.rels", xml(rootRels)),
            ("docProps/app.xml", xml(appProps)),
            ("xl/workbook.xml", xml(workbook(names: names, tables: tables))),
            ("xl/_rels/workbook.xml.rels", xml(workbookRels(count: tables.count))),
            ("xl/styles.xml", xml(styles)),
        ]
        for (i, t) in tables.enumerated() {
            files.append(("xl/worksheets/sheet\(i + 1).xml", xml(sheet(t, selected: i == 0))))
        }
        return try ZipWriter.data(files)
    }

    // MARK: Package parts

    private static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private static func xml(_ body: String) -> Data { Data((header + body).utf8) }

    private static func contentTypes(count: Int) -> String {
        let sheets = (1...max(count, 1)).prefix(count).map {
            "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }.joined()
        return "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
            + sheets
            + "<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
            + "<Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>"
            + "</Types>"
    }

    private static let rootRels = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        + "<Relationship Id=\"rId1\" Type=\"\(rel)/officeDocument\" Target=\"xl/workbook.xml\"/>"
        + "<Relationship Id=\"rId2\" Type=\"\(rel)/extended-properties\" Target=\"docProps/app.xml\"/>"
        + "</Relationships>"

    private static let appProps = "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\">"
        + "<Application>Finances</Application></Properties>"

    private static func workbook(names: [String], tables: [ExportTable]) -> String {
        let sheets = names.enumerated().map { i, n in
            "<sheet name=\"\(escape(n))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
        }.joined()
        // The filter on each sheet's header row, as Excel itself records it.
        let filters = tables.enumerated().map { i, t in
            "<definedName name=\"_xlnm._FilterDatabase\" localSheetId=\"\(i)\" hidden=\"1\">"
                + escape("'\(names[i].replacingOccurrences(of: "'", with: "''"))'!\(absolute(filterRange(t))))")
                + "</definedName>"
        }.joined()
        return "<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><bookViews><workbookView/></bookViews>"
            + "<sheets>\(sheets)</sheets>"
            + (filters.isEmpty ? "" : "<definedNames>\(filters)</definedNames>")
            + "</workbook>"
    }

    private static func workbookRels(count: Int) -> String {
        let sheets = (0..<count).map {
            "<Relationship Id=\"rId\($0 + 1)\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>"
        }.joined()
        return "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" + sheets
            + "<Relationship Id=\"rId\(count + 1)\" Type=\"\(rel)/styles\" Target=\"styles.xml\"/></Relationships>"
    }

    /// Cell styles by index: 0 plain, 1 bold header, 2 money, 3 date, 4 share price (up to 4 decimals).
    private enum Style: Int { case plain = 0, header, money, date, price }

    private static let styles = "<styleSheet xmlns=\"\(main)\">"
        + "<numFmts count=\"3\">"
        + "<numFmt numFmtId=\"164\" formatCode=\"&quot;$&quot;#,##0.00;\\-&quot;$&quot;#,##0.00\"/>"
        + "<numFmt numFmtId=\"165\" formatCode=\"yyyy\\-mm\\-dd\"/>"
        + "<numFmt numFmtId=\"166\" formatCode=\"&quot;$&quot;#,##0.00##\"/>"
        + "</numFmts>"
        + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font>"
        + "<font><b/><sz val=\"11\"/><name val=\"Calibri\"/><family val=\"2\"/></font></fonts>"
        + "<fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills>"
        + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
        + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>"
        + "<cellXfs count=\"5\">"
        + "<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"
        + "<xf numFmtId=\"0\" fontId=\"1\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/>"
        + "<xf numFmtId=\"164\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        + "<xf numFmtId=\"165\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        + "<xf numFmtId=\"166\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyNumberFormat=\"1\"/>"
        + "</cellXfs>"
        + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>"
        + "</styleSheet>"

    // MARK: Sheets

    static func sheet(_ t: ExportTable, selected: Bool) -> String {
        var s = "<worksheet xmlns=\"\(main)\" xmlns:r=\"\(rel)\">"
        s += "<dimension ref=\"\(filterRange(t))\"/>"
        s += "<sheetViews><sheetView \(selected ? "tabSelected=\"1\" " : "")workbookViewId=\"0\">"
        s += "<pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/>"
        s += "<selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/></sheetView></sheetViews>"
        s += "<sheetFormatPr defaultRowHeight=\"15\"/>"
        if !t.columns.isEmpty {
            s += "<cols>" + t.columns.enumerated().map { i, c in
                "<col min=\"\(i + 1)\" max=\"\(i + 1)\" width=\"\(max(c.width, 6) + 2)\" customWidth=\"1\"/>"
            }.joined() + "</cols>"
        }
        s += "<sheetData>"
        s += row(1, t.columns.map { ExportCell.text($0.title) }, header: true)
        for (i, r) in t.rows.enumerated() { s += row(i + 2, r, header: false) }
        s += "</sheetData>"
        if !t.columns.isEmpty { s += "<autoFilter ref=\"\(filterRange(t))\"/>" }
        s += "</worksheet>"
        return s
    }

    private static func row(_ n: Int, _ cells: [ExportCell], header: Bool) -> String {
        var s = "<row r=\"\(n)\">"
        for (i, cell) in cells.enumerated() {
            let ref = column(i) + String(n)
            switch cell {
            case .empty:
                continue
            case .text(let text):
                let style = header ? " s=\"\(Style.header.rawValue)\"" : ""
                s += "<c r=\"\(ref)\"\(style) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escape(text))</t></is></c>"
            case .money(let c):
                s += "<c r=\"\(ref)\" s=\"\(Style.money.rawValue)\"><v>\(CSVWriter.plain(Decimal(c) / 100, places: 2))</v></c>"
            case .dollars(let d):
                s += "<c r=\"\(ref)\" s=\"\(Style.price.rawValue)\"><v>\(CSVWriter.plain(d, places: nil))</v></c>"
            case .number(let d):
                s += "<c r=\"\(ref)\"><v>\(CSVWriter.plain(d, places: nil))</v></c>"
            case .day(let d):
                s += "<c r=\"\(ref)\" s=\"\(Style.date.rawValue)\"><v>\(serial(d))</v></c>"
            }
        }
        return s + "</row>"
    }

    /// Excel's day number: days since 1899-12-30, so 1970-01-01 is 25569.
    static func serial(_ day: DayKey) -> Int { day.daysSinceEpoch + 25_569 }

    /// 0 is A, 25 is Z, 26 is AA.
    static func column(_ index: Int) -> String {
        var n = index + 1, s = ""
        while n > 0 {
            let r = (n - 1) % 26
            s = String(UnicodeScalar(UInt8(65 + r))) + s
            n = (n - 1) / 26
        }
        return s
    }

    private static func filterRange(_ t: ExportTable) -> String {
        "A1:\(column(max(t.columns.count, 1) - 1))\(t.rows.count + 1)"
    }

    /// "A1:I13" as "$A$1:$I$13".
    private static func absolute(_ range: String) -> String {
        range.split(separator: ":").map { ref in
            let letters = ref.prefix { $0.isLetter }
            return "$\(letters)$\(ref.dropFirst(letters.count))"
        }.joined(separator: ":")
    }

    /// Excel's limits: at most 31 characters, none of []:*?/\, and no two the same.
    static func sheetNames(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.map { raw in
            let clean = String(raw.filter { !"[]:*?/\\".contains($0) }.prefix(31))
            var name = clean.isEmpty ? "Sheet" : clean
            var n = 2
            while used.contains(name.lowercased()) {
                let suffix = " \(n)"
                name = String(clean.prefix(31 - suffix.count)) + suffix
                n += 1
            }
            used.insert(name.lowercased())
            return name
        }
    }

    /// XML text: & < > " escaped, and characters XML can't hold (most control characters) dropped.
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                let v = scalar.value
                if v < 0x20 || (0xFFFE...0xFFFF).contains(v) { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
