import Foundation

/// Reads an export request from a sentence, without a model: "export my Starbucks transactions from last month as a
/// CSV", "download my Granite Card spending over $50 to Excel", "spreadsheet of my VTI trades", "export everything".
/// Ask uses it when no model is available, or when the model didn't make the file it was asked for.
public enum ExportIntent {
    /// Whether the sentence asks for a file.
    public static func wants(_ question: String) -> Bool {
        let s = " " + normalized(question) + " "
        return s.range(of: #"\b(export|exporting|exported|csv|csvs|excel|xlsx|spreadsheet|spreadsheets|workbook)\b"#,
                       options: .regularExpression) != nil
            || s.range(of: #"\bdownload\b.*\b(transactions|data|holdings|accounts|history|trades|everything)\b"#,
                       options: .regularExpression) != nil
            || s.range(of: #"\b(as|to|into|in) an? (file|sheet)\b"#, options: .regularExpression) != nil
    }

    public struct Parsed: Sendable, Equatable {
        public var request: ExportRequest
        /// Words naming what the purchases were ("coffee", "starbucks"), still in `request.text`. Ask turns them into
        /// the places they cover, the same way it does for a spending question.
        public var phrase: String?
        /// True when the sentence named the tables; false when it got transactions because it named none.
        public var namedTables = false
        /// The format the sentence named, if any.
        public var format: ExportRequest.Format?

        /// Whether the sentence said what to export beyond the tables: words, a category, accounts or an investment.
        public var namesSubject: Bool {
            phrase != nil || !request.categoryIDs.isEmpty || request.accountIDs != nil || !request.investment.isEmpty
        }
    }

    /// The format a sentence names: Excel for "excel", "xlsx", "spreadsheet" and the like, CSV for "csv".
    public static func format(in text: String) -> ExportRequest.Format? {
        let s = " " + normalized(text) + " "
        if s.range(of: #"\b(excel|xlsx|spreadsheet|spreadsheets|workbook|numbers app)\b"#, options: .regularExpression) != nil { return .excel }
        if s.range(of: #"\bcsvs?\b"#, options: .regularExpression) != nil { return .csv }
        return nil
    }

    /// "Can I get that as a spreadsheet?", "export those": a request for a file that points back at the answer before
    /// it instead of saying what to put in it.
    public static func refersBack(_ question: String) -> Bool {
        let words = Set(normalized(question).split(separator: " ").map(String.init))
        return !words.isDisjoint(with: ["that", "those", "these", "them", "it", "same", "above"])
    }

    /// Accounts a few words name: "Granite Card", "4821", "checking", "credit cards". Empty when they name none.
    public static func accounts(named words: String, ledger: Ledger) -> Set<String> {
        var s = " " + normalized(words) + " "
        return matchedAccounts(in: &s, ledger: ledger)
    }

    public static func parse(_ question: String, ledger: Ledger, today: DayKey) -> Parsed {
        var s = " " + normalized(question) + " "
        var r = ExportRequest()

        // Format.
        let format = format(in: question)
        r.format = format ?? .csv

        // Which tables. Two-word names first, so "investment transactions" isn't plain transactions.
        var datasets: [ExportRequest.Dataset] = []
        func found(_ pattern: String, _ d: ExportRequest.Dataset) {
            if take(pattern, in: &s), !datasets.contains(d) { datasets.append(d) }
        }
        // "All my accounts" means no account filter, not the Accounts table.
        take(#"\b(all|every|each)( of)?( my| the)? accounts\b"#, in: &s)
        if take(#"\b(everything|all (of )?(my|the) (data|info|information|finances|money)|all data|full export|whole thing)\b"#, in: &s) {
            datasets = ExportRequest.Dataset.allCases
        } else {
            found(#"\b(investment|brokerage|stock) (transactions|activity|history)\b|\b(trades|trading|dividends|buys and sells)\b"#, .investmentActivity)
            found(#"\bnet ?worth( history)?\b"#, .netWorth)
            found(#"\b(holdings|positions|portfolio|investments|stocks|funds|shares)\b"#, .holdings)
            found(#"\b(bills|subscriptions|recurring( charges| payments)?|income streams)\b"#, .recurring)
            found(#"\b(accounts|balances)\b"#, .accounts)
            found(#"\b(transactions|transaction history|purchases|charges|payments|activity)\b"#, .transactions)
        }

        // Accounts: by name, institution or last four digits, else by kind ("checking", "credit cards").
        let accounts = matchedAccounts(in: &s, ledger: ledger)
        if !accounts.isEmpty { r.accountIDs = accounts }

        // An investment, by ticker or name, for holdings and trades.
        let original = " " + question + " "
        for sec in ledger.securities {
            if let t = sec.ticker, t.count >= 2, mentions(ticker: t, in: original, investments: datasets.contains(where: \.usesInvestment)) {
                r.investment = t
                take(#"\b\#(NSRegularExpression.escapedPattern(for: t.lowercased()))\b"#, in: &s)
                break
            }
            let name = normalized(sec.name)
            if name.count >= 4, s.contains(" \(name) ") {
                r.investment = sec.name
                s = s.replacingOccurrences(of: " \(name) ", with: " ")
                break
            }
        }
        if !r.investment.isEmpty, datasets.isEmpty { datasets = [.holdings] }

        // Words that only ask for the file.
        take(#"\b(export|exporting|exported|download|downloading|csvs?|excel|xlsx|spreadsheets?|workbook|numbers app|files?|sheets?|data|format|formatted|copy)\b"#, in: &s)

        // The rest reads like a search: amounts, dates, money in or out, categories, and what's left.
        let q = QueryParser.parse(s, today: today, categories: ledger.categories)
        r.range = q.period?.range(today: today)
        r.minCents = q.minCents
        r.maxCents = q.maxCents
        switch q.direction {
        case .spending: r.direction = .spending
        case .income: r.direction = .income
        case .refunds: r.direction = .moneyIn
        default: r.direction = .all
        }
        r.categoryIDs = Set(q.categoryIDs)
        let words = MerchantMatch.words(q.text).filter { !SpendingSubject.filler.contains($0) && !extra.contains($0) }
        let phrase = words.joined(separator: " ")
        if !phrase.isEmpty { r.text = phrase }

        let named = !datasets.isEmpty
        if datasets.isEmpty { datasets = [.transactions] }
        r.datasets = datasets
        return Parsed(request: r, phrase: phrase.isEmpty ? nil : phrase, namedTables: named, format: format)
    }

    /// Words a request for a file uses that never name what's in it.
    static let extra: Set<String> = [
        "make", "create", "give", "get", "send", "save", "put", "build", "generate", "pull", "me", "into", "as", "to",
        "a", "an", "the", "my", "of", "all", "with", "every", "list", "dump", "file", "please", "for", "from", "in",
        "csv", "excel", "history", "table", "report", "info", "information", "everything", "entire", "whole", "full",
        "just", "only", "include", "including", "them", "those", "these", "that", "this", "its", "one",
    ]

    // MARK: Accounts

    static func matchedAccounts(in s: inout String, ledger: Ledger) -> Set<String> {
        var ids = Set<String>()
        // Last four digits: "ending in 4821", "••4821", "x4821", or the digits alone.
        for a in ledger.accounts {
            guard let mask = a.mask, mask.count >= 3 else { continue }
            if take(#"(?:ending (?:in|with) |[*•x#]+)?(?<![\d$.,])\#(NSRegularExpression.escapedPattern(for: mask))\b"#, in: &s) {
                ids.insert(a.id)
            }
        }
        // Names and institutions, longest first, so "Harbor Rewards" wins over "Harbor".
        var names: [(String, Set<String>)] = ledger.accounts.map { (normalized($0.name), [$0.id]) }
        for item in ledger.items {
            names.append((normalized(item.institutionName), Set(ledger.accounts.filter { $0.itemID == item.id }.map(\.id))))
        }
        for (name, accountIDs) in names.sorted(by: { $0.0.count > $1.0.count }) where name.count >= 3 && !accountIDs.isEmpty {
            let pattern = #"\b\#(NSRegularExpression.escapedPattern(for: name))( account| card)?\b"#
            if take(pattern, in: &s) { ids.formUnion(accountIDs) }
        }
        guard ids.isEmpty else { return ids }
        // Kinds, when no account was named.
        func kind(_ pattern: String, _ match: (Account) -> Bool) {
            if take(pattern, in: &s) { ids.formUnion(ledger.accounts.filter(match).map(\.id)) }
        }
        kind(#"\bchecking( accounts?)?\b"#) { $0.kind == .depository && $0.subtype != "savings" }
        kind(#"\bsavings( accounts?)?\b"#) { $0.kind == .depository && $0.subtype == "savings" }
        kind(#"\b(credit cards?|cards?)\b"#) { $0.kind == .credit }
        kind(#"\b(loans?|mortgages?)\b"#) { $0.kind == .loan }
        kind(#"\b(brokerage|retirement|401 ?k|ira|roth)( accounts?)?\b"#) { $0.kind == .investment }
        return ids
    }

    /// A ticker as a word of its own: always when written in capitals ("VTI"), and in lower case only when the
    /// question is about investments and the ticker isn't an everyday word ("all", "on").
    static func mentions(ticker t: String, in question: String, investments: Bool) -> Bool {
        let pattern = #"(?<![A-Za-z0-9])\#(NSRegularExpression.escapedPattern(for: t))(?![A-Za-z0-9])"#
        if question.range(of: pattern, options: .regularExpression) != nil { return true }
        let word = t.lowercased()
        guard investments, !QueryParser.stopwords.contains(word), !SpendingSubject.filler.contains(word), !extra.contains(word)
        else { return false }
        return question.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Text

    static func normalized(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: #"[^a-z0-9$.,'&\-•*#\s]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Removes every match of `pattern` from `s`; true when there was one.
    @discardableResult
    static func take(_ pattern: String, in s: inout String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        let range = NSRange(s.startIndex..., in: s)
        guard re.firstMatch(in: s, range: range) != nil else { return false }
        s = re.stringByReplacingMatches(in: s, range: range, withTemplate: " ")
        return true
    }
}
