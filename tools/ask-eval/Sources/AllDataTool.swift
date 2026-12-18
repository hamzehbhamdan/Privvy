import Foundation
@testable import MoneyCore

/// `ask-eval search-agent --tool all`: one tool, `get_data`, that shows Claude ALL of the person's data, raw: every
/// transaction (marked spending, income, transfer or excluded), every account with its balance and card statement,
/// recurring bills and paychecks, budget plans, holdings and investment trades, and balance and net-worth history.
/// None of Ask's own tools or typed questions: raw data, plus what the app's screens show (net worth now, each
/// month's budget as the Budget screen shows it). Claude works out everything else itself. The owner, Dec 18: "i want it to be a very capable tool that shows all data".
enum AllDataTool {
    struct Txn: Sendable {
        var day: DayKey
        var store: String
        var description: String
        var category: String
        /// The category's kind: spending, income, transfer (incl. card payments) or excluded.
        var type: String
        var account: String
        var accountType: String
        /// Signed: money in is positive, money out negative.
        var cents: Int
        var pending: Bool
    }

    struct Point: Sendable {
        var day: DayKey
        var netWorth: Int
        var cash: Int
        var investments: Int?
        var approximate: Bool
    }

    struct Data: Sendable {
        var txns: [Txn]
        var points: [Point]
        /// Per account (display name): balance snapshots, oldest first.
        var snapshots: [(name: String, days: [(DayKey, Int)])]
        var today: DayKey
        var accounts: String
        var recurring: String
        var budgets: [(month: String, json: JSONValue)]
        var investments: String
        var trades: [(DayKey, JSONValue)]
        var categories: String
    }

    static func d(_ c: Int) -> String { String(format: "%.2f", Double(c) / 100) }
    static func d(_ c: Cents) -> String { d(Int(c)) }
    static func num(_ x: Decimal) -> String { NSDecimalNumber(decimal: x).stringValue }

    // MARK: Building the data once

