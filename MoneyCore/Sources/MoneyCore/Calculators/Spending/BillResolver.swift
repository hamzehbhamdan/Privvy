import Foundation

/// Turns raw recurring streams (Plaid's, or the local fallback) into the bills and income the app shows.
///
/// Every decision comes from the stream's own charges: the rows Plaid listed in `transaction_ids` (or the local
/// detector grouped), plus later rows from the same account with the same merchant and a similar amount.
/// - Name: what those charges are called in the transaction list, never a blank or a bare "Pro".
/// - Kind: money moving between the user's own accounts, and card payments the app already shows as due, are not bills.
/// - Schedule: due days come from when it actually charged; a stream that missed its due day by more than half a
///   period has stopped and isn't shown.
public enum BillResolver {
    public struct Resolved: Sendable {
        /// Active outflows: bills and subscriptions.
        public var bills: [RecurringStream]
        /// Active inflows other than paychecks the payroll schedule already shows and transfers.
        public var income: [RecurringStream]
    }

    public static func resolve(_ streams: [RecurringStream], transactions: [Transaction], categories: [Category],
                               today: DayKey, hasPayroll: Bool = false) -> Resolved {
        let kinds = Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        let names = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let byID = Dictionary(transactions.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.pending ? b : a })
        var byAccountKey: [String: [Transaction]] = [:]
        for t in transactions { byAccountKey[t.accountID + "|" + MerchantNormalizer.normalize(t), default: []].append(t) }

