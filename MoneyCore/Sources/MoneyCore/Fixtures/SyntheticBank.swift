import Foundation

/// SplitMix64: tiny, fast, and identical on every platform, so synthetic data is stable.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func cents(_ range: ClosedRange<Int>) -> Int64 { Int64(int(range)) }

    mutating func chance(_ probability: Double) -> Bool {
        Double(next() >> 11) / Double(1 << 53) < probability
    }

    mutating func pick<T>(_ options: [T]) -> T { options[int(0...(options.count - 1))] }
}

/// A fully synthetic, deterministic bank world: invented institutions and merchants, about 14 months of
/// activity ending on `today`. Used by tests and by the app's Demo mode through `MockPlaidAPI`.
/// Nothing here resembles a real person or account.
public struct SyntheticBank: Sendable, Equatable {
    public struct Institution: Sendable, Hashable {
        public let id: String
        public let name: String
        public let itemID: String
        public let accountIDs: [String]
    }

    public enum AccountIDs {
        public static let checking = "acc_checking"
        public static let savings = "acc_savings"
        public static let graniteCard = "acc_granite"
        public static let harborCard = "acc_harbor"
        public static let retirement401k = "acc_401k"
        public static let ira = "acc_ira"
    }

    public enum InstitutionIDs {
        public static let lakeshore = "ins_lakeshore"
        public static let granite = "ins_granite"
        public static let harbor = "ins_harbor"
        public static let summit = "ins_summit"
        public static let northpoint = "ins_northpoint"
    }

    /// The made-up banks, in the order the demo links them.
    public static let allInstitutions = [
        Institution(id: InstitutionIDs.lakeshore, name: "Lakeshore Bank", itemID: "item_lakeshore",
                    accountIDs: [AccountIDs.checking, AccountIDs.savings]),
        Institution(id: InstitutionIDs.granite, name: "Granite Card", itemID: "item_granite", accountIDs: [AccountIDs.graniteCard]),
        Institution(id: InstitutionIDs.harbor, name: "Harbor Rewards", itemID: "item_harbor", accountIDs: [AccountIDs.harborCard]),
        Institution(id: InstitutionIDs.summit, name: "Summit 401(k)", itemID: "item_summit",
                    accountIDs: [AccountIDs.retirement401k]),
        Institution(id: InstitutionIDs.northpoint, name: "Northpoint IRA", itemID: "item_northpoint", accountIDs: [AccountIDs.ira]),
    ]

    public static let defaultSeed: UInt64 = 0x4D6F_6E65_79

    public let today: DayKey
    public let seed: UInt64
    public let institutions: [Institution]
    public let accounts: [PlaidAccount]
    /// Per institution, oldest first. The mock pages through these in order.
    public let transactionsByInstitution: [String: [PlaidTransaction]]
    public let outflowStreams: [PlaidRecurringStream]
    public let inflowStreams: [PlaidRecurringStream]
    public let creditLiabilities: [PlaidCreditLiability]
    public let securities: [PlaidSecurity]
    public let holdings: [PlaidHolding]
    public let investmentTransactions: [PlaidInvestmentTransaction]

    public static func generate(today: DayKey, seed: UInt64 = SyntheticBank.defaultSeed) -> SyntheticBank {
        SyntheticBankBuilder(today: today, seed: seed).build()
    }

    public func institution(id: String) -> Institution? { institutions.first { $0.id == id } }

    public func institution(forAccount accountID: String) -> Institution? {
        institutions.first { $0.accountIDs.contains(accountID) }
    }

    public func accounts(for institutionID: String) -> [PlaidAccount] {
        guard let ins = institution(id: institutionID) else { return [] }
        return accounts.filter { ins.accountIDs.contains($0.accountId) }
    }

    /// Every transaction across institutions, oldest first.
    public var allTransactions: [PlaidTransaction] {
        transactionsByInstitution.values.flatMap { $0 }.sorted { ($0.date, $0.transactionId) < ($1.date, $1.transactionId) }
    }
}
