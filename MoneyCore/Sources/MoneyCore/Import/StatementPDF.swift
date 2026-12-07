import Foundation

// PDF statement engine: finds date / description / amount columns from word positions, reads rows with a template.

struct PNum: Sendable {
    var x: Double
    var maxX: Double
    var firstWord: Int
    var text: String
    var token: AmountToken
    var center: Double { (x + maxX) / 2 }
}

struct PLine: Sendable {
    var page: Int
    var y: Double
    var words: [TextWord]
    var text: String
    var lower: String
    /// Trailing numeric tokens, left to right.
    var nums: [PNum]
    /// Index of the first word that belongs to the trailing numbers (words.count when none).
    var firstNumWord: Int
    var isHeader: Bool
}

struct PDFPrepared: Sendable {
    var lines: [PLine]
    var pitch: Double
    var decimalComma: Bool
}

struct RawPDFRow: Sendable {
    var id: Int
    var page: Int
    var date: PartialDate
    var description: String
    var amount: AmountToken?
    var out: AmountToken?
    var inn: AmountToken?
    var balance: AmountToken?
    var hasAmount: Bool { amount != nil || out != nil || inn != nil }
}

enum StatementText {
    static let skipPhrases = [
        "balance brought forward", "balance carried forward", "opening balance", "closing balance", "previous balance",
        "new balance", "balance forward", "brought forward", "carried forward", "total paid out", "total paid in",
        "total debits", "total credits", "total withdrawals", "total deposits", "total payments", "total purchases",
        "minimum payment", "payment due", "credit limit", "available credit", "statement balance", "ending balance",
        "beginning balance", "balance b/f", "balance c/f",
    ]
    static let openingLabels = ["opening balance", "balance brought forward", "brought forward", "previous balance",
                                "beginning balance", "balance forward", "previous statement balance", "start balance",
                                "balance b/f"]
    static let closingLabels = ["closing balance", "balance carried forward", "carried forward", "new balance",
                                "ending balance", "balance c/f", "statement balance"]
    static let headerPhrases = ["date", "description", "details", "paid out", "paid in", "money out", "money in",
                                "withdrawals", "deposits", "debits", "credits", "balance", "amount", "payment type",
                                "particulars"]
    static let banks = ["hsbc", "barclays", "lloyds", "natwest", "santander", "nationwide", "monzo", "starling", "chase",
                        "bank of america", "wells fargo", "citibank", "citi", "capital one", "american express", "amex",
                        "discover", "us bank", "pnc", "td bank", "charles schwab", "ally", "first direct", "halifax", "tsb",
                        "revolut", "royal bank of scotland", "co-operative bank", "metro bank", "virgin money", "mbna",
                        "navy federal", "usaa", "truist", "fifth third", "sofi", "apple card", "goldman sachs", "citizens"]

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func isHeader(_ lower: String) -> Bool {
        let cleaned = String(lower.map { $0.isLetter || $0.isNumber ? $0 : " " })
        let padded = " " + collapse(cleaned) + " "
        return headerPhrases.filter { padded.contains(" \($0) ") }.count >= 2
    }

    static func hit(_ lower: String, _ phrases: [String]) -> Bool {
        phrases.contains { lower.contains($0) }
    }
}

enum PDFEngine {
    // MARK: - Preparation

    static func isMarker(_ w: String) -> Bool {
        let l = w.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return l == "cr" || l == "dr"
    }