    static func data(_ ins: Insights) -> Data {
        let L = ins.ledger
        func acctName(_ id: String?) -> String { id.flatMap { L.account($0)?.displayName } ?? "-" }
        func cat(_ id: CategoryID?) -> Category? { L.category(id) }

        var txns: [Txn] = []
        for t in L.transactions {
            let a = L.account(t.accountID)
            let c = cat(t.effectiveCategoryID)
            let type: String = t.transferPairID != nil ? "transfer" : (c?.kind.rawValue ?? "spending")
            txns.append(Txn(day: t.day, store: t.displayMerchant, description: t.name, category: c?.name ?? "Uncategorized",
                            type: type, account: a?.displayName ?? "-", accountType: a?.subtype ?? a?.kind.rawValue ?? "other",
                            cents: -Int(t.amountCents), pending: t.pending))
        }
        txns.sort { ($0.day.daysSinceEpoch, $0.cents) > ($1.day.daysSinceEpoch, $1.cents) }

        // Accounts, with card statements.
        var accts: [JSONValue] = []
        for a in L.accounts where !a.isHidden {
            var o: [String: JSONValue] = ["name": .string(a.displayName), "type": .string(a.kind.rawValue),
                                          "subtype": .string(a.subtype ?? "-"), "counts_in_net_worth": .bool(a.includeInNetWorth)]
            if let c = a.currentCents { o[a.kind.isLiability ? "balance_owed" : "balance"] = .string(d(c)) }
            if let c = a.availableCents { o["available"] = .string(d(c)) }
            if let c = a.limitCents { o["credit_limit"] = .string(d(c)) }
            if let l = L.liabilities.first(where: { $0.accountID == a.id }) {
                if let x = l.aprPercent { o["apr_percent"] = .string(num(x)) }
                if let x = l.statementCents { o["last_statement_balance"] = .string(d(x)) }
                if let x = l.statementDay { o["last_statement_date"] = .string(x.iso) }
                if let x = l.minPaymentCents { o["minimum_payment_due"] = .string(d(x)) }
                if let x = l.dueDay { o["payment_due_date"] = .string(x.iso) }
                if let x = l.lastPaymentCents { o["last_payment"] = .string(d(x)) }
                if let x = l.lastPaymentDay { o["last_payment_date"] = .string(x.iso) }
            }
            accts.append(.object(o))
        }
        let manual: [JSONValue] = L.manualAssets.map {
            ["name": .string($0.name), "value": .string(d($0.valueCents)), "counts_in_net_worth": .bool($0.includeInNetWorth)]
        }
        let accounts: JSONValue = ["as_of": .string(ins.today.iso), "accounts": .array(accts), "other_assets": .array(manual),
                                   "net_worth_now": .string(d(ins.netWorthCents))]

        // Recurring bills, income and paychecks.
        func stream(_ s: RecurringStream) -> JSONValue {
            var o: [String: JSONValue] = ["name": .string(s.merchant), "usual_amount": .string(d(s.typicalCents)),
                                          "how_often": .string(s.cadence.rawValue), "last_date": .string(s.lastDay.iso),
                                          "category": .string(cat(s.categoryID)?.name ?? "-"), "account": .string(acctName(s.accountID))]
            if let n = s.nextDay { o["next_date"] = .string(n.iso) }
            if s.isSubscription { o["subscription"] = true }
            if s.amountVaries { o["amount_varies"] = true }
            if let f = s.firstDay { o["first_date"] = .string(f.iso) }
            return .object(o)
        }
        var pay: [String: JSONValue] = [:]
        if let p = ins.payroll.schedule {
            pay["how_often"] = .string(p.cadence.rawValue)
            pay["usual_amount"] = .string(d(p.typicalCents))
            pay["last_date"] = .string(p.lastDay.iso)
            let m = ins.today.monthKey
            let next = (ins.payroll.expected(month: m, today: ins.today) + ins.payroll.expected(month: m.adding(months: 1), today: ins.today))
                .filter { $0.day.daysSinceEpoch >= ins.today.daysSinceEpoch }
            pay["expected_next"] = .array(next.map { ["date": .string($0.day.iso), "amount": .string(d($0.cents))] })
        }
        let inactive = L.recurring.filter { !$0.isActive }
        let recurring: JSONValue = ["as_of": .string(ins.today.iso), "bills": .array(ins.bills.map(stream)),
                                    "other_recurring_income": .array(ins.incomeStreams.map(stream)),
                                    "paychecks": .object(pay), "stopped": .array(inactive.map(stream))]

        // Budgets, one per month from the first month of data: what the Budget screen shows (the plan, spent, bills
        // still due, free to spend, projected, per category), built by the app's own budget code.
        var budgets: [(String, JSONValue)] = []
        if let firstDay = L.transactions.map(\.day).min() {
            var m = firstDay.monthKey
            while m <= ins.today.monthKey {
                let b = ins.budget(month: m)
                let sm = b.summary
                let lines: [JSONValue] = b.lines.map { l in
                    ["category": .string(cat(l.category)?.name ?? l.category.rawValue), "plan": .string(d(l.targetCents)),
                     "spent": .string(d(l.spentCents)), "bills_still_due": .string(d(l.upcomingCents)),
                     "projected": .string(d(l.projectedCents)), "status": .string(l.status.label)]
                }
                budgets.append((m.string, ["month": .string(m.string), "plan_total": .string(d(sm.planTotalCents)),
                                           "spent": .string(d(sm.spentCents)), "bills_still_due": .string(d(sm.billsDueCents)),
                                           "free_to_spend": .string(d(sm.freeToSpendCents)),
                                           "projected_total": .string(d(sm.projectedTotalCents)), "status": .string(sm.status.label),
                                           "days_left": .number(Double(sm.daysLeft)), "categories": .array(lines)]))
                m = m.adding(months: 1)
            }
        }

        // Holdings and trades.
        func sec(_ id: String?) -> Security? { L.securities.first { $0.id == id } }
        let holdings: [JSONValue] = L.holdings.map { h in
            var o: [String: JSONValue] = ["account": .string(acctName(h.accountID)), "name": .string(sec(h.securityID)?.name ?? h.securityID),
                                          "quantity": .string(num(h.quantity)), "price": .string(num(h.price)),
                                          "value": .string(d(h.valueCents))]
            if let t = sec(h.securityID)?.ticker { o["ticker"] = .string(t) }
            if let t = sec(h.securityID)?.type { o["security_type"] = .string(t) }
            if let p = h.priceAsOf { o["price_as_of"] = .string(p.iso) }
            if let c = h.costBasisCents { o["cost_basis"] = .string(d(c)) }
            return .object(o)
        }
        let total = L.holdings.reduce(Cents(0)) { $0 + $1.valueCents }
        let investments: JSONValue = ["holdings": .array(holdings), "holdings_total": .string(d(total))]
        let trades: [(DayKey, JSONValue)] = L.investmentTxns.sorted { $0.day > $1.day }.map { t in
            var o: [String: JSONValue] = ["date": .string(t.day.iso), "account": .string(acctName(t.accountID)),
                                          "type": .string(t.type), "amount": .string(d(t.amountCents))]
            if let s = t.subtype { o["subtype"] = .string(s) }
            if let s = sec(t.securityID) { o["security"] = .string(s.ticker ?? s.name) }
            if t.quantity != 0 { o["quantity"] = .string(num(t.quantity)) }
            if t.price != 0 { o["price"] = .string(num(t.price)) }
            if let f = t.feesCents, f != 0 { o["fees"] = .string(d(f)) }
            return (t.day, .object(o))
        }

        let categories: JSONValue = .array(L.categories.sorted { $0.sortOrder < $1.sortOrder }.map {
            ["name": .string($0.name), "type": .string($0.kind.rawValue), "counts_in_budget": .bool($0.countsInBudget),
             "fixed_cost": .bool($0.isFixed)]
        })

        let points = ins.netWorthDays.map {
            Point(day: $0.day, netWorth: Int($0.totalCents), cash: Int($0.cashCents), investments: $0.investmentsCents.map { Int($0) },
                  approximate: $0.approximate)
        }
        var snaps: [(String, [(DayKey, Int)])] = []
        for a in L.accounts where !a.isHidden {
            let days = L.snapshots.filter { $0.accountID == a.id }.sorted { $0.day < $1.day }.map { ($0.day, Int($0.balanceCents)) }
            if !days.isEmpty { snaps.append((a.displayName, days)) }
        }
        return Data(txns: txns, points: points, snapshots: snaps, today: ins.today, accounts: accounts.jsonText,
                    recurring: recurring.jsonText, budgets: budgets, investments: investments.jsonText, trades: trades,
                    categories: categories.jsonText)
    }

