import Foundation

typealias CSVMapping = StatementTemplate.CSVMapping
typealias PDFMapping = StatementTemplate.PDFMapping

// CSV statement engine: header detection, column mapping by name and by content, template reading and learning.

enum CSVEngine {
    struct Config {
        var date: Int
        var desc: [Int]
        var amount: Int?
        var out: Int?
        var inn: Int?
        var balance: Int?
        var style: AmountStyle
        var format: String
    }

    static func cell(_ row: [String], _ i: Int?) -> String {
        guard let i, i >= 0, i < row.count else { return "" }
        return row[i].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normHeader(_ s: String) -> String {
        StatementText.collapse(s).lowercased()
    }

    static func headerIndex(_ rows: [[String]], headers: [String]) -> Int? {
        func trimmed(_ a: [String]) -> [String] {
            var a = a
            while let l = a.last, l.isEmpty { a.removeLast() }
            return a
        }
        let want = trimmed(headers)
        guard !want.isEmpty else { return nil }
        return rows.firstIndex { trimmed($0.map(normHeader)) == want }
    }

    static func descriptionText(_ row: [String], _ cols: [Int]) -> String {
        StatementText.collapse(cols.map { cell(row, $0) }.filter { !$0.isEmpty }.joined(separator: " "))
    }

    // MARK: - Reading with a template

    static func rawRows(_ rows: [[String]], mapping m: CSVMapping, spec: DateFormatSpec, startAfterHeader: Bool) -> (raws: [RawPDFRow], preamble: [String]) {
        let h = m.headers.isEmpty ? nil : headerIndex(rows, headers: m.headers)
        let start = (h ?? -1) + 1
        guard start < rows.count else { return ([], []) }
        let preamble = rows[0..<start].map { $0.joined(separator: " ") }
        var numeric: [String] = []
        for r in rows[start...] {
            for c in [m.amount, m.paidOut, m.paidIn, m.balance] { let s = cell(r, c); if !s.isEmpty { numeric.append(s) } }
        }
        let comma = AmountParser.detectDecimalComma(numeric)
        var out: [RawPDFRow] = []
        for i in start..<rows.count {
            let r = rows[i]
            guard let p = spec.parse(ImportCalendar.stripTime(cell(r, m.date))) else { continue }
            var raw = RawPDFRow(id: i, page: 0, date: p, description: descriptionText(r, m.description))
            func tok(_ c: Int?) -> AmountToken? {
                let s = cell(r, c)
                return s.isEmpty ? nil : AmountParser.parse(s, decimalComma: comma)
            }
            raw.amount = tok(m.amount); raw.out = tok(m.paidOut); raw.inn = tok(m.paidIn); raw.balance = tok(m.balance)
            out.append(raw)
        }
        return (out, preamble)
    }

    static func parse(_ rows: [[String]], template: StatementTemplate, today: DayKey) -> [ParsedRow] {
        guard let m = template.csv, let spec = ImportDateFormats.spec(template.dateFormat) else { return [] }
        let (raws, preamble) = rawRows(rows, mapping: m, spec: spec, startAfterHeader: true)
        let resolver = PDFEngine.resolver(texts: preamble, spec: spec, today: today)
        return PDFEngine.makeRows(raws, style: template.amountStyle, resolver: resolver).map { var r = $0; r.page = nil; return r }
    }

    // MARK: - Draft

    static let headerVocab = ["date", "posted", "description", "details", "payee", "memo", "narrative", "amount", "debit", "credit",
                              "withdrawal", "deposit", "balance", "type", "paid out", "paid in", "name", "reference", "category",
                              "merchant", "particulars", "money out", "money in"]

    static func headerScore(_ row: [String]) -> Int {
        var n = 0
        for c in row {
            let h = normHeader(c)
            guard !h.isEmpty, AmountParser.parse(h) == nil, !ImportDateFormats.looksLikeDate(h) else { continue }
            if headerVocab.contains(where: { h.contains($0) }) { n += 1 }
        }
        return n
    }

    static func dateRank(_ h: String) -> Int? {
        guard h.contains("date") || h.contains("posted") || h.contains("time") else { return nil }
        if h == "date" { return 0 }
        if h.contains("transaction") || h.contains("trans") { return 1 }
        if h.contains("posting") || h.contains("post") { return 2 }
        if h.contains("booking") { return 3 }
        if h.contains("value") || h.contains("effective") { return 5 }
        return 4
    }

    static func column(_ headers: [String], exact: [String] = [], contains: [String], excluding: [String] = []) -> Int? {
        for (i, h) in headers.enumerated() where exact.contains(h) { return i }
        for t in contains {
            for (i, h) in headers.enumerated() where h.contains(t) && !excluding.contains(where: { h.contains($0) }) { return i }
        }
        return nil
    }

    static func draft(_ rows: [[String]], today: DayKey) -> (template: StatementTemplate, rows: [ParsedRow])? {
        guard rows.count >= 1 else { return nil }
        var headerIdx: Int?
        for i in 0..<min(rows.count, 40) where i + 1 < rows.count && headerScore(rows[i]) >= 2 { headerIdx = i; break }
        let start = (headerIdx ?? -1) + 1
        guard start < rows.count else { return nil }
        let headerCells = headerIdx.map { rows[$0].map(normHeader) } ?? []
        let data = Array(rows[start...])
        let ncols = data.map(\.count).max() ?? 0
        guard ncols >= 2 else { return nil }
        let preamble = rows[0..<start].map { $0.joined(separator: " ") }
        let period = StatementPeriod.find(in: preamble)

        // Date column.
        var dateCands: [Int] = []
        let ranked = (0..<ncols).compactMap { c -> (Int, Int)? in
            guard c < headerCells.count, let r = dateRank(headerCells[c]) else { return nil }
            return (r, c)
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        dateCands = ranked.map(\.1) + (0..<ncols).filter { c in !ranked.contains { $0.1 == c } }
        var dateCol: Int?
        var spec: DateFormatSpec?
        for c in dateCands {
            let strings = data.map { cell($0, c) }.filter { !$0.isEmpty }
            guard !strings.isEmpty, let s = DateDetection.detect(strings, period: period, today: today) else { continue }
            dateCol = c; spec = s
            break
        }
        guard let dateCol, let spec else { return nil }

        // Amount / balance columns.
        func isNum(_ c: Int) -> Bool {
            let vals = data.map { cell($0, c) }.filter { !$0.isEmpty }
            guard !vals.isEmpty else { return false }
            let ok = vals.filter { AmountParser.parse($0) != nil }.count
            return Double(ok) >= 0.9 * Double(vals.count)
        }
        var amountCol = column(headerCells, exact: ["amount"], contains: ["amount"], excluding: ["balance", "currency", "foreign", "original"])
        var outCol = column(headerCells, contains: ["debit", "withdrawal", "paid out", "money out", "outflow", "payments out"], excluding: ["card", "limit"])
        var inCol = column(headerCells, contains: ["credit", "deposit", "paid in", "money in", "inflow", "payments in"], excluding: ["card", "limit"])
        var balCol = column(headerCells, contains: ["balance"], excluding: ["opening", "available"])
        if amountCol != nil, outCol == inCol { outCol = nil; inCol = nil }
        if amountCol != nil { outCol = nil; inCol = nil }
        if amountCol == nil, outCol == nil, inCol == nil {
            let numCols = (0..<ncols).filter { $0 != dateCol && isNum($0) }
            switch numCols.count {
            case 0: return nil
            case 1: amountCol = numCols[0]
            default:
                let a = numCols[0], b = numCols[1]
                let both = data.filter { !cell($0, a).isEmpty && !cell($0, b).isEmpty }.count
                if both == 0 {
                    outCol = a; inCol = b
                    if numCols.count > 2 { balCol = numCols[2] }
                } else {
                    amountCol = a; balCol = numCols.last
                    if balCol == a { balCol = nil }
                }
            }
        }
        if amountCol == nil, outCol == nil, inCol == nil { return nil }
        let used = Set([dateCol, amountCol, outCol, inCol, balCol].compactMap { $0 })

        // Description columns.
        var descCols: [Int] = []
        let priority = ["description", "transaction description", "payee", "narrative", "merchant", "name", "details", "memo",
                        "reference", "particulars"]
        for t in priority {
            if let i = headerCells.firstIndex(where: { $0 == t }) ?? headerCells.firstIndex(where: { $0.contains(t) }), !used.contains(i) {
                descCols = [i]; break
            }
        }
        if descCols.isEmpty {
            var best = -1, bl = 0
            for c in 0..<ncols where !used.contains(c) && !isNum(c) {
                let total = data.reduce(0) { $0 + cell($1, c).count }
                if total > bl { bl = total; best = c }
            }
            if best >= 0 { descCols = [best] }
        }
        guard !descCols.isEmpty else { return nil }

        // Sign convention.
        var style: AmountStyle = .separateColumns
        if let a = amountCol {
            let comma = AmountParser.detectDecimalComma(data.map { cell($0, a) })
            let toks = data.compactMap { r -> AmountToken? in
                let s = cell(r, a); return s.isEmpty ? nil : AmountParser.parse(s, decimalComma: comma)
            }
            style = signStyle(data: data, amountCol: a, balanceCol: balCol, tokens: toks, headers: headerCells, comma: comma)
        }

        let mapping = CSVMapping(headers: headerCells, date: dateCol, description: descCols, amount: amountCol, paidOut: outCol,
                                 paidIn: inCol, balance: balCol)
        var seen = Set<String>()
        var markers = headerCells.filter { !$0.isEmpty && seen.insert($0).inserted }
        if markers.isEmpty { markers = [] }
        let template = StatementTemplate(name: "", kind: .csv, markers: markers, dateFormat: spec.pattern, amountStyle: style,
                                         csv: mapping, accountID: nil)
        let parsed = parse(rows, template: template, today: today)
        guard !parsed.isEmpty else { return nil }
        return (template, parsed)
    }

    static let outTypeWords = ["sale", "purchase", "debit", "charge", "withdrawal", "fee", "payment to"]
    static let inTypeWords = ["payment", "credit", "refund", "return", "deposit"]

    static func signStyle(data: [[String]], amountCol: Int, balanceCol: Int?, tokens: [AmountToken], headers: [String], comma: Bool) -> AmountStyle {
        if tokens.contains(where: { $0.marker != nil }) { return .crDr }
        // A "Type" column that says Sale / Payment tells which sign means what.
        if let t = headers.firstIndex(where: { $0 == "type" || $0.contains("transaction type") || $0 == "details" }) {
            var votesIn = 0, votesOut = 0
            for r in data {
                let ty = cell(r, t).lowercased()
                guard let a = AmountParser.parse(cell(r, amountCol), decimalComma: comma), a.cents != 0 else { continue }
                let isOut = outTypeWords.contains { ty.contains($0) }
                let isIn = !isOut && inTypeWords.contains { ty.contains($0) }
                if isOut { if a.cents > 0 { votesIn += 1 } else { votesOut += 1 } }
                else if isIn { if a.cents > 0 { votesOut += 1 } else { votesIn += 1 } }
            }
            if votesIn != votesOut { return votesIn > votesOut ? .minusIsIn : .minusIsOut }
        }
        var dir = 0
        if let b = balanceCol {
            let disp = data.map { AmountParser.parse(cell($0, amountCol), decimalComma: comma)?.cents }
            let bals = data.map { AmountParser.parse(cell($0, b), decimalComma: comma)?.balanceValue }
            dir = balanceDirection(displayed: disp, balances: bals)
        }
        return PDFEngine.inferStyle(values: tokens, balanceDirection: dir)
    }

    /// +1 when the balance moves with the printed amount, -1 when against it, 0 when unknown.
    static func balanceDirection(displayed: [Int64?], balances: [Int64?]) -> Int {
        func votes(_ d: [Int64?], _ b: [Int64?]) -> (plus: Int, minus: Int) {
            var plus = 0, minus = 0
            var last: Int64?
            var cum: Int64 = 0
            for i in 0..<min(d.count, b.count) {
                cum += d[i] ?? 0
                if let bal = b[i] {
                    if let l = last, cum != 0 {
                        if bal - l == cum { plus += 1 } else if bal - l == -cum { minus += 1 }
                    }
                    last = bal; cum = 0
                }
            }
            return (plus, minus)
        }
        let f = votes(displayed, balances)
        let r = votes(displayed.reversed(), balances.reversed())
        // File order newest-first: reading it reversed gives chronological order.
        let chosen = (r.plus + r.minus) > (f.plus + f.minus) ? r : f
        if chosen.plus > chosen.minus { return 1 }
        if chosen.minus > chosen.plus { return -1 }
        return 0
    }

    // MARK: - Learn

    static func learn(_ rows: [[String]], draft: StatementTemplate, samples: [ConfirmedSample], name: String, today: DayKey) -> StatementTemplate? {
        guard let dm = draft.csv, !samples.isEmpty, samples.allSatisfy({ $0.rowID >= 0 && $0.rowID < rows.count }) else { return nil }
        let sampleRows = samples.map { rows[$0.rowID] }
        let ncols = rows.map(\.count).max() ?? 0
        let allCells = rows.flatMap { $0 }
        let comma = AmountParser.detectDecimalComma(allCells)
        let preamble = rows.prefix(max(0, (headerIndex(rows, headers: dm.headers) ?? -1) + 1)).map { $0.joined(separator: " ") }
        func norm(_ s: String) -> String { StatementText.collapse(s).lowercased() }

        // Date column and format.
        var formatNames = [draft.dateFormat]
        for n in ImportDateFormats.names where !formatNames.contains(n) { formatNames.append(n) }
        var dateOptions: [(col: Int, fmt: String)] = []
        let dateCols = [dm.date] + (0..<ncols).filter { $0 != dm.date }
        for c in dateCols {
            for f in formatNames {
                guard let spec = ImportDateFormats.spec(f) else { continue }
                let res = PDFEngine.resolver(texts: preamble, spec: spec, today: today)
                let ok = zip(samples, sampleRows).allSatisfy { s, r in
                    guard let p = spec.parse(ImportCalendar.stripTime(cell(r, c))) else { return false }
                    return res.resolveOne(p) == s.day
                }
                if ok { dateOptions.append((c, f)) }
            }
        }
        guard !dateOptions.isEmpty else { return nil }

        // Amount layouts.
        struct AmountCfg { var style: AmountStyle; var amount: Int?; var out: Int?; var inn: Int? }
        let numericCols = (0..<ncols).filter { c in
            let vals = sampleRows.map { cell($0, c) }
            return vals.contains { !$0.isEmpty } && vals.allSatisfy { $0.isEmpty || AmountParser.parse($0, decimalComma: comma) != nil }
        }
        var amountCfgs: [AmountCfg] = []
        if dm.amount != nil { amountCfgs.append(AmountCfg(style: draft.amountStyle, amount: dm.amount, out: nil, inn: nil)) }
        else { amountCfgs.append(AmountCfg(style: .separateColumns, amount: nil, out: dm.paidOut, inn: dm.paidIn)) }
        for c in numericCols {
            for st in [AmountStyle.minusIsOut, .minusIsIn, .crDr] { amountCfgs.append(AmountCfg(style: st, amount: c, out: nil, inn: nil)) }
        }
        for a in numericCols { for b in numericCols where a != b {
            amountCfgs.append(AmountCfg(style: .separateColumns, amount: nil, out: a, inn: b))
        } }
        for a in numericCols {
            amountCfgs.append(AmountCfg(style: .separateColumns, amount: nil, out: a, inn: nil))
            amountCfgs.append(AmountCfg(style: .separateColumns, amount: nil, out: nil, inn: a))
        }
        func amountValue(_ r: [String], _ cfg: AmountCfg) -> Int64? {
            var raw = RawPDFRow(id: 0, page: 0, date: PartialDate(day: 1, month: 1, year: 2000), description: "")
            func tok(_ c: Int?) -> AmountToken? { let s = cell(r, c); return s.isEmpty ? nil : AmountParser.parse(s, decimalComma: comma) }
            raw.amount = tok(cfg.amount); raw.out = tok(cfg.out); raw.inn = tok(cfg.inn)
            return PDFEngine.amountCents(raw, style: cfg.style)
        }
        let amountOptions = amountCfgs.filter { cfg in
            zip(samples, sampleRows).allSatisfy { s, r in amountValue(r, cfg) == s.amountCents }
        }
        guard !amountOptions.isEmpty else { return nil }

        // Description columns.
        var descLists: [[Int]] = [dm.description]
        for c in 0..<ncols where !descLists.contains([c]) { descLists.append([c]) }
        for a in 0..<ncols { for b in (a + 1)..<max(a + 1, ncols) { descLists.append([a, b]) } }
        let exactDescs = descLists.filter { cols in
            zip(samples, sampleRows).allSatisfy { s, r in norm(descriptionText(r, cols)) == norm(s.description) }
        }

        func build(_ d: (col: Int, fmt: String), _ a: AmountCfg, _ desc: [Int]) -> StatementTemplate {
            var bal = dm.balance
            let usedCols = Set([a.amount, a.out, a.inn].compactMap { $0 })
            if let b = bal, usedCols.contains(b) { bal = [dm.amount, dm.paidOut, dm.paidIn].compactMap { $0 }.first { !usedCols.contains($0) } }
            if let b = bal, b == d.col { bal = nil }
            let m = CSVMapping(headers: dm.headers, date: d.col, description: desc, amount: a.amount, paidOut: a.out, paidIn: a.inn, balance: bal)
            var t = draft
            t.name = name; t.dateFormat = d.fmt; t.amountStyle = a.style; t.csv = m
            return t
        }
        func verify(_ t: StatementTemplate, lenient: Bool) -> Bool {
            let parsed = parse(rows, template: t, today: today)
            var byID: [Int: ParsedRow] = [:]
            for r in parsed { byID[r.id] = r }
            return samples.allSatisfy { s in
                guard let r = byID[s.rowID], r.day == s.day, r.amountCents == s.amountCents else { return false }
                let a = norm(r.description), b = norm(s.description)
                return lenient ? (a.contains(b) || b.contains(a)) : a == b
            }
        }
        for d in dateOptions { for a in amountOptions { for desc in exactDescs {
            let t = build(d, a, desc)
            if verify(t, lenient: false) { return t }
        } } }
        for d in dateOptions { for a in amountOptions {
            let t = build(d, a, dm.description)
            if verify(t, lenient: true) { return t }
        } }
        return nil
    }
}