    /// Word index ranges (start...end) of the amounts at the end of a line.
    static func trailingRanges(_ words: [TextWord]) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        var i = words.count - 1
        while i >= 0 {
            let w = words[i].text
            if isMarker(w), i > 0, AmountParser.looksLikeAmount(words[i - 1].text) {
                out.insert((i - 1)...i, at: 0); i -= 2
            } else if AmountParser.looksLikeAmount(w) {
                out.insert(i...i, at: 0); i -= 1
            } else { break }
        }
        return out
    }

    static func prepare(_ lines: [TextLine]) -> PDFPrepared {
        var ranges: [[ClosedRange<Int>]] = []
        var texts: [String] = []
        for l in lines {
            let r = trailingRanges(l.words)
            ranges.append(r)
            for rg in r { texts.append(l.words[rg].map(\.text).joined(separator: " ")) }
        }
        let decimalComma = AmountParser.detectDecimalComma(texts)
        var out: [PLine] = []
        for (i, l) in lines.enumerated() {
            var nums: [PNum] = []
            for rg in ranges[i] {
                let ws = Array(l.words[rg])
                let text = ws.map(\.text).joined(separator: " ")
                guard let tok = AmountParser.parse(text, decimalComma: decimalComma) else { continue }
                nums.append(PNum(x: ws.first!.x, maxX: ws.last!.maxX, firstWord: rg.lowerBound, text: text, token: tok))
            }
            let text = StatementText.collapse(l.text)
            let lower = text.lowercased()
            out.append(PLine(page: l.page, y: l.y, words: l.words, text: text, lower: lower, nums: nums,
                             firstNumWord: nums.first?.firstWord ?? l.words.count,
                             isHeader: nums.isEmpty && StatementText.isHeader(lower)))
        }
        var gaps: [Double] = []
        for i in 1..<max(1, lines.count) where lines[i].page == lines[i - 1].page {
            let d = lines[i].y - lines[i - 1].y
            if d > 0.0001 { gaps.append(d) }
        }
        gaps.sort()
        let pitch = gaps.isEmpty ? 0.02 : gaps[gaps.count / 2]
        return PDFPrepared(lines: out, pitch: pitch, decimalComma: decimalComma)
    }

    // MARK: - Reading rows with a template

    static func center(_ w: TextWord) -> Double { w.x + w.width / 2 }
    static func inBand(_ b: ColumnBand, _ c: Double) -> Bool { c >= b.minX && c <= b.maxX }

    static func dateParse(_ line: PLine, band: ColumnBand, spec: DateFormatSpec) -> (PartialDate, Set<Int>)? {
        let idx = line.words.indices.filter { inBand(band, center(line.words[$0])) && $0 < line.firstNumWord }
        guard !idx.isEmpty else { return nil }
        for n in stride(from: min(idx.count, 5), through: 1, by: -1) {
            let text = idx[0..<n].map { line.words[$0].text }.joined(separator: " ")
            if let p = spec.parse(text) { return (p, Set(idx[0..<n])) }
        }
        return nil
    }

    static func extract(_ prep: PDFPrepared, mapping m: PDFMapping, spec: DateFormatSpec) -> [RawPDFRow] {
        var rows: [RawPDFRow] = []
        var lastDate: PartialDate?
        var pending: RawPDFRow?
        var current: Int?               // index in rows to extend
        var targetPage = -1
        var targetY = 0.0
        var contCount = 0
        let limit = max(prep.pitch * 2.2, 0.0001)

        func descWords(_ line: PLine, consumed: Set<Int>) -> String {
            let ws = line.words.indices
                .filter { $0 < line.firstNumWord && !consumed.contains($0) && inBand(m.description, center(line.words[$0])) }
                .map { line.words[$0].text }
            return ws.joined(separator: " ")
        }

        for (i, line) in prep.lines.enumerated() {
            if line.isHeader || StatementText.hit(line.lower, m.skipPhrases) {
                pending = nil; current = nil
                continue
            }
            let dateRes = dateParse(line, band: m.date, spec: spec)
            var amt: AmountToken?, out: AmountToken?, inn: AmountToken?, bal: AmountToken?
            for n in line.nums {
                let c = n.center
                if let b = m.amount, inBand(b, c) { if amt == nil { amt = n.token } }
                else if let b = m.paidOut, inBand(b, c) { if out == nil { out = n.token } }
                else if let b = m.paidIn, inBand(b, c) { if inn == nil { inn = n.token } }
                else if let b = m.balance, inBand(b, c) { if bal == nil { bal = n.token } }
            }
            let desc = descWords(line, consumed: dateRes?.1 ?? [])
            let hasTxn = amt != nil || out != nil || inn != nil

            if hasTxn {
                var row: RawPDFRow
                if let (pd, _) = dateRes {
                    lastDate = pd
                    row = RawPDFRow(id: i, page: line.page, date: pd, description: desc)
                    pending = nil
                } else if var p = pending, p.page == line.page, line.y - targetY <= limit {
                    p.description = StatementText.collapse(p.description + " " + desc)
                    row = p
                    pending = nil
                } else {
                    guard let ld = lastDate, !desc.isEmpty else { pending = nil; continue }
                    row = RawPDFRow(id: i, page: line.page, date: ld, description: desc)
                    pending = nil
                }
                row.amount = amt; row.out = out; row.inn = inn; row.balance = bal
                rows.append(row)
                current = rows.count - 1
                targetPage = line.page; targetY = line.y; contCount = 0
            } else if let (pd, _) = dateRes {
                lastDate = pd
                pending = RawPDFRow(id: i, page: line.page, date: pd, description: desc)
                current = nil
                targetPage = line.page; targetY = line.y; contCount = 0
            } else if let b = bal {
                if let c = current, rows[c].balance == nil, rows[c].page == line.page { rows[c].balance = b }
            } else if m.joinWrappedLines, !desc.isEmpty, line.nums.isEmpty, contCount < 3,
                      line.page == targetPage, line.y - targetY <= limit,
                      !line.lower.hasPrefix("page "), !isPageFooter(line.lower) {
                if pending != nil {
                    pending!.description = StatementText.collapse(pending!.description + " " + desc)
                } else if let c = current {
                    rows[c].description = StatementText.collapse(rows[c].description + " " + desc)
                } else { continue }
                targetY = line.y
                contCount += 1
            }
        }
        return rows
    }

    static func isPageFooter(_ lower: String) -> Bool {
        lower.range(of: #"page \d+( of \d+)?"#, options: .regularExpression) != nil
    }

    static func amountCents(_ r: RawPDFRow, style: AmountStyle) -> Int64? {
        switch style {
        case .separateColumns:
            guard r.out != nil || r.inn != nil else { return nil }
            return abs(r.out?.cents ?? 0) - abs(r.inn?.cents ?? 0)
        case .minusIsOut:
            guard let a = r.amount else { return nil }
            return -a.cents
        case .minusIsIn:
            guard let a = r.amount else { return nil }
            return a.cents
        case .crDr:
            guard let a = r.amount else { return nil }
            switch a.marker {
            case .debit: return abs(a.cents)
            case .credit: return -abs(a.cents)
            case nil: return -a.cents
            }
        }
    }

    static func makeRows(_ raws: [RawPDFRow], style: AmountStyle, resolver: DateResolver) -> [ParsedRow] {
        let days = resolver.resolve(raws.map { Optional($0.date) })
        var out: [ParsedRow] = []
        for (r, day) in zip(raws, days) {
            guard let day, let cents = amountCents(r, style: style) else { continue }
            out.append(ParsedRow(id: r.id, day: day, description: r.description, amountCents: cents,
                                 balanceCents: r.balance?.balanceValue, page: r.page))
        }
        return out
    }

    static func resolver(texts: [String], spec: DateFormatSpec, today: DayKey) -> DateResolver {
        let p = StatementPeriod.find(in: texts, order: spec.order)
        return DateResolver(periodStart: p.start, periodEnd: p.end, today: today)
    }

    static func parse(_ lines: [TextLine], template: StatementTemplate, today: DayKey) -> [ParsedRow] {
        guard let m = template.pdf, let spec = ImportDateFormats.spec(template.dateFormat) else { return [] }
        let prep = prepare(lines)
        let raws = extract(prep, mapping: m, spec: spec)
        return makeRows(raws, style: template.amountStyle, resolver: resolver(texts: prep.lines.map(\.text), spec: spec, today: today))
    }

    // MARK: - Draft

    enum Role: Hashable, Sendable { case amount, out, inn, balance, none }

    static func leadingDate(_ words: [TextWord]) -> (n: Int, text: String, endX: Double)? {
        guard let f = words.first, f.x < 0.35 else { return nil }
        for n in stride(from: min(4, words.count), through: 1, by: -1) {
            let text = words[0..<n].map(\.text).joined(separator: " ")
            if ImportDateFormats.looksLikeDate(text) { return (n, text, words[n - 1].maxX) }
        }
        return nil
    }

    static func roleOfLabel(_ phrase: String) -> Role? {
        let words = phrase.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard !words.isEmpty, words.count <= 3 else { return nil }
        if words.contains("balance") { return .balance }
        if words.contains("amount") { return .amount }
        let outs: Set<String> = ["out", "withdrawals", "withdrawal", "debit", "debits", "outgoings", "outgoing"]
        let ins: Set<String> = ["in", "deposits", "deposit", "credit", "credits", "incoming"]
        if words.contains(where: outs.contains) { return .out }
        if words.contains(where: ins.contains) { return .inn }
        return nil
    }

    /// Header phrases with their horizontal centre, from the first header-looking line.
    static func headerLabels(_ prep: PDFPrepared) -> [(phrase: String, center: Double)] {
        guard let h = prep.lines.first(where: { $0.isHeader }) else { return [] }
        var groups: [[TextWord]] = []
        for w in h.words {
            if let last = groups.last?.last, w.x - last.maxX < 0.025 { groups[groups.count - 1].append(w) } else { groups.append([w]) }
        }
        return groups.map { g in
            (g.map(\.text).joined(separator: " "), (g.first!.x + g.last!.maxX) / 2)
        }
    }

    struct Cluster {
        var tokens: [PNum] = []
        var key: Double = 0
        var minEdge: Double { tokens.map(\.x).min() ?? 0 }
        var maxEdge: Double { tokens.map(\.maxX).max() ?? 0 }
        var center: Double { tokens.isEmpty ? 0 : tokens.map(\.center).reduce(0, +) / Double(tokens.count) }
    }

    static func cluster(_ toks: [PNum], right: Bool) -> [Cluster] {
        let sorted = toks.sorted { (right ? $0.maxX : $0.x) < (right ? $1.maxX : $1.x) }
        var out: [Cluster] = []
        for t in sorted {
            let k = right ? t.maxX : t.x
            if var last = out.last, k - last.key <= 0.02 {
                last.tokens.append(t)
                last.key = last.tokens.map { right ? $0.maxX : $0.x }.reduce(0, +) / Double(last.tokens.count)
                out[out.count - 1] = last
            } else {
                var c = Cluster(); c.tokens = [t]; c.key = k; out.append(c)
            }
        }
        return out
    }

    static func detectBank(_ prep: PDFPrepared) -> String? {
        let head = prep.lines.prefix(12).map { " " + $0.lower.map { $0.isLetter || $0.isNumber || $0 == " " ? String($0) : " " }.joined() + " " }
        for b in StatementText.banks {
            if head.contains(where: { $0.contains(" \(b) ") }) { return b }
        }
        return nil
    }

    static func draft(_ lines: [TextLine], today: DayKey) -> (template: StatementTemplate, rows: [ParsedRow])? {
        guard !lines.isEmpty else { return nil }
        let prep = prepare(lines)
        var dinfo: [Int: (n: Int, text: String, endX: Double)] = [:]
        for (i, l) in prep.lines.enumerated() where !l.isHeader {
            if let d = leadingDate(l.words), l.firstNumWord > d.n - 1 || l.nums.isEmpty { dinfo[i] = d }
        }
        guard !dinfo.isEmpty else { return nil }
        // Dates sit in one column: drop lines whose first word is far right of the typical date start.
        let starts = dinfo.keys.map { prep.lines[$0].words[0].x }.sorted()
        let medianStart = starts[starts.count / 2]
        dinfo = dinfo.filter { prep.lines[$0.key].words[0].x <= medianStart + 0.04 }
        let texts = prep.lines.map(\.text)
        let period0 = StatementPeriod.find(in: texts)
        guard let spec = DateDetection.detect(dinfo.keys.sorted().map { dinfo[$0]!.text }, period: period0, today: today) else { return nil }
        let period = StatementPeriod.find(in: texts, order: spec.order)
        let resolver = DateResolver(periodStart: period.start, periodEnd: period.end, today: today)

        let dated = dinfo.filter { spec.parse($0.value.text) != nil }
        guard let firstDated = dated.keys.min() else { return nil }
        let dateEnd = (dated.values.map(\.endX).max() ?? 0.1) + 0.004

        // Numeric tokens of transaction lines.
        var tokenLines: [[PNum]] = []
        for i in firstDated..<prep.lines.count {
            let l = prep.lines[i]
            if l.isHeader || StatementText.hit(l.lower, StatementText.skipPhrases) { continue }
            let isDated = dated[i] != nil
            let nums = l.nums.filter { $0.x > dateEnd - 0.001 }
            if nums.isEmpty { continue }
            if !isDated, l.firstNumWord == 0 { continue }
            tokenLines.append(nums)
        }
        let allTokens = tokenLines.flatMap { $0 }
        guard !allTokens.isEmpty else { return nil }
        let rightClusters = cluster(allTokens, right: true)
        let leftClusters = cluster(allTokens, right: false)
        var clusters = rightClusters.count <= leftClusters.count ? rightClusters : leftClusters
        let maxCount = clusters.map { $0.tokens.count }.max() ?? 1
        let minSupport = max(1, Int(0.06 * Double(tokenLines.count)))
        clusters = clusters.filter { $0.tokens.count >= minSupport || $0.tokens.count * 4 >= maxCount }
        clusters.sort { $0.center < $1.center }
        if clusters.count > 3 { clusters = Array(clusters.suffix(3)) }
        guard !clusters.isEmpty else { return nil }

        func clusterIndex(_ t: PNum) -> Int {
            var best = 0, bd = Double.infinity
            for (i, c) in clusters.enumerated() {
                let d = abs(c.center - t.center)
                if d < bd { bd = d; best = i }
            }
            return best
        }
        let bothPopulated = clusters.count == 2 && tokenLines.contains { Set($0.map(clusterIndex)).count == 2 }

        // Labels from the header line.
        var labelRoles = [Role?](repeating: nil, count: clusters.count)
        var labelDist = [Double](repeating: .infinity, count: clusters.count)
        for lab in headerLabels(prep) {
            guard let r = roleOfLabel(lab.phrase) else { continue }
            var best = 0, bd = Double.infinity
            for (i, c) in clusters.enumerated() {
                let d = (lab.center >= c.minEdge - 0.03 && lab.center <= c.maxEdge + 0.03) ? 0 : min(abs(lab.center - c.minEdge), abs(lab.center - c.maxEdge))
                if d < bd { bd = d; best = i }
            }
            if bd <= 0.08, bd < labelDist[best] { labelRoles[best] = r; labelDist[best] = bd }
        }
        var roles: [Role]
        let labelled = labelRoles.compactMap { $0 }
        if labelled.count == clusters.count, validRoles(labelled) {
            roles = labelled
        } else {
            switch clusters.count {
            case 1: roles = [.amount]
            case 2: roles = bothPopulated ? [.amount, .balance] : [.out, .inn]
            default: roles = [.out, .inn, .balance]
            }
        }

        // Bands tile the page right of the date.
        var bounds: [Double] = []
        for i in 0..<(clusters.count - 1) {
            let a = clusters[i], b = clusters[i + 1]
            bounds.append(a.maxEdge < b.minEdge ? (a.maxEdge + b.minEdge) / 2 : (a.center + b.center) / 2)
        }
        let firstMin = max(dateEnd + 0.01, clusters[0].minEdge - 0.02)
        var bands: [ColumnBand] = []
        for i in 0..<clusters.count {
            bands.append(ColumnBand(minX: i == 0 ? firstMin : bounds[i - 1], maxX: i == clusters.count - 1 ? 1.0 : bounds[i]))
        }
        var mapping = PDFMapping(date: ColumnBand(minX: 0, maxX: dateEnd), description: ColumnBand(minX: dateEnd, maxX: firstMin),
                                 skipPhrases: StatementText.skipPhrases, joinWrappedLines: true)
        for (r, b) in zip(roles, bands) {
            switch r {
            case .amount: mapping.amount = b
            case .out: mapping.paidOut = b
            case .inn: mapping.paidIn = b
            case .balance: mapping.balance = b
            case .none: break
            }
        }
        var style: AmountStyle = .separateColumns
        if mapping.amount != nil {
            let ai = roles.firstIndex(of: .amount)!
            let toks = clusters[ai].tokens
            style = inferStyle(values: toks.map(\.token), balanceDirection: 0)
        }

        // Markers: bank name plus header phrases.
        var markers: [String] = []
        if let b = detectBank(prep) { markers.append(b) }
        for lab in headerLabels(prep) { markers.append(StatementText.collapse(lab.phrase).lowercased()) }
        if markers.isEmpty { markers = ["date"] }
        var seen = Set<String>()
        markers = markers.filter { seen.insert($0).inserted }

        let template = StatementTemplate(name: "", kind: .pdf, markers: markers, dateFormat: spec.pattern, amountStyle: style,
                                         pdf: mapping, accountID: nil)
        let raws = extract(prep, mapping: mapping, spec: spec)
        let rows = makeRows(raws, style: style, resolver: resolver)
        guard !rows.isEmpty else { return nil }
        return (template, rows)
    }

    static func validRoles(_ roles: [Role]) -> Bool {
        let bal = roles.filter { $0 == .balance }.count
        let amt = roles.filter { $0 == .amount }.count
        let out = roles.filter { $0 == .out }.count
        let inn = roles.filter { $0 == .inn }.count
        if bal > 1 || amt > 1 || out > 1 || inn > 1 { return false }
        if amt == 1 { return out == 0 && inn == 0 }
        return out + inn >= 1
    }

    /// Sign convention of a single amount column from its tokens.
    static func inferStyle(values: [AmountToken], balanceDirection: Int) -> AmountStyle {
        if values.contains(where: { $0.marker != nil }) { return .crDr }
        let neg = values.filter { $0.cents < 0 }.count
        let pos = values.filter { $0.cents > 0 }.count
        if pos > neg { return .minusIsIn }
        if pos < neg { return .minusIsOut }
        return balanceDirection < 0 ? .minusIsIn : .minusIsOut
    }

    // MARK: - Learn

    static func learn(_ lines: [TextLine], draft: StatementTemplate, samples: [ConfirmedSample], name: String, today: DayKey) -> StatementTemplate? {
        guard let dm = draft.pdf, !samples.isEmpty, samples.allSatisfy({ $0.rowID >= 0 && $0.rowID < lines.count }) else { return nil }
        let prep = prepare(lines)
        let texts = prep.lines.map(\.text)

        var draftBands: [(band: ColumnBand, role: Role)] = []
        if let b = dm.amount { draftBands.append((b, .amount)) }
        if let b = dm.paidOut { draftBands.append((b, .out)) }
        if let b = dm.paidIn { draftBands.append((b, .inn)) }
        if let b = dm.balance { draftBands.append((b, .balance)) }
        draftBands.sort { $0.band.minX < $1.band.minX }
        guard !draftBands.isEmpty else { return nil }
        let bands = draftBands.map(\.band)
        let draftRoles = draftBands.map(\.role)

        // Role assignments, closest to the draft first.
        var assignments: [[Role]] = []
        func gen(_ cur: [Role]) {
            if cur.count == bands.count { if validRoles(cur) { assignments.append(cur) }; return }
            for r in [Role.amount, .out, .inn, .balance, .none] { gen(cur + [r]) }
        }
        gen([])
        func distance(_ a: [Role]) -> Int { zip(a, draftRoles).filter { $0 != $1 }.count }
        assignments = assignments.enumerated().sorted { (distance($0.element), $0.offset) < (distance($1.element), $1.offset) }.map(\.element)

        var formatNames = [draft.dateFormat]
        for n in ImportDateFormats.names where !formatNames.contains(n) { formatNames.append(n) }

        func norm(_ s: String) -> String { StatementText.collapse(s).lowercased() }

        struct Candidate {
            var template: StatementTemplate
            var dayAmountOK: Bool
            var exactDesc: Bool
            var lenientDesc: Bool
            var rows: [Int: ParsedRow]
        }
        var dayAmountMatches: [Candidate] = []

        for fname in formatNames {
            guard let spec = ImportDateFormats.spec(fname) else { continue }
            let res = resolver(texts: texts, spec: spec, today: today)
            // Quick check of the sample dates.
            var datesOK = true
            for s in samples {
                var found: PartialDate?
                var j = s.rowID
                while j >= 0 { if let (p, _) = dateParse(prep.lines[j], band: dm.date, spec: spec) { found = p; break }; j -= 1 }
                guard let p = found, res.resolveOne(p) == s.day else { datesOK = false; break }
            }
            guard datesOK else { continue }
            for roles in assignments {
                var base = dm
                base.amount = nil; base.paidOut = nil; base.paidIn = nil; base.balance = nil
                for (r, b) in zip(roles, bands) {
                    switch r {
                    case .amount: base.amount = b
                    case .out: base.paidOut = b
                    case .inn: base.paidIn = b
                    case .balance: base.balance = b
                    case .none: break
                    }
                }
                var styles: [AmountStyle] = [.separateColumns]
                if base.amount != nil {
                    styles = []
                    for s in [draft.amountStyle, .minusIsOut, .minusIsIn, .crDr] where s != .separateColumns && !styles.contains(s) { styles.append(s) }
                }
                for style in styles {
                    for join in [dm.joinWrappedLines, !dm.joinWrappedLines] {
                        var mp = base
                        mp.joinWrappedLines = join
                        let raws = extract(prep, mapping: mp, spec: spec)
                        let rows = makeRows(raws, style: style, resolver: res)
                        var byID: [Int: ParsedRow] = [:]
                        for r in rows { byID[r.id] = r }
                        var dayAmount = true, exact = true, lenient = true
                        for s in samples {
                            guard let r = byID[s.rowID], r.day == s.day, r.amountCents == s.amountCents else { dayAmount = false; break }
                            let a = norm(r.description), b = norm(s.description)
                            if a != b { exact = false }
                            if !(a.contains(b) || b.contains(a)) { lenient = false }
                        }
                        guard dayAmount else { continue }
                        var t = draft
                        t.name = name; t.dateFormat = fname; t.amountStyle = style; t.pdf = mp
                        let cand = Candidate(template: t, dayAmountOK: true, exactDesc: exact, lenientDesc: lenient, rows: byID)
                        if exact { return t }
                        dayAmountMatches.append(cand)
                    }
                }
            }
        }
        // Try trimming the description band.
        for cand in dayAmountMatches {
            guard let mp = cand.template.pdf, let spec = ImportDateFormats.spec(cand.template.dateFormat) else { continue }
            let res = resolver(texts: texts, spec: spec, today: today)
            for s in samples {
                let line = prep.lines[s.rowID]
                guard let full = cand.rows[s.rowID] else { continue }
                let target = norm(s.description)
                if norm(full.description) == target { continue }
                let fullTokens = norm(full.description).split(separator: " ").map(String.init)
                let wanted = target.split(separator: " ").map(String.init)
                let inBandIdx = line.words.indices.filter { $0 < line.firstNumWord && inBand(mp.description, center(line.words[$0])) }
                let firstLine = inBandIdx.filter { dateParse(line, band: mp.date, spec: spec)?.1.contains($0) != true }
                let c1 = firstLine.count
                guard c1 > 0, !wanted.isEmpty, wanted.count <= fullTokens.count else { continue }
                for k in 0..<c1 {
                    let m = k + wanted.count
                    guard m <= fullTokens.count, Array(fullTokens[k..<m]) == wanted else { continue }
                    var nb = mp.description
                    if k > 0 {
                        let prev = line.words[firstLine[k - 1]], cur = line.words[firstLine[k]]
                        nb.minX = (prev.maxX + cur.x) / 2
                    }
                    var join = mp.joinWrappedLines
                    if m < fullTokens.count {
                        guard m <= c1 else { continue }
                        join = false
                        if m < c1 {
                            let last = line.words[firstLine[m - 1]], next = line.words[firstLine[m]]
                            nb.maxX = (last.maxX + next.x) / 2
                        }
                    }
                    var trial = mp
                    trial.description = nb
                    trial.joinWrappedLines = join
                    let raws = extract(prep, mapping: trial, spec: spec)
                    let rows = makeRows(raws, style: cand.template.amountStyle, resolver: res)
                    var byID: [Int: ParsedRow] = [:]
                    for r in rows { byID[r.id] = r }
                    let ok = samples.allSatisfy { s in
                        guard let r = byID[s.rowID] else { return false }
                        return r.day == s.day && r.amountCents == s.amountCents && norm(r.description) == norm(s.description)
                    }
                    if ok {
                        var t = cand.template
                        t.pdf = trial
                        return t
                    }
                }
            }
        }
        if let c = dayAmountMatches.first(where: { $0.lenientDesc }) { return c.template }
        return nil
    }

    // MARK: - Source text

    static func sourceText(_ lines: [TextLine], rowID: Int) -> String {
        guard rowID >= 0, rowID < lines.count else { return "" }
        let prep = prepare(lines)
        var parts = [prep.lines[rowID].text]
        let limit = max(prep.pitch * 2.2, 0.0001)
        var prev = prep.lines[rowID]
        var j = rowID + 1
        while j < prep.lines.count, parts.count < 4 {
            let l = prep.lines[j]
            guard l.page == prev.page, l.y - prev.y <= limit, l.nums.isEmpty, !l.isHeader, !l.words.isEmpty,
                  leadingDate(l.words) == nil, !StatementText.hit(l.lower, StatementText.skipPhrases), !isPageFooter(l.lower) else { break }
            parts.append(l.text)
            prev = l
            j += 1
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Printed balances

    static func printedBalances(_ lines: [TextLine]) -> (opening: Cents?, closing: Cents?) {
        let prep = prepare(lines)
        var opening: Cents?, closing: Cents?
        for l in prep.lines {
            guard let last = l.nums.last else { continue }
            let value = last.token.balanceValue
            if opening == nil, StatementText.hit(l.lower, StatementText.openingLabels) { opening = value }
            if StatementText.hit(l.lower, StatementText.closingLabels) { closing = value }
        }
        return (opening, closing)
    }
}
