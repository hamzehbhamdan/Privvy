// What the CLI may show: the last four digits of an account and the text the person (or their bank) typed, nothing
// that unlocks an account or the Plaid link.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI privacy")
struct CLIPrivacyTests {
    typealias Planted = DeviceSyncPrivacyTests.Planted
    typealias Needle = DeviceSyncPrivacyTests.Needle

    /// The person's own note on a transaction: shown in `tx` on purpose, and nowhere else.
    static let note = Needle("note", Planted.note)

    /// A ledger whose free-text fields carry the planted values. The account's `officialName` holds the full account
    /// number and the routing number: no payload may ever carry it. A recurring bill, due within the week so the
    /// summary lists it too, carries them in its id, its raw bank description and its transaction ids, and the sync
    /// cursor in its merchant name.
    static func plantedInsights() -> Insights {
        let items = [Item(id: "i1", institutionName: Planted.clientID)]
        let accounts = [
            Account(id: "chk", itemID: "i1", name: "Checking \(Planted.plaidSecret)",
                    officialName: "Acct \(Planted.fullAccountNumber) routing \(Planted.routingNumber)",
                    mask: Planted.mask, kind: .depository, currentCents: 500_000),
            Account(id: "inv", itemID: "i1", name: "Brokerage \(Planted.plaidSecret)", officialName: "Full \(Planted.fullAccountNumber)",
                    mask: "3456", kind: .investment, currentCents: 900_000),
        ]
        var tx = CLIQueriesTests.txn("p1", DayKey(2026, 12, 3), 4_200, name: "Card \(Planted.accessToken)",
                                     merchant: "Corner \(Planted.cursor)", category: .groceries, note: Planted.note)
        tx.pending = false
        let prior = CLIQueriesTests.txn("p0", DayKey(2026, 11, 3), 1_000, name: "Card \(Planted.accessToken)",
                                        merchant: "Corner \(Planted.cursor)", category: .groceries)
        let bill = RecurringStream(
            id: "stream-\(Planted.accessToken)", accountID: "chk", merchant: "Streamly \(Planted.cursor)",
            cadence: .monthly, typicalCents: 1_599, lastDay: DayKey(2026, 11, 9), nextDay: DayKey(2026, 12, 9),
            categoryID: .entertainment, isSubscription: true, source: .plaid,
            transactionIDs: [Planted.accessToken, Planted.clientID],
            detail: "ACH \(Planted.fullAccountNumber) routing \(Planted.routingNumber) \(Planted.plaidSecret)")
        let ledger = Ledger(items: items, accounts: accounts, transactions: [tx, prior], recurring: [bill],
                            securities: [Security(id: "s1", ticker: "VTI", name: "Total Market Fund")],
                            holdings: [Holding(accountID: "inv", securityID: "s1", quantity: 3, price: 300, valueCents: 90_000,
                                               costBasisCents: 80_000)],
                            budgets: [BudgetPlan(month: MonthKey(year: 2026, month: 12), lines: [.groceries: 30_000],
                                                 createdBy: .user)])
        let days = [NetWorthDay(day: DayKey(2026, 11, 1), totalCents: 1_000_000, cashCents: 100_000, investmentsCents: 900_000,
                                investmentsSource: .reading, investmentsGrowth: 1.0),
                    NetWorthDay(day: CLIQueriesTests.today, totalCents: 1_400_000, cashCents: 500_000,
                                investmentsCents: 900_000, investmentsSource: .reading, investmentsGrowth: 1.02)]
        return Insights(ledger: ledger, netWorthDays: days, today: CLIQueriesTests.today)
    }

