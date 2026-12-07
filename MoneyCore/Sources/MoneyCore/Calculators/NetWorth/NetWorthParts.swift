import Foundation

/// What today's net worth is made of: every counted account and manual asset, grouped under assets and debts,
/// plus money on its way between accounts. The lines always add up to `Insights.netWorthCents`.
public struct NetWorthParts: Sendable, Equatable {
    public struct Line: Sendable, Equatable, Identifiable {
        /// Account id, or the manual asset's snapshot id.
        public var id: String
        public var name: String
        /// Institution and last digits for accounts ("Harbor Bank ••6604"); "Added by you" for manual assets.
        public var detail: String
        /// As shown: an asset's value, or what's owed on a debt. Negative for an overdrawn account or a card in credit.
        public var cents: Cents
        /// Nil for manual assets.
        public var accountID: String?
    }

    public struct Group: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable, CaseIterable { case cash, savings, investments, otherAssets, cards, loans }
        public var kind: Kind
        public var lines: [Line]
        public var id: String { kind.rawValue }
        public var cents: Cents { lines.reduce(0) { $0 + $1.cents } }

        public var title: String {
            switch kind {
            case .cash: "Checking"
            case .savings: "Savings"
            case .investments: "Investments"
            case .otherAssets: "Other assets"
            case .cards: "Credit cards"
            case .loans: "Loans"
            }
        }
    }

    /// Non-empty groups, in a fixed order: checking, savings, investments, other assets.
    public var assets: [Group]
    /// Non-empty groups: credit cards, then loans.
    public var debts: [Group]
    /// Today's money in transit between counted accounts (see `TransferTransit`).
    public var inTransitCents: Cents

    public var assetsCents: Cents { assets.reduce(0) { $0 + $1.cents } }
    public var debtsCents: Cents { debts.reduce(0) { $0 + $1.cents } }
    public var totalCents: Cents { assetsCents - debtsCents + inTransitCents }

    public static func build(_ insights: Insights) -> NetWorthParts {
        let ledger = insights.ledger
        let institutions = Dictionary(ledger.items.map { ($0.id, $0.institutionName) }, uniquingKeysWith: { a, _ in a })
        var byKind: [Group.Kind: [Line]] = [:]

        for a in ledger.accounts where a.includeInNetWorth {
            let kind: Group.Kind
            switch a.kind {
            case .depository:
                kind = ["savings", "money market", "cd"].contains(a.subtype ?? "") ? .savings : .cash
            case .investment: kind = .investments
            case .credit: kind = .cards
            case .loan: kind = .loans
            case .other: kind = .otherAssets
            }
            var detail: [String] = []
            // Skip the bank's name when the account is already named after it ("Harbor Rewards" at Harbor Rewards).
            if let inst = institutions[a.itemID], !inst.isEmpty,
               a.name.range(of: inst, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
                detail.append(inst)
            }
            if let mask = a.mask, !mask.isEmpty { detail.append("••\(mask)") }
            if a.currentCents == nil { detail.append("no balance yet") }
            byKind[kind, default: []].append(Line(id: a.id, name: a.name, detail: detail.joined(separator: " "),
                                                  cents: a.currentCents ?? 0, accountID: a.id))
        }
        for m in ledger.manualAssets where m.includeInNetWorth {
            byKind[.otherAssets, default: []].append(Line(id: m.snapshotAccountID, name: m.name, detail: "Added by you",
                                                          cents: m.valueCents, accountID: nil))
        }

        func groups(_ kinds: [Group.Kind]) -> [Group] {
            kinds.compactMap { k in
                guard let lines = byKind[k], !lines.isEmpty else { return nil }
                return Group(kind: k, lines: lines.sorted { ($1.cents, $0.name) < ($0.cents, $1.name) })
            }
        }
        return NetWorthParts(assets: groups([.cash, .savings, .investments, .otherAssets]),
                             debts: groups([.cards, .loans]),
                             inTransitCents: insights.inTransitCents)
    }
}