        var bills: [RecurringStream] = []
        var income: [RecurringStream] = []
        for s in streams {
            let charges = self.charges(of: s, byID: byID, byAccountKey: byAccountKey)
            let category = category(of: s, charges: charges)
            let kind = category.flatMap { kinds[$0] }
            if kind == .excluded { continue }
            if kind == .transfer {
                // Peer payments (rent paid to a person) are real bills. A card payment that never landed in a linked
                // card pays a card the app can't see, so it's a bill too. Everything else just moves money around.
                let peer = charges.contains { TransferKeywords.isPeerPayment($0) }
                    || TransferKeywords.isPeerPayment(text: (s.detail ?? "") + " " + s.merchant)
                let unlinkedCard = category == .cardPayment && s.direction == .outflow
                    && !charges.isEmpty && charges.allSatisfy { $0.transferPairID == nil }
                if !peer && !unlinkedCard { continue }
            }
            if s.direction == .inflow && hasPayroll && category == .salary { continue }

            var r = s
            r.categoryID = category
            r.merchant = name(of: s, charges: charges, categoryName: category.flatMap { names[$0] })
            if category == .cardPayment, !r.merchant.localizedCaseInsensitiveContains("payment") { r.merchant += " payment" }
            schedule(&r, charges: charges, today: today)
            if r.direction == .outflow, !r.amountVaries, KnownSubscriptions.matches(r.merchant) { r.isSubscription = true }
            guard r.isActive else { continue }
            if r.direction == .outflow { bills.append(r) } else { income.append(r) }
        }
        let byName: (RecurringStream, RecurringStream) -> Bool = {
            ($0.merchant.localizedLowercase, $0.id) < ($1.merchant.localizedLowercase, $1.id)
        }
        return Resolved(bills: dedupe(bills).sorted(by: byName), income: dedupe(income).sorted(by: byName))
    }

    // MARK: Charges

    /// Rows listed for the stream, plus same-account rows with the same merchant within the amount band
    /// (charges that posted after Plaid last grouped the stream). Oldest first, no pending duplicates.
    static func charges(of s: RecurringStream, byID: [String: Transaction],
                        byAccountKey: [String: [Transaction]]) -> [Transaction] {
        let outflow = s.direction == .outflow
        func rightWay(_ t: Transaction) -> Bool { outflow ? t.amountCents > 0 : t.amountCents < 0 }
        var found: [String: Transaction] = [:]
        for id in s.transactionIDs { if let t = byID[id], rightWay(t) { found[t.id] = t } }

        var keys = Set(found.values.map { MerchantNormalizer.normalize($0) })
        for text in [s.merchant, s.detail ?? ""] where !BillName.isWeak(text) { keys.insert(MerchantNormalizer.normalize(text)) }
        keys.remove("")
        let typical = s.typicalCents
        let band = max(Cents(500), Int64(Double(typical) * (s.amountVaries ? 0.6 : 0.25)))
        let accounts = s.accountID.map { [$0] } ?? Array(Set(found.values.map(\.accountID)))
        for account in accounts {
            for key in keys {
                for t in byAccountKey[account + "|" + key] ?? [] where rightWay(t) && found[t.id] == nil {
                    if typical == 0 || abs(abs(t.amountCents) - typical) <= band { found[t.id] = t }
                }
            }
        }
        // A pending row and the posted row that replaced it are one charge.
        let replaced = Set(found.values.compactMap { $0.pending ? nil : $0.pendingTransactionID })
        return found.values.filter { !replaced.contains($0.id) }.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
    }

    /// The category most of its charges are filed under (the user's choice first), else Plaid's category for the stream.
    static func category(of s: RecurringStream, charges: [Transaction]) -> CategoryID? {
        var votes: [CategoryID: Int] = [:]
        for t in charges { if let c = t.userCategoryID ?? t.categoryID { votes[c, default: 0] += 1 } }
        if let best = votes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key { return best }
        if s.pfcPrimary != nil || s.pfcDetailed != nil {
            return CategoryMap.category(detailed: s.pfcDetailed, primary: s.pfcPrimary)
        }
        return s.categoryID
    }

    // MARK: Name

    static func name(of s: RecurringStream, charges: [Transaction], categoryName: String?) -> String {
        let recent = charges.suffix(6).reversed()
        var candidates: [String] = []
        // What the charges are called in the transaction list, most common first.
        var counts: [String: Int] = [:]
        for t in recent { if let m = t.merchantName, !BillName.isWeak(m) { counts[m, default: 0] += 1 } }
        candidates += counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        candidates.append(s.merchant)
        candidates += recent.map { BillName.clean($0.name) }
        candidates.append(BillName.clean(s.detail ?? ""))
        guard var best = candidates.first(where: { !BillName.isWeak($0) }) else {
            return categoryName ?? (s.direction == .outflow ? "Recurring charge" : "Recurring deposit")
        }
        // "Pro" on its own says nothing, but it does name the plan: "Acme Editor Pro".
        let tiers = ([s.merchant] + recent.compactMap(\.merchantName)).filter { BillName.isPlanName($0) }
        if let tier = tiers.first, !best.localizedCaseInsensitiveContains(tier) { best += " " + tier.trimmingCharacters(in: .whitespaces) }
        return best
    }

    // MARK: Schedule

    /// Days either side of a due day that still count as that charge.
    public static func window(_ c: Cadence) -> Int {
        switch c {
        case .weekly, .biweekly, .semimonthly: 3
        default: 7
        }
    }

    /// Days after the due day before an unpaid charge counts as late.
    public static func grace(_ c: Cadence) -> Int {
        c == .weekly ? 2 : 5
    }

    static func schedule(_ r: inout RecurringStream, charges: [Transaction], today: DayKey) {
        let posted = charges.filter { !$0.pending }
        if let first = charges.first?.day { r.firstDay = min(r.firstDay ?? first, first) }
        let lastCharge = max(r.lastDay, charges.last?.day ?? r.lastDay)
        r.lastDay = lastCharge
        if !posted.isEmpty {
            r.transactionIDs = charges.map(\.id)
            let recent = posted.suffix(6).map { abs($0.amountCents) }
            let typical = RecurringDetector.median(recent)
            if typical > 0 {
                r.typicalCents = typical
                let spread = (recent.max() ?? 0) - (recent.min() ?? 0)
                r.amountVaries = Double(spread) > Double(typical) * 0.1
            }
        }
        r.daysOfMonth = daysOfMonth(r, charges: posted)
        guard r.cadence != .unknown else { r.nextDay = nil; return }
        let next = nextDue(after: lastCharge, r)
        r.nextDay = next
        // Two due days in a row missed (or 45 days late): canceled, or moved to a card or bank that isn't linked.
        let following = nextDue(after: next, r)
        if today > following.adding(days: grace(r.cadence)) || today.days(since: next) > 45 { r.isActive = false }
    }

    /// Due days of the month from the latest charges: the most common day (latest wins ties), or for twice a
    /// month the most common day of each alternate charge.
    static func daysOfMonth(_ r: RecurringStream, charges: [Transaction]) -> [Int] {
        let latest = Array(charges.suffix(6))
        func mode(_ days: [Int]) -> Int? {
            var count: [Int: Int] = [:]
            for d in days { count[d, default: 0] += 1 }
            let top = count.values.max() ?? 0
            return days.reversed().first { count[$0] == top }
        }
        let fallback = (r.nextDay ?? r.lastDay).day
        switch r.cadence {
        case .semimonthly:
            let doms = latest.map(\.day.day)
            let a = mode(stride(from: doms.count - 1, through: 0, by: -2).map { doms[$0] })
            let b = mode(stride(from: doms.count - 2, through: 0, by: -2).map { doms[$0] })
            switch (a, b) {
            case let (a?, b?) where abs(a - b) >= 10: return [min(a, b), max(a, b)]
            case let (a?, _): return [a, a <= 15 ? a + 15 : a - 15].sorted()
            default: return [fallback, fallback <= 15 ? fallback + 15 : fallback - 15].sorted()
            }
        case .monthly, .quarterly, .yearly:
            return [mode(latest.map(\.day.day)) ?? fallback]
        default:
            return []
        }
    }

    /// The first due day after the one `last` paid.
    static func nextDue(after last: DayKey, _ r: RecurringStream) -> DayKey {
        let w = window(r.cadence)
        switch r.cadence {
        case .weekly, .biweekly, .unknown:
            return last.adding(days: r.cadence.approxDays)
        default:
            var m = last.monthKey.adding(months: -1)
            for _ in 0..<30 {
                for d in RecurringSchedule.expectedDays(of: r, in: m) where d > last.adding(days: w) { return d }
                m = m.adding(months: 1)
            }
            return last.adding(days: r.cadence.approxDays)
        }
    }

    // MARK: Duplicates

    /// The same bill seen twice (two Plaid streams, or the same charge on two accounts): same name, cadence and
    /// amount within 2%. The one charged most recently stays, with both sets of charges.
    static func dedupe(_ streams: [RecurringStream]) -> [RecurringStream] {
        var out: [RecurringStream] = []
        for s in streams.sorted(by: { ($0.lastDay, $0.id) > ($1.lastDay, $1.id) }) {
            if let i = out.firstIndex(where: {
                $0.merchant.localizedCaseInsensitiveCompare(s.merchant) == .orderedSame && $0.cadence == s.cadence
                    && abs($0.typicalCents - s.typicalCents) * 50 <= max($0.typicalCents, s.typicalCents)
            }) {
                out[i].transactionIDs += s.transactionIDs.filter { !out[i].transactionIDs.contains($0) }
                continue
            }
            out.append(s)
        }
        return out
    }
}