    // MARK: The one tool

    static func call(_ D: Data, _ input: JSONValue) -> String {
        func text(_ k: String) -> String? {
            guard let s = input[k]?.string?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            return s.lowercased()
        }
        let from = text("from").flatMap { DayKey(iso: $0) }, to = text("to").flatMap { DayKey(iso: $0) }
        let limit = min(max(input["limit"]?.int ?? 50, 1), 300)
        switch text("what") {
        case "accounts": return D.accounts
        case "recurring": return D.recurring
        case "categories": return D.categories
        case "budgets":
            // Without `month`: every month's totals, and the categories for this month only.
            let month = text("month"), now = D.today.monthKey.string
            let picked: [JSONValue] = D.budgets.filter { month == nil || $0.month == month }.map { b in
                guard month == nil, b.month != now, case .object(var o) = b.json else { return b.json }
                o["categories"] = nil
                return .object(o)
            }
            return picked.isEmpty ? #"{"error":"no budget for that month; months run 2025-10 to 2026-12"}"# : JSONValue.array(picked).jsonText
        case "investments":
            let trades = D.trades.filter { (from == nil || $0.0 >= from!) && (to == nil || $0.0 <= to!) }
            guard case .object(var o) = JSONValue.parse(D.investments) ?? [:] else { return D.investments }
            o["trades"] = .array(trades.prefix(limit).map(\.1))
            o["trades_not_shown"] = .number(Double(max(trades.count - limit, 0)))
            return JSONValue.object(o).jsonText
        case "balance_history": return history(D, from: from, to: to, step: text("step") ?? "month")
        case "transactions": return transactions(D, input, from: from, to: to, limit: limit)
        default:
            return #"{"error":"what must be one of transactions, accounts, recurring, budgets, investments, balance_history, categories"}"#
        }
    }

