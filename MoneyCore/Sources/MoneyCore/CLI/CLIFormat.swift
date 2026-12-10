// What `finances` prints: JSON with a fixed schema, plain tables, and CSV. The program around it only picks one.
import Foundation

public enum CLIFormat {
    public static let schema = 1
    static let demoBanner = "Demo data (Finances is showing its demo)."

    public static func render(_ payload: CLIPayload, as output: CLIOutput, locale: Locale = .current) -> String {
        switch output {
        case .json: return json(payload)
        case .csv: return csv(payload) ?? table(payload, locale: locale)
        case .table: return table(payload, locale: locale)
        }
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

    private static func table(_ payload: CLIPayload, locale: Locale) -> String {
        func m(_ cents: Int64) -> String { MoneyFormat.string(cents, locale: locale) }
        func signed(_ cents: Int64) -> String { MoneyFormat.string(cents, signed: true, locale: locale) }
        func opt(_ cents: Int64?) -> String { cents.map(m) ?? "-" }
        var lines: [String] = []
        var demo = false

        switch payload {
        case .status(let p):
            demo = p.demo
            lines = CLITable.pairs([
                ("Profile", p.profile), ("Command line", p.cliLocked ? "locked" : "unlocked"),
                ("Unlocked until", p.unlockedUntil ?? "-"), ("Access", p.access), ("Unlock lasts", p.unlockFor),
                ("Lock after", p.lockAfter), ("Save questions", p.saveQuestions ? "on" : "off"),
                ("iPhone sync", p.syncMode), ("Last iPhone sync", p.lastSyncWithIPhone ?? "-"), ("Engine", p.engine),
            ])
        case .summary(let p):
            demo = p.demo
            // "All spending": every category, where Home's budget card counts the budgeted ones only.
            var items = [("As of", p.asOf), ("Net worth", m(p.netWorthCents)),
                         ("All spending this month", m(p.monthSpentCents))]
            if let v = p.budgetPlanCents { items.append(("Budget", m(v))) }
            if let v = p.freeToSpendCents { items.append(("Free to spend", m(v))) }
            if let v = p.budgetStatus { items.append(("Budget status", v)) }
            if let v = p.lastSyncWithIPhone { items.append(("Last iPhone sync", v)) }
            lines = CLITable.pairs(items)
            lines.append("")
            if p.upcoming.isEmpty {
                lines.append("Nothing due in the next 7 days.")
            } else {
                var t = CLITable([("Due", .left), ("What", .left), ("Kind", .left), ("Amount", .right)])
                for u in p.upcoming { t.add([u.day, u.title, u.kind, m(u.amountCents)]) }
                lines.append("Due in the next 7 days")
                lines += t.lines()
            }
        case .accounts(let p):
            demo = p.demo
            if p.accounts.isEmpty {
                lines.append("No accounts.")
            } else {
                var t = CLITable([("Name", .left), ("Institution", .left), ("Kind", .left), ("Account", .left),
                                  ("Balance", .right), ("Available", .right)])
                for a in p.accounts {
                    t.add([a.name + (a.hidden ? " (hidden)" : ""), a.institution, a.kind,
                           a.mask.map { "•••• \($0)" } ?? "", opt(a.balanceCents), opt(a.availableCents)])
                }
                lines += t.lines()
            }
            lines.append("")
            lines += CLITable.pairs([("Assets", m(p.assetsCents)), ("Debts", m(p.debtsCents)),
                                     ("Net worth", m(p.netWorthCents))])
        case .transactions(let p):
            demo = p.demo
            if p.transactions.isEmpty {
                lines.append("No transactions from \(p.from) to \(p.to).")
            } else {
                var t = CLITable([("Date", .left), ("Account", .left), ("Merchant", .left), ("Category", .left),
                                  ("Amount", .right)])
                for x in p.transactions {
                    t.add([x.day, x.account, x.merchant + (x.pending ? " (pending)" : ""), x.category, m(x.amountCents)])
                }
                lines += t.lines()
            }
            lines.append("")
            // The totals are every match's, so the line says how many matched; the rows shown may be fewer.
            lines.append("\(p.matched) matched from \(p.from) to \(p.to): "
                         + "spending \(m(p.spendingCents)), income \(m(p.incomeCents)).")
            if p.transactions.count < p.matched {
                lines.append("Showing the newest \(p.transactions.count) of \(p.matched). Use -n or --all to see more.")
            }
        case .spending(let p):
            demo = p.demo
            lines.append("Spending by \(p.by), \(p.month)")
            var t = CLITable([(p.by == "merchant" ? "Merchant" : "Category", .left), ("This month", .right),
                              ("Last month", .right), ("Change", .right)])
            for r in p.rows { t.add([r.name, m(r.cents), m(r.previousCents), signed(r.changeCents)]) }
            t.add(["Total", m(p.totalCents), m(p.previousTotalCents), signed(p.totalCents - p.previousTotalCents)])
            lines += t.lines()
        case .budget(let p):
            demo = p.demo
            lines = CLITable.pairs([
                ("Month", p.month), ("Plan", m(p.planCents)), ("Spent", m(p.spentCents)),
                ("Bills due", m(p.billsDueCents)), ("Free to spend", m(p.freeToSpendCents)),
                ("Safe per day", m(p.safePerDayCents)), ("Status", p.status), ("Days left", "\(p.daysLeft)"),
            ])
            if !p.lines.isEmpty {
                lines.append("")
                var t = CLITable([("Category", .left), ("Target", .right), ("Spent", .right), ("Left", .right),
                                  ("Projected", .right), ("Per day", .right), ("Status", .left)])
                for l in p.lines {
                    t.add([l.category, m(l.targetCents), m(l.spentCents), m(l.leftCents), m(l.projectedCents),
                           m(l.roomPerDayCents), l.status])
                }
                lines += t.lines()
            }
        case .bills(let p):
            demo = p.demo
            if p.bills.isEmpty {
                lines.append("No recurring bills found.")
            } else {
                var t = CLITable([("Merchant", .left), ("Category", .left), ("Cadence", .left), ("Next", .left),
                                  ("Kind", .left), ("Typical", .right)])
                for b in p.bills {
                    t.add([b.merchant, b.category, b.cadence, b.nextDay ?? "-", b.subscription ? "subscription" : "bill",
                           (b.amountVaries ? "~" : "") + m(b.typicalCents)])
                }
                lines += t.lines()
            }
        case .networth(let p):
            demo = p.demo
            lines = CLITable.pairs([
                ("Net worth", m(p.netWorthCents)), ("Checking", m(p.checkingCents)), ("Savings", m(p.savingsCents)),
                ("Cash", m(p.cashCents)), ("Investments", m(p.investmentsCents)), ("Owed", m(p.owedCents)),
            ])
            if let c = p.change {
                lines.append("")
                lines.append("Over \(c.range), since \(c.startDay): \(signed(c.deltaCents)) (\(m(c.startCents)) to \(m(c.endCents)))")
            }
            if let history = p.history, !history.isEmpty {
                lines.append("")
                var t = CLITable([("Day", .left), ("Net worth", .right)])
                for h in history { t.add([h.day, m(h.cents)]) }
                lines += t.lines()
            }
        case .cashflow(let p):
            demo = p.demo
            var t = CLITable([("Month", .left), ("In", .right), ("Out", .right), ("Net", .right)])
            for x in p.months { t.add([x.month, m(x.incomeCents), m(x.spendingCents), signed(x.netCents)]) }
            lines += t.lines()
        case .investments(let p):
            demo = p.demo
            if p.holdings.isEmpty {
                lines.append("No holdings.")
            } else {
                var t = CLITable([("Account", .left), ("Ticker", .left), ("Name", .left), ("Quantity", .right),
                                  ("Price", .right), ("Value", .right), ("Cost basis", .right), ("Gain", .right)])
                for h in p.holdings {
                    t.add([h.account, h.ticker ?? "", h.name, h.quantity, opt(h.priceCents), m(h.valueCents),
                           opt(h.costBasisCents), h.gainCents.map(signed) ?? "-"])
                }
                lines += t.lines()
            }
            lines.append("")
            var items = [("Total", m(p.totalCents))]
            if let r = p.returnPercent {
                items.append(("Return", String(format: "%+.2f%%", r) + (p.returnRange.map { " over \($0)" } ?? "")))
            }
            lines += CLITable.pairs(items)
        case .answer(let p):
            demo = p.demo
            lines.append(CLITable.cleanKeepingNewlines(p.answer))
            if !p.sources.isEmpty {
                lines.append("")
                lines.append("Sources")
                for s in p.sources {
                    lines.append("  - " + CLITable.clean(s.title) + ": " + CLITable.clean(s.detail)
                                 + (s.value.map { " (\(CLITable.clean($0)))" } ?? ""))
                }
            }
            if !p.followUps.isEmpty {
                lines.append("")
                lines.append("You could also ask")
                for f in p.followUps { lines.append("  - " + CLITable.clean(f)) }
            }
            if !p.exports.isEmpty {
                lines.append("")
                lines.append(p.exports.count == 1
                             ? "This answer offers a file; run again with --save DIR to save it."
                             : "This answer offers files; run again with --save DIR to save them.")
                for e in p.exports { lines.append("  - " + CLITable.clean(e.title) + " (" + CLITable.clean(e.format) + ")") }
            }
            if let note = p.note {
                lines.append("")
                lines.append("Note: " + CLITable.cleanKeepingNewlines(note))
            }
            lines.append("")
            switch p.answeredBy {
            case "computed": lines.append("Answered by computing from your data.")
            case "help": lines.append("This is Finances' help text; the question wasn't answered.")
            default: lines.append("Answered by " + CLITable.clean(p.answeredBy) + ".")
            }
        case .settings(let p):
            lines = CLITable.pairs([("Access", p.access), ("Unlock lasts", p.unlockFor), ("Lock after", p.lockAfter),
                                    ("Save questions", p.saveQuestions ? "on" : "off")])
        case .unlocked(let p):
            lines.append(p.unlockedUntil.map { "Unlocked until \($0)." } ?? "Unlocked.")
        case .locked:
            lines.append("Locked.")
        }

        if demo { lines.insert(demoBanner, at: 0) }
        // Whatever was built above, nothing but line feeds may reach the terminal as a control character.
        return CLIText.safe(lines.joined(separator: "\n")) + "\n"
    }
}