/// Readable names from bank wording.
public enum BillName {
    /// Words that name a plan or a kind of charge rather than who charged it.
    static let planWords: Set<String> = ["pro", "plus", "premium", "premier", "basic", "standard", "max", "ultra",
                                         "team", "family", "individual", "starter", "business", "personal"]
    static let genericWords: Set<String> = ["subscription", "membership", "monthly", "annual", "yearly", "payment",
                                            "bill", "autopay", "recurring", "purchase", "debit", "ach", "online",
                                            "transfer", "service", "services", "charge", "fee", "renewal", "plan",
                                            "pos", "card", "withdrawal", "deposit", "unknown"]

    /// Blank, a single plan or generic word ("Pro", "Payment"), or too short to mean anything.
    public static func isWeak(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2 else { return true }
        let words = t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { planWords.contains($0) || genericWords.contains($0) || $0.allSatisfy(\.isNumber) }
    }

    /// True for a lone plan word such as "Pro" or "Plus".
    static func isPlanName(_ s: String) -> Bool {
        let w = s.trimmingCharacters(in: .whitespaces).lowercased()
        return planWords.contains(w)
    }

    /// Bank wording made readable: the company out of ACH lines ("ORIG CO NAME:LAKESHORE ELECTRIC ..." → "Lakeshore Electric",
    /// "CITY OF SPRINGFIELD DES:UTILITY ID:..." → "City Of Springfield"), "Zelle payment to Jane Doe" kept as "Zelle to Jane Doe",
    /// card-processor prefixes, store numbers and places dropped, all-caps turned to title case.
    public static func clean(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        let patterns = [
            #"(?i)orig co name:\s*(.+?)\s+(?:orig id|desc date|co entry|sec:|$)"#,
            #"(?i)^(.+?)\s+des:"#,
            #"(?i)^(.+?)\s+(?:ppd|ccd|web|tel)\s+id:"#,
            #"(?i)^(.+?)\s+(?:id|indn|co id):"#,
        ]
        for p in patterns {
            if let r = s.range(of: p, options: .regularExpression),
               let g = try? NSRegularExpression(pattern: p).firstMatch(in: s, range: NSRange(r, in: s)),
               let gr = Range(g.range(at: 1), in: s) {
                // A company name from an ACH line, not a store: no place or store number to strip.
                var words = titled(String(s[gr]).trimmingCharacters(in: .whitespaces)).split(separator: " ").map(String.init)
                while words.count > 1, let last = words.last?.lowercased(), fillerWords.contains(last) { words.removeLast() }
                return words.joined(separator: " ")
            }
        }
        if let r = s.range(of: #"(?i)^(zelle|venmo|cash app|paypal)\s+(?:payment\s+)?(to|from)\s+"#, options: .regularExpression) {
            let head = s[r].lowercased()
            let service = ["zelle": "Zelle", "venmo": "Venmo", "cash app": "Cash App", "paypal": "PayPal"]
                .first { head.hasPrefix($0.key) }?.value ?? "Zelle"
            let dir = head.contains(" from ") ? "from" : "to"
            var who = String(s[r.upperBound...])
            who = who.replacingOccurrences(of: #"(?i)\s+(conf(irmation)?|ref|id|jpm|bac|wfct)\b.*$"#, with: "", options: .regularExpression)
            who = who.replacingOccurrences(of: #"(\s+\S*\d\S*)+$"#, with: "", options: .regularExpression)
            let person = titled(who.trimmingCharacters(in: .whitespaces))
            return person.isEmpty ? service : "\(service) \(dir) \(person)"
        }
        // Processor prefixes, ids after a star, store numbers, trailing places and numbers go; the words left
        // keep the bank's own spelling.
        let normalized = MerchantNormalizer.normalize(s)
        let original = s.split { $0 == " " || $0 == "*" }.map(String.init)
        let letters = s.filter(\.isLetter)
        let shouting = letters == letters.uppercased() || letters == letters.lowercased()
        var next = 0
        var words: [String] = []
        for token in normalized.split(separator: " ").map(String.init) {
            let found = original[next...].firstIndex { $0.lowercased().filter { $0.isLetter || $0.isNumber } == token }
            if let i = found, !shouting {
                words.append(original[i].trimmingCharacters(in: .punctuationCharacters)); next = i + 1
            } else {
                if let i = found { next = i + 1 }
                words.append(token.prefix(1).uppercased() + token.dropFirst())
            }
        }
        // "Acmeai Subscription" → "Acmeai"; a name that's only filler keeps its words.
        while words.count > 1, let last = words.last?.lowercased(), fillerWords.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    /// Trailing words that say how it was paid, not who was paid.
    static let fillerWords: Set<String> = ["subscription", "subscr", "membership", "payment", "pmt", "pymt", "epay",
                                           "epayment", "autopay", "auto", "recurring", "purchase", "debit", "ach",
                                           "web", "ppd", "online", "bill", "billpay", "pay", "monthly", "renewal"]

    /// Title case for all-caps or all-lowercase text; mixed case (a real brand spelling) is kept.
    static func titled(_ s: String) -> String {
        let letters = s.filter(\.isLetter)
        guard letters == letters.uppercased() || letters == letters.lowercased() else { return s }
        return s.split(separator: " ").map { w -> String in
            let lower = w.lowercased()
            if lower.contains(where: \.isNumber) { return String(w) }
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }.joined(separator: " ")
    }
}