    static func transactions(_ D: Data, _ input: JSONValue, from: DayKey?, to: DayKey?, limit: Int) -> String {
        func text(_ k: String) -> String? {
            guard let s = input[k]?.string?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            return s.lowercased()
        }
        let words = text("text"), category = text("category"), account = text("account")
        let type = text("type"), direction = text("direction")
        let minC = input["min_amount"]?.number.map { Int(($0 * 100).rounded()) }
        let maxC = input["max_amount"]?.number.map { Int(($0 * 100).rounded()) }
        let matched = D.txns.filter { t in
            if let words {
                let hay = "\(t.store) \(t.description) \(t.category)".lowercased()
                let parts = words.split(separator: " ").map(String.init).filter { $0.count > 1 }
                if !hay.contains(words) && !(!parts.isEmpty && parts.allSatisfy { hay.contains($0) }) { return false }
            }
            if let category, !t.category.lowercased().contains(category) { return false }
            if let account, !"\(t.account) \(t.accountType)".lowercased().contains(account) { return false }
            if let type, t.type != type { return false }
            if let from, t.day < from { return false }
            if let to, t.day > to { return false }
            if let minC, abs(t.cents) < minC { return false }
            if let maxC, abs(t.cents) > maxC { return false }
            if direction == "in", t.cents <= 0 { return false }
            if direction == "out", t.cents >= 0 { return false }
            return true
        }
        var byType: [String: JSONValue] = [:]
        for k in ["spending", "income", "transfer", "excluded"] {
            let rows = matched.filter { $0.type == k }
            guard !rows.isEmpty else { continue }
            let i = rows.filter { $0.cents > 0 }.reduce(0) { $0 + $1.cents }
            let o = rows.filter { $0.cents < 0 }.reduce(0) { $0 - $1.cents }
            byType[k] = ["count": .number(Double(rows.count)), "money_in": .string(d(i)), "money_out": .string(d(o))]
        }
        let rows: [JSONValue] = matched.prefix(limit).map { t in
            var o: [String: JSONValue] = ["date": .string(t.day.iso), "store": .string(t.store), "category": .string(t.category),
                                          "type": .string(t.type), "account": .string(t.account), "amount": .string(d(t.cents))]
            if t.description != t.store { o["description"] = .string(t.description) }
            if t.pending { o["pending"] = true }
            return .object(o)
        }
        let moneyIn = matched.filter { $0.cents > 0 }.reduce(0) { $0 + $1.cents }
        let moneyOut = matched.filter { $0.cents < 0 }.reduce(0) { $0 - $1.cents }
        let out: JSONValue = ["matched": .number(Double(matched.count)), "money_in": .string(d(moneyIn)),
                              "money_out": .string(d(moneyOut)), "by_type": .object(byType), "rows": .array(rows),
                              "rows_not_shown": .number(Double(max(matched.count - limit, 0)))]
        return out.jsonText
    }

