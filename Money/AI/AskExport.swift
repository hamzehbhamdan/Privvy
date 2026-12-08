import Foundation
import FoundationModels
import MoneyCore

/// A file Ask offers under an answer. Only the request is kept, in the chat and its history: the file itself is
/// made when the person saves or shares it, from the numbers as they are then.
struct AskExport: Sendable, Hashable, Codable, Identifiable {
    var id = UUID()
    var request: ExportRequest
    /// "Starbucks transactions".
    var title: String
}

extension AskData {
    /// Makes an export. The question read on its own decides what it names: tables, format, dates, accounts,
    /// amounts, money in or out. "Export those" takes what the question before it was about, read the same way, and
    /// keeps that answer's dates. The model's picks count only where nothing else says (a follow-up with no question
    /// before it to read), except its words, which name the purchases more cleanly than a sentence's leftovers.
    /// With no dates named, the file has all of them.
    ///
    /// The model is told counts and totals only, never a row: the rows go into the file, for the person.
    func export(what: String, format: String, words: String, category: String, account: String, investment: String,
                from: String, to: String, context ctx: AskContext) async -> AskResult {
        let ledger = insights.ledger
        let asked = ExportIntent.parse(ctx.question, ledger: ledger, today: today)
        let back = ExportIntent.refersBack(ctx.question) && !asked.namesSubject
        let before = back ? ctx.previous.map { ExportIntent.parse($0, ledger: ledger, today: today) } : nil
        let trustModel = back && before == nil
        var r = asked.request
        var phrase = asked.phrase

        if let b = before {
            if !asked.namedTables, b.namedTables { r.datasets = b.request.datasets }
            phrase = b.phrase
            r.categoryIDs = b.request.categoryIDs
            r.accountIDs = b.request.accountIDs
            r.investment = b.request.investment
            r.minCents = r.minCents ?? b.request.minCents
            r.maxCents = r.maxCents ?? b.request.maxCents
            if r.direction == .all { r.direction = b.request.direction }
            if r.range == nil { r.range = b.request.range }
        } else if trustModel {
            let picked = ExportIntent.parse(what, ledger: ledger, today: today)
            if !asked.namedTables, picked.namedTables { r.datasets = picked.request.datasets }
            if !category.isEmpty, case .category(let id) = SpendingSubject.resolve(category, categories: categories) {
                r.categoryIDs = [id]
            }
            let ids = ExportIntent.accounts(named: account, ledger: ledger)
            if !ids.isEmpty { r.accountIDs = ids }
        }
        r.format = asked.format ?? before?.format ?? ExportIntent.format(in: format) ?? .csv

        if let range = ctx.range {
            r.range = range
        } else if trustModel, var range = range(from, to) {
            if range.end > today { range = DayRange(min(range.start, today), today) }
            r.range = range
        }

        let modelWords = words.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !modelWords.isEmpty, phrase != nil || trustModel { phrase = modelWords }
        let fund = investment.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.investment.isEmpty, !fund.isEmpty, trustModel || ctx.question.localizedCaseInsensitiveContains(fund) {
            r.investment = fund
        }

        // A phrase like "coffee" is every coffee shop, chosen the same way a spending answer chooses them.
        var guess: String?
        var label: String?
        r.text = ""
        if let p = phrase, r.datasets.contains(where: \.usesMerchant) {
            let found = await merchants(for: p, written: written(p, question: ctx.previous.map { "\(ctx.question) \($0)" } ?? ctx.question), in: r.range)
            if found.merchants.isEmpty {
                r.text = p
            } else {
                let m = found.match
                let store = m.byName && !m.reviewed
                let name = store ? (found.merchants.first?.name ?? p) : p
                r.merchantKeys = Set(found.merchants.map(\.key))
                r.merchantLabel = name.prefix(1).uppercased() + name.dropFirst()
                label = name
                if !m.certain {
                    let names = found.merchants.map(\.name)
                    let shown = names.count > 3 ? Array(names.prefix(2)) + ["\(names.count - 2) more"] : names
                    guess = "Which places count as \(name) is my best guess: \(list(shown))."
                }
            }
        }

        let export = DataExport(insights: insights)
        let s = export.summary(r)
        let format = r.format == .excel ? "an Excel file" : r.datasets.count > 1 ? "a zip of CSV files" : "a CSV file"
        let when = r.datasets.contains(where: \.usesDates) ? (r.range.map { " " + $0.phrase(today: today) } ?? " from all your history") : ""
        let tables = r.datasets.map { d in count(s.counts[d] ?? 0, d.rowNoun) }

        // The filters, in words, so the answer says exactly what the file holds.
        var filters: [String] = []
        let picked = ledger.accounts.filter { r.accountIDs?.contains($0.id) ?? false }.map(\.name)
        if r.accountIDs != nil, r.datasets.contains(where: \.usesAccounts), !(picked.count == 1 && s.title.hasPrefix(picked[0])) {
            filters.append(picked.count <= 2 ? "on " + list(picked) : "on \(picked.count) accounts")
        }
        let cats = r.categoryIDs.map { insights.category($0).name }.sorted()
        if r.datasets.contains(where: \.usesMerchant), !cats.isEmpty { filters.append("in " + list(cats)) }
        if r.datasets.contains(.transactions) {
            if let amounts = r.amountsPhrase { filters.append(amounts) }
            if r.direction != .all, !s.title.hasPrefix(r.direction.title + " ") { filters.append("(\(r.direction.title.lowercased()) only)") }
        }
        let filtered = filters.map { " " + $0 }.joined()

        // "24 Starbucks transactions", "3 coffee transactions", "2 VTI holdings".
        var noun: (Int) -> String = { _ in "your data" }
        if r.datasets.count == 1, let d = r.datasets.first {
            let suffix = " " + d.title.lowercased()
            // A category reads as "transactions in Groceries", not "Groceries transactions".
            let fromTitle = s.title.hasSuffix(suffix) ? String(s.title.dropLast(suffix.count)) : nil
            let named = label ?? fromTitle.flatMap { cats.contains($0) ? nil : $0 == r.direction.title ? $0.lowercased() : $0 }
            noun = { n in (named.map { "\($0) " } ?? "") + (n == 1 ? d.rowNoun : d.rowNoun + "s") }
        }
        guard s.rowCount > 0 else {
            let none = r.datasets.count == 1 ? "any \(noun(2))" : "anything to export"
            let sentence = "I didn't find \(none)\(filtered)\(when), so there's no file."
            return AskResult(tool: "exportData", source: nil, detail: "Nothing matched, so no file was made. Answer: \(sentence)",
                             sentence: sentence, range: r.range)
        }
        let what = r.datasets.count == 1
            ? "\(s.rowCount.formatted()) \(noun(s.rowCount))"
            : "\(s.title == "All your data" ? "all your data" : "your data"): " + list(tables)
        var totals = ""
        if r.datasets.contains(.transactions) {
            let they = r.datasets.count > 1 ? "The transactions" : "They"
            switch (s.moneyOutCents > 0, s.moneyInCents > 0) {
            case (true, true): totals = " \(they) come to \(money(s.moneyOutCents)) out and \(money(s.moneyInCents)) in."
            case (true, false): totals = " \(they) come to \(money(s.moneyOutCents))."
            case (false, true): totals = " \(they) come to \(money(s.moneyInCents))."
            default: break
            }
        }
        let sentence = "Here's \(format) of \(what)\(filtered)\(when).\(totals)" + (guess.map { " " + $0 } ?? "")
            + " Download it below."
        return AskResult(
            tool: "exportData", source: nil,
            detail: "Made \(format): \(list(tables))\(r.range.map { " (\($0.start.iso) to \($0.end.iso))" } ?? "").\(totals) "
                + "The person saves or shares it from the answer. Answer: \(sentence)",
            sentence: sentence, range: r.range, export: AskExport(request: r, title: s.title))
    }