    /// Every query, framed as the server would send it. Each carries the planted values the field it shows may hold.
    ///
    /// Allowances: text the person's bank or the person typed is shown on purpose, so a needle planted only in such a
    /// field may appear in the ops that show that field and nowhere else:
    /// - institution name (`client ID`): only in `accounts`, where the bank's name is a column.
    /// - account name (`Plaid secret`): in `accounts` (name), `transactions` (account) and `investments` (account).
    /// - transaction raw name (`access token`): in `transactions` (name).
    /// - merchant name (`sync cursor`): in `transactions`, in the merchant view of `spending`, and as a bill's name in
    ///   `bills` and the summary's upcoming list.
    /// - the person's note (`note`): in `transactions` only.
    /// The full account number and the routing number sit only in `officialName` and a bill's raw description, and
    /// are never allowed.
    static func frames() throws -> [(label: String, allowing: Set<String>, frame: Data)] {
        let c = CLIContext(insights: plantedInsights(), today: CLIQueriesTests.today, demo: false, lastSyncWithIPhone: nil)
        func frame(_ op: CLIOp, _ p: CLIPayload) throws -> Data {
            try CLICodec.frame(CLIResponse(v: CLICodec.version, op: op, data: p, error: nil))
        }
        return [
            ("summary", ["sync cursor"], try frame(.summary, .summary(CLIQueries.summary(c)))),
            ("accounts", ["client ID", "Plaid secret"], try frame(.accounts, .accounts(CLIQueries.accounts(c, includeHidden: true)))),
            ("transactions", ["Plaid secret", "access token", "sync cursor", "note"],
             try frame(.transactions, .transactions(try CLIQueries.transactions(c, args: CLIArgs(all: true))))),
            ("spending/category", [], try frame(.spending, .spending(try CLIQueries.spending(c, args: CLIArgs())))),
            ("spending/merchant", ["sync cursor"],
             try frame(.spending, .spending(try CLIQueries.spending(c, args: CLIArgs(by: "merchant"))))),
            ("budget", [], try frame(.budget, .budget(try CLIQueries.budget(c, args: CLIArgs())))),
            ("bills", ["sync cursor"], try frame(.bills, .bills(CLIQueries.bills(c)))),
            ("networth", [], try frame(.networth, .networth(try CLIQueries.netWorth(c, args: CLIArgs(history: "all"))))),
            ("cashflow", [], try frame(.cashflow, .cashflow(try CLIQueries.cashFlow(c, args: CLIArgs())))),
            ("investments", ["Plaid secret"], try frame(.investments, .investments(try CLIQueries.investments(c, args: CLIArgs())))),
        ]
    }

    @Test func noPayloadCarriesSecrets() throws {
        let all = try Self.frames()
        #expect(all.count == 10)
        for (label, allowing, frame) in all {
            let leaks = DeviceSyncPrivacyTests.leaks(in: frame, label: label, allowing: allowing, extra: [Self.note])
            #expect(leaks.isEmpty, "\(label): \(leaks)")
        }
    }

    @Test func allowancesAreReallyThere() throws {
        // The allowed text does show up where it should, so an allowance can't hide a field that stopped being read.
        let all = Dictionary(uniqueKeysWithValues: try Self.frames().map { ($0.label, String(decoding: $0.frame, as: UTF8.self)) })
        #expect(all["accounts"]!.contains(Planted.clientID) && all["accounts"]!.contains(Planted.plaidSecret))
        #expect(all["transactions"]!.contains(Planted.accessToken) && all["transactions"]!.contains(Planted.cursor))
        #expect(all["spending/merchant"]!.contains(Planted.cursor))
        #expect(all["investments"]!.contains(Planted.plaidSecret))
        #expect(all["transactions"]!.contains(Planted.note))
        #expect(all["bills"]!.contains(Planted.cursor) && all["summary"]!.contains(Planted.cursor))
        // Where an allowance isn't given the text is absent.
        #expect(!all["summary"]!.contains(Planted.clientID))
        #expect(!all["transactions"]!.contains(Planted.clientID))
        #expect(!all["spending/category"]!.contains(Planted.cursor))
    }

    @Test func accountNumberOnlyAsLast4() throws {
        let c = CLIContext(insights: Self.plantedInsights(), today: CLIQueriesTests.today, demo: false, lastSyncWithIPhone: nil)
        let accounts = CLIQueries.accounts(c, includeHidden: true)
        #expect(accounts.accounts.first { $0.id == "chk" }?.mask == Planted.mask)
        #expect(accounts.accounts.allSatisfy { ($0.mask ?? "").count <= 4 })
        for (label, _, frame) in try Self.frames() {
            let text = String(decoding: frame, as: UTF8.self)
            #expect(!text.contains(Planted.fullAccountNumber), "\(label) carries the full account number")
            #expect(!text.contains(Planted.routingNumber), "\(label) carries the routing number")
            #expect(!text.contains("officialName"), "\(label) has an officialName field")
            #expect(!text.contains("Acct "), "\(label) carries the official name")
        }
        let accountsText = String(decoding: try CLICodec.frame(
            CLIResponse(v: CLICodec.version, op: .accounts, data: .accounts(accounts), error: nil)), as: UTF8.self)
        #expect(accountsText.contains("\"mask\":\"\(Planted.mask)\""))
    }
}