    static func history(_ D: Data, from: DayKey?, to: DayKey?, step: String) -> String {
        guard let first = D.points.first?.day else { return #"{"error":"no history"}"# }
        let end = min(to ?? D.today, D.today), start = max(from ?? first, first)
        guard start <= end else { return #"{"error":"from is after to"}"# }
        var days: [DayKey] = []
        switch step {
        case "day":
            var x = start
            while x <= end { days.append(x); x = x.adding(days: 1) }
        case "week":
            var x = end
            while x >= start { days.insert(x, at: 0); x = x.adding(days: -7) }
            if days.first != start { days.insert(start, at: 0) }
        default:
            days.append(start)
            var m = start.monthKey
            while m.lastDay < end { if m.lastDay > start { days.append(m.lastDay) }; m = m.adding(months: 1) }
            if days.last != end { days.append(end) }
        }
        guard days.count <= 200 else {
            return #"{"error":"more than 200 points; use a larger step or a shorter range"}"#
        }
        let byDay = Dictionary(D.points.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        let out: [JSONValue] = days.compactMap { day in
            guard let p = byDay[day] ?? D.points.last(where: { $0.day <= day }) else { return nil }
            var o: [String: JSONValue] = ["date": .string(day.iso), "net_worth": .string(d(p.netWorth)), "cash_minus_debt": .string(d(p.cash))]
            if let i = p.investments { o["investments"] = .string(d(i)) }
            if p.approximate { o["approximate"] = true }
            var accts: [String: JSONValue] = [:]
            for s in D.snapshots { if let b = s.days.last(where: { $0.0 <= day }) { accts[s.name] = .string(d(b.1)) } }
            if !accts.isEmpty { o["accounts"] = .object(accts) }
            return .object(o)
        }
        let res: JSONValue = ["points": .array(out),
                              "note": "net_worth = cash_minus_debt + investments. Card and loan balances in accounts are amounts owed."]
        return res.jsonText
    }

    static let system = """
    You are the assistant in a personal money app. The person has linked their bank accounts, credit cards and \
    investment accounts. You can see their money only through the get_data tool, which shows all of their data: every \
    transaction, account balances and card statements, recurring bills and paychecks, budget plans, investments, and \
    balance and net-worth history. Today is Thursday, December 10, 2026.

    Answer the person's question from what the tool returns. Give exact dollar figures. If their data can't answer \
    it, say so plainly; don't guess or make up figures. Keep the answer short.
    """

    static let tool: JSONValue = [
        "name": "get_data",
        "description": """
        Shows the person's financial data, as of today (2026-12-10). Pick what to see with `what`:
        - transactions: every transaction on every account, 2025-10-10 to today, newest first. Optional filters (a \
        row must match all given): text, category, account, type, from, to, min_amount, max_amount, direction, limit. \
        Each row has date, store, category, type, account and amount (money in positive, money out negative). `type` \
        is the category's kind: spending, income, transfer (moves between the person's own accounts, including credit \
        card payments) or excluded. Returns how many matched, money in and money out over all matches, the same per \
        type, and up to `limit` rows.
        - accounts: every account with its balance (amount owed for cards), available, credit limit, whether it counts \
        in net worth, and for cards the APR, last statement balance and date, minimum payment, due date and last \
        payment. Also other assets and net worth now.
        - recurring: active bills and subscriptions (usual amount, how often, last and next date), other recurring \
        income, paychecks (how often, usual amount, next expected), and recurring charges that stopped.
        - budgets: each month's budget as the Budget screen shows it: plan, spent, bills still due, free to spend \
        (plan minus spent minus bills still due), projected month total and status, and the same per category. \
        Optional `month` (YYYY-MM); without it, every month's totals and this month's categories.
        - investments: holdings (quantity, price, value, cost basis) and investment trades (optional from, to, limit).
        - balance_history: net worth, cash minus debt, investments and each account's balance on dates from `from` to \
        `to`, every `step` (day, week or month: month-ends plus both ends; default month).
        - categories: every category with its type and whether it counts in the budget.
        """,
        "input_schema": [
            "type": "object",
            "properties": [
                "what": ["type": "string", "enum": ["transactions", "accounts", "recurring", "budgets", "investments", "balance_history", "categories"]],
                "text": ["type": "string", "description": "transactions: words to find in the store, the bank's description or the category."],
                "category": ["type": "string", "description": "transactions: category name, or part of it."],
                "account": ["type": "string", "description": "transactions: account name or type (checking, savings, credit, ira, 401k), or part of it."],
                "type": ["type": "string", "enum": ["spending", "income", "transfer", "excluded"], "description": "transactions: only this type."],
                "from": ["type": "string", "description": "First date, YYYY-MM-DD, inclusive."],
                "to": ["type": "string", "description": "Last date, YYYY-MM-DD, inclusive."],
                "min_amount": ["type": "number", "description": "transactions: smallest amount in dollars, ignoring sign."],
                "max_amount": ["type": "number", "description": "transactions: largest amount in dollars, ignoring sign."],
                "direction": ["type": "string", "enum": ["in", "out"], "description": "transactions: only money in, or only money out."],
                "month": ["type": "string", "description": "budgets: YYYY-MM."],
                "step": ["type": "string", "enum": ["day", "week", "month"], "description": "balance_history: spacing of the dates."],
                "limit": ["type": "integer", "description": "Most rows to return, 1-300 (default 50). Totals always cover every match."],
            ],
            "required": ["what"],
            "additionalProperties": false,
        ],
    ]
}