    /// "12 transactions, 3 accounts and 2 holdings".
    private func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    /// The phrase as the person wrote it, so "Starbucks" reads as a store and "coffee" as a kind of purchase.
    private func written(_ phrase: String, question: String) -> String {
        guard let r = question.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) else { return phrase }
        return String(question[r])
    }
}

extension ExportRequest {
    /// "over $50.00", "under $20.00", "from $5.00 to $10.00": the amount filter as the person said it.
    var amountsPhrase: String? {
        switch (minCents, maxCents) {
        case let (lo?, hi?): return "from \(Fmt.money(lo)) to \(Fmt.money(hi))"
        case let (lo?, nil): return lo % 100 == 1 ? "over \(Fmt.money(lo - 1))" : "of \(Fmt.money(lo)) or more"
        case let (nil, hi?): return hi % 100 == 99 ? "under \(Fmt.money(hi + 1))" : "of up to \(Fmt.money(hi))"
        default: return nil
        }
    }
}

extension AskFallback {
    /// An export worked out without a model, from the question (and, for "export those", the one before it).
    static func export(_ question: String, data: AskData, range: DayRange?, previous: String?) async -> AskResult {
        await data.export(what: "", format: "", words: "", category: "", account: "", investment: "", from: "", to: "",
                          context: AskContext(question: question, range: range, previous: previous))
    }
}

struct ExportTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "exportData"
    let description = "Makes a CSV or Excel file of the user's transactions, accounts, holdings, investment activity, net worth or bills, filtered by words, category, account, investment and dates. The app shows the file for them to save or share."

    @Generable
    struct Arguments {
        @Guide(description: "What to export: transactions, accounts, holdings, investment activity, net worth, bills, or everything")
        var what: String
        @Guide(description: "csv or excel")
        var format: String
        @Guide(description: "Store or purchase words, lowercase; empty for none")
        var words: String
        @Guide(description: "Category name; empty for any")
        var category: String
        @Guide(description: "Account name, last 4 digits or kind like checking or credit card; empty for all accounts")
        var account: String
        @Guide(description: "Ticker or fund name; empty for none")
        var investment: String
        @Guide(description: "First day, yyyy-mm-dd; empty unless the user named dates")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd; empty unless the user named dates")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = await data.export(what: a.what, format: a.format, words: a.words, category: a.category, account: a.account,
                                  investment: a.investment, from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}
