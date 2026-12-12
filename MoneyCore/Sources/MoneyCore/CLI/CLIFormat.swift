// What `finances` prints: JSON with a fixed schema, plain tables, and CSV. The program around it only picks one.
import Foundation

public enum CLIFormat {
    public static let schema = 1
    static let demoBanner = "Demo data (Finances is showing its demo)."

    /// `payload` as `output`. Tables use the app's words, with days and times on the clock of `timeZone` as of `now`;
    /// `color` adds terminal colour to them (see `wantsColor`). JSON and CSV keep the codes, and never take colour.
    /// `width`, for the session: tables are fitted to that many terminal columns, and other lines wrap to it (`.max`
    /// counts columns and fits nothing). Nil, for one-shot output: laid out by Character, byte for byte as always.
    public static func render(_ payload: CLIPayload, as output: CLIOutput, locale: Locale = .current,
                              color: Bool = false, now: Date = Date(), timeZone: TimeZone = .current,
                              width: Int? = nil) -> String {
        let words = CLIWords(locale: locale, timeZone: timeZone, now: now)
        switch output {
        case .json: return json(payload)
        case .csv: return csv(payload) ?? table(payload, words: words, color: color, width: nil)
        case .table: return table(payload, words: words, color: color, width: width)
        }
    }

    /// `payload`'s table as the session draws it, line by line, without the break that ends the last. With a number
    /// for `width` (Inline's window, Full screen's pane), prose wraps at spaces and a table is fitted, never wrapped,
    /// so no row breaks in two.
    public static func lines(_ payload: CLIPayload, width: Int?, color: Bool, locale: Locale = .current,
                             now: Date = Date(), timeZone: TimeZone = .current) -> [String] {
        var lines = render(payload, as: .table, locale: locale, color: color, now: now, timeZone: timeZone, width: width)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Colour only for tables going to a terminal, and not when the person said no: `--no-color`, a `NO_COLOR` that
    /// isn't empty (no-color.org), or `TERM=dumb`.
    public static func wantsColor(output: CLIOutput, noColorFlag: Bool, environment: [String: String],
                                  stdoutIsTerminal: Bool) -> Bool {
        output == .table && !noColorFlag && stdoutIsTerminal && (environment["NO_COLOR"] ?? "").isEmpty
            && environment["TERM"] != "dumb"
    }

    /// An error as JSON (`{"error":{"code":3,"kind":"locked","message":"…"},"schema":1}`), or as `finances: message`
    /// for standard error.
    public static func renderError(_ e: CLIError, json: Bool) -> String {
        let message = CLIText.safe(e.message, keep: [])
        guard json else { return "finances: \(message)\n" }
        struct Body: Encodable { var code: Int32; var kind: CLIErrorKind; var message: String }
        struct Envelope: Encodable { var error: Body; var schema: Int }
        return encode(Envelope(error: Body(code: e.kind.exitCode, kind: e.kind, message: message), schema: schema))
            ?? "{\"error\":{\"code\":1,\"kind\":\"other\",\"message\":\"Couldn't format the error.\"},\"schema\":1}\n"
    }

    // MARK: JSON

    private static func encode(_ value: some Encodable) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        // JSONEncoder escapes C0 controls but writes DEL and C1 controls (such as U+009B, CSI) as they are. Escape
        // those too, so the data stays exact and nothing in the output can drive a terminal.
        var out = ""
        for scalar in String(decoding: data, as: UTF8.self).unicodeScalars {
            if (0x7F...0x9F).contains(scalar.value) {
                let hex = String(scalar.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            } else { out.unicodeScalars.append(scalar) }
        }
        return out + "\n"
    }

    /// The payload's own JSON (which already has `"type"`), plus `"schema":1`. Fields without a value are left out.
    private static func json(_ payload: CLIPayload) -> String {
        struct Envelope: Encodable {
            var payload: CLIPayload
            enum Key: String, CodingKey { case schema }
            func encode(to encoder: any Encoder) throws {
                var c = encoder.container(keyedBy: Key.self)
                try c.encode(CLIFormat.schema, forKey: .schema)
                try payload.encode(to: encoder)
            }
        }
        return encode(Envelope(payload: payload))
            ?? renderError(CLIError(kind: .other, message: "Couldn't format the answer."), json: true)
    }

    // MARK: CSV

    private static func csv(_ payload: CLIPayload) -> String? {
        let m = CLICSV.money, t = CLICSV.text
        func yes(_ b: Bool) -> ExportCell { .text(b ? "true" : "false") }
        switch payload {
        case .accounts(let p):
            return CLICSV.render(
                .accounts,
                header: ["id", "name", "institution", "kind", "subtype", "mask", "balance", "available", "limit",
                         "currency", "includeInNetWorth", "hidden", "balanceAsOf"],
                rows: p.accounts.map { a in
                    [.text(a.id), .text(a.name), .text(a.institution), .text(a.kind), t(a.subtype), t(a.mask),
                     m(a.balanceCents), m(a.availableCents), m(a.limitCents), .text(a.currency),
                     yes(a.includeInNetWorth), yes(a.hidden), t(a.balanceAsOf)]
                })
        case .transactions(let p):
            return CLICSV.render(
                .transactions,
                header: ["id", "day", "account", "accountID", "merchant", "name", "amount", "category", "categoryID",
                         "pending", "note"],
                rows: p.transactions.map { x in
                    [.text(x.id), .text(x.day), .text(x.account), .text(x.accountID), .text(x.merchant),
                     .text(x.name), .money(x.amountCents), .text(x.category), .text(x.categoryID), yes(x.pending),
                     t(x.note)]
                })
        case .spending(let p):
            return CLICSV.render(
                .transactions, header: ["key", "name", "amount", "previousAmount", "change"],
                rows: p.rows.map { [.text($0.key), .text($0.name), .money($0.cents), .money($0.previousCents),
                                    .money($0.changeCents)] })
        case .cashflow(let p):
            return CLICSV.render(
                .netWorth, header: ["month", "income", "spending", "net"],
                rows: p.months.map { [.text($0.month), .money($0.incomeCents), .money($0.spendingCents),
                                      .money($0.netCents)] })
        default:
            return nil
        }
    }

    // MARK: Tables

    private static func table(_ payload: CLIPayload, words w: CLIWords, color: Bool, width: Int?) -> String {
        let locale = w.locale
        func m(_ cents: Int64) -> String { MoneyFormat.string(cents, locale: locale) }
        func signed(_ cents: Int64) -> String { MoneyFormat.string(cents, signed: true, locale: locale) }
        func opt(_ cents: Int64?) -> String { cents.map(m) ?? "-" }
        /// Green for a gain, red for a loss.
        func gain(_ x: Double) -> CLIStyle? { x > 0 ? .good : x < 0 ? .bad : nil }
        /// The Budget screen's tones: on track green, close yellow, over pace red.
        func tone(_ status: String) -> CLIStyle? {
            switch BudgetStatus(rawValue: status) {
            case .onTrack: .good
            case .close: .warn
            case .overPace: .bad
            case nil: nil
            }
        }
        var lines: [CLILine] = []
        var demo = false

        switch payload {
        case .status(let p):
            demo = p.demo
            let touchIDOff = p.unlockFor == CLIUnlockDuration.off.rawValue
            lines = CLITable.pairs([
                ("Profile", p.profile), ("Command line", touchIDOff ? "Touch ID off" : p.cliLocked ? "Locked" : "Unlocked"),
                ("Unlocked until", p.unlockedUntil.map(w.time) ?? "-"), ("Access", w.access(p.access)),
                ("Unlock lasts", w.unlockFor(p.unlockFor)), ("Lock after", w.lockAfter(p.lockAfter)),
                ("Save questions", w.onOff(p.saveQuestions)), ("iPhone sync", w.syncMode(p.syncMode)),
                ("Last iPhone sync", w.ago(p.lastSyncWithIPhone)), ("Engine", w.engine(p.engine)),
            ], styles: ["Command line": p.cliLocked && !touchIDOff ? .warn : .good])
        case .summary(let p):
            demo = p.demo
            // "All spending": every category, where Home's budget card counts the budgeted ones only.
            var items = [("As of", w.day(p.asOf)), ("Net worth", m(p.netWorthCents)),
                         ("All spending this month", m(p.monthSpentCents))]
            if let v = p.budgetPlanCents { items.append(("Budget", m(v))) }
            if let v = p.freeToSpendCents { items.append(("Free to spend", m(v))) }
            if let v = p.budgetStatus { items.append(("Budget status", w.budgetStatus(v))) }
            if let v = p.lastSyncWithIPhone { items.append(("Last iPhone sync", w.ago(v))) }
            lines = CLITable.pairs(items, styles: [
                "Budget status": p.budgetStatus.flatMap(tone),
                "Free to spend": (p.freeToSpendCents ?? 0) < 0 ? .bad : nil,
            ])
            lines.append(.blank)
            if p.upcoming.isEmpty {
                lines.append(CLILine("Nothing due in the next 7 days."))
            } else {
                var t = CLITable([("Due", .left), ("What", .left), ("Kind", .left), ("Amount", .right)])
                for u in p.upcoming {
                    t.add([w.soon(u.day), u.title, w.upcomingKind(u.kind), m(u.amountCents)],
                          styles: [3: u.kind == UpcomingItem.Kind.income.rawValue ? .good : nil])
                }
                t.fit(width, dropping: ["Kind"])
                lines.append(CLILine("Due in the next 7 days", .bold))
                lines += t.lines()
            }
        case .accounts(let p):
            demo = p.demo
            if p.accounts.isEmpty {
                lines.append(CLILine("No accounts."))
            } else {
                var t = CLITable([("Name", .left), ("Institution", .left), ("Kind", .left), ("Account", .left),
                                  ("Balance", .right), ("Available", .right)])
                for a in p.accounts {
                    t.add([a.name + (a.hidden ? CLITable.hidden : ""), a.institution, w.accountKind(a.kind),
                           a.mask.map { "•••• \($0)" } ?? "", opt(a.balanceCents), opt(a.availableCents)])
                }
                t.fit(width, dropping: ["Account", "Kind", "Institution", "Available"])
                lines += t.lines()
            }
            lines.append(.blank)
            lines += CLITable.pairs([("Assets", m(p.assetsCents)), ("Debts", m(p.debtsCents)),
                                     ("Net worth", m(p.netWorthCents))])
        case .transactions(let p):
            demo = p.demo
            if p.transactions.isEmpty {
                lines.append(CLILine("No transactions from \(w.day(p.from)) to \(w.day(p.to))."))
            } else {
                var t = CLITable([("Date", .left), ("Account", .left), ("Merchant", .left), ("Category", .left),
                                  ("Amount", .right)])
                for x in p.transactions {
                    t.add([w.day(x.day), x.account, x.merchant + (x.pending ? CLITable.pending : ""), x.category,
                           m(x.amountCents)], styles: [4: x.amountCents > 0 ? .good : nil])
                }
                t.fit(width, dropping: ["Account", "Category"])
                lines += t.lines()
            }
            lines.append(.blank)
            // The totals are every match's, so the line says how many matched; the rows shown may be fewer.
            lines.append(CLILine("\(p.matched) matched from \(w.day(p.from)) to \(w.day(p.to)): "
                                 + "spending \(m(p.spendingCents)), income \(m(p.incomeCents))."))
            if p.transactions.count < p.matched {
                lines.append(CLILine("Showing the newest \(p.transactions.count) of \(p.matched). "
                                     + "Use -n or --all to see more.", .dim))
            }
        case .spending(let p):
            demo = p.demo
            lines.append(CLILine("Spending by \(p.by), \(w.month(p.month))", .bold))
            var t = CLITable([(p.by == "merchant" ? "Merchant" : "Category", .left), ("This month", .right),
                              ("Last month", .right), ("Change", .right)])
            for r in p.rows { t.add([r.name, m(r.cents), m(r.previousCents), signed(r.changeCents)]) }
            t.add(["Total", m(p.totalCents), m(p.previousTotalCents), signed(p.totalCents - p.previousTotalCents)],
                  styles: [0: .bold, 1: .bold, 2: .bold, 3: .bold])
            t.fit(width, dropping: ["Last month"])
            lines += t.lines()
        case .budget(let p):
            demo = p.demo
            lines = CLITable.pairs([
                ("Month", w.month(p.month)), ("Plan", m(p.planCents)), ("Spent", m(p.spentCents)),
                ("Bills due", m(p.billsDueCents)), ("Free to spend", m(p.freeToSpendCents)),
                ("Safe per day", m(p.safePerDayCents)), ("Status", w.budgetStatus(p.status)),
                ("Days left", "\(p.daysLeft)"),
            ], styles: ["Status": tone(p.status), "Free to spend": p.freeToSpendCents < 0 ? .bad : nil])
            if !p.lines.isEmpty {
                lines.append(.blank)
                var t = CLITable([("Category", .left), ("Target", .right), ("Spent", .right), ("Left", .right),
                                  ("Projected", .right), ("Per day", .right), ("Status", .left)])
                for l in p.lines {
                    t.add([l.category, m(l.targetCents), m(l.spentCents), m(l.leftCents), m(l.projectedCents),
                           m(l.roomPerDayCents), w.budgetStatus(l.status)],
                          styles: [3: l.leftCents < 0 ? .bad : nil, 6: tone(l.status)])
                }
                t.fit(width, dropping: ["Projected", "Per day", "Target"])
                lines += t.lines()
            }
        case .bills(let p):
            demo = p.demo
            if p.bills.isEmpty {
                lines.append(CLILine("No recurring bills found."))
            } else {
                var t = CLITable([("Merchant", .left), ("Category", .left), ("How often", .left), ("Next", .left),
                                  ("Kind", .left), ("Typical", .right)])
                for b in p.bills {
                    t.add([b.merchant, b.category, w.cadence(b.cadence), b.nextDay.map(w.soon) ?? "-",
                           b.subscription ? "Subscription" : "Bill", (b.amountVaries ? "~" : "") + m(b.typicalCents)])
                }
                t.fit(width, dropping: ["Kind", "How often", "Category"])
                lines += t.lines()
            }
        case .networth(let p):
            demo = p.demo
            lines = CLITable.pairs([
                ("Net worth", m(p.netWorthCents)), ("Checking", m(p.checkingCents)), ("Savings", m(p.savingsCents)),
                ("Investments", m(p.investmentsCents)), ("Other assets", m(p.cashCents)), ("Owed", m(p.owedCents)),
            ])
            if let c = p.change {
                lines.append(.blank)
                lines.append(CLILine(spans: [
                    CLISpan("Over \(w.range(c.range)), since \(w.day(c.startDay)): "),
                    CLISpan(signed(c.deltaCents), gain(Double(c.deltaCents))),
                    CLISpan(" (\(m(c.startCents)) to \(m(c.endCents)))"),
                ]))
            }
            if let history = p.history, !history.isEmpty {
                lines.append(.blank)
                var t = CLITable([("Day", .left), ("Net worth", .right)])
                for h in history { t.add([w.day(h.day), m(h.cents)]) }
                lines += t.lines()
            }
        case .cashflow(let p):
            demo = p.demo
            var t = CLITable([("Month", .left), ("In", .right), ("Out", .right), ("Net", .right)])
            for x in p.months {
                t.add([w.month(x.month), m(x.incomeCents), m(x.spendingCents), signed(x.netCents)],
                      styles: [3: gain(Double(x.netCents))])
            }
            lines += t.lines()
        case .investments(let p):
            demo = p.demo
            if p.holdings.isEmpty {
                lines.append(CLILine("No holdings."))
            } else {
                var t = CLITable([("Account", .left), ("Ticker", .left), ("Name", .left), ("Quantity", .right),
                                  ("Price", .right), ("Value", .right), ("Cost basis", .right), ("Gain", .right)])
                for h in p.holdings {
                    t.add([h.account, h.ticker ?? "", h.name, h.quantity, opt(h.priceCents), m(h.valueCents),
                           opt(h.costBasisCents), h.gainCents.map(signed) ?? "-"],
                          styles: [7: h.gainCents.flatMap { gain(Double($0)) }])
                }
                t.fit(width, dropping: ["Account", "Name", "Cost basis", "Price", "Quantity"])
                lines += t.lines()
            }
            lines.append(.blank)
            var items = [("Total", m(p.totalCents))]
            if let r = p.returnPercent {
                items.append(("Return", String(format: "%+.2f%%", r) + (p.returnRange.map { " over \(w.range($0))" } ?? "")))
            }
            lines += CLITable.pairs(items, styles: ["Return": p.returnPercent.flatMap(gain)])
        case .answer(let p):
            demo = p.demo
            lines.append(CLILine(CLITable.cleanKeepingNewlines(p.answer)))
            if !p.sources.isEmpty {
                lines.append(.blank)
                lines.append(CLILine("Sources", .bold))
                for s in p.sources {
                    lines.append(CLILine("  - " + CLITable.clean(s.title) + ": " + CLITable.clean(s.detail)
                                         + (s.value.map { " (\(CLITable.clean($0)))" } ?? ""), .dim))
                }
            }
            if !p.followUps.isEmpty {
                lines.append(.blank)
                lines.append(CLILine("You could also ask", .bold))
                for f in p.followUps { lines.append(CLILine("  - " + CLITable.clean(f))) }
            }
            if !p.exports.isEmpty {
                lines.append(.blank)
                lines.append(CLILine(p.exports.count == 1
                                     ? "This answer offers a file; run again with --save DIR to save it."
                                     : "This answer offers files; run again with --save DIR to save them."))
                for e in p.exports {
                    lines.append(CLILine("  - " + CLITable.clean(e.title) + " (" + CLITable.clean(e.format) + ")"))
                }
            }
            if let note = p.note {
                // What the answer couldn't be sure of: the one thing here worth catching the eye.
                lines.append(.blank)
                lines.append(CLILine("Note: " + CLITable.cleanKeepingNewlines(note), .warn))
            }
            lines.append(.blank)
            switch p.answeredBy {
            case "computed": lines.append(CLILine("Answered by computing from your data.", .dim))
            case "help": lines.append(CLILine("This is Finances' help text; the question wasn't answered.", .dim))
            default: lines.append(CLILine("Answered by " + CLITable.clean(w.engine(p.answeredBy)) + ".", .dim))
            }
        case .settings(let p):
            lines = CLITable.pairs([("Access", w.access(p.access)), ("Unlock lasts", w.unlockFor(p.unlockFor)),
                                    ("Lock after", w.lockAfter(p.lockAfter)),
                                    ("Save questions", w.onOff(p.saveQuestions))])
        case .unlocked(let p):
            if p.touchIDOff == true {
                lines.append(CLILine("Touch ID is off for the command line; nothing to unlock."))
            } else {
                lines.append(CLILine(p.unlockedUntil.map { "Unlocked until \(w.time($0))." } ?? "Unlocked."))
            }
        case .locked(let p):
            if p.touchIDOff == true {
                lines.append(CLILine("Touch ID is off for the command line, so it stays open. Turn it on in Settings to lock it."))
            } else {
                lines.append(CLILine("Locked."))
            }
        }

        if demo { lines.insert(CLILine(demoBanner, .warn), at: 0) }
        // Every run is made safe as it's printed: nothing but line feeds (and, with colour, this tool's own codes)
        // may reach the terminal as a control character. In a pane (`width` set) a table keeps its own fit and every
        // other line wraps at spaces, so no figure in the totals or a note is cut off.
        return lines.flatMap { line -> [String] in
            let text = line.printed(color: color)
            guard let width, !line.isTableRow else { return [text] }
            return text.split(separator: "\n", omittingEmptySubsequences: false)
                .flatMap { CLIScreenText.wrap(String($0), to: width) }
        }.joined(separator: "\n") + "\n"
    }
}
