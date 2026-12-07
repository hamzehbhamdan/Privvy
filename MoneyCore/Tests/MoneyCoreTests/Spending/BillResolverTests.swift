import Foundation
import Testing
@testable import MoneyCore

/// Bills as Plaid sends them on real accounts: blank names, bare plan names, transfers, stale predictions.
@Suite struct BillResolverTests {
    let today = DayKey(2026, 12, 7)
    let december = MonthKey(year: 2026, month: 12)

    func plaid(_ id: String, _ merchant: String, _ cadence: Cadence, cents: Cents, last: DayKey, next: DayKey? = nil,
               ids: [String] = [], account: String = "chk", detail: String? = nil, direction: StreamDirection = .outflow,
               primary: String? = nil, detailed: String? = nil) -> RecurringStream {
        RecurringStream(id: id, accountID: account, merchant: merchant, cadence: cadence, typicalCents: cents,
                        lastDay: last, nextDay: next, source: .plaid, direction: direction, transactionIDs: ids,
                        detail: detail, pfcPrimary: primary, pfcDetailed: detailed)
    }

    func resolve(_ streams: [RecurringStream], _ txns: [Transaction], today: DayKey? = nil,
                 hasPayroll: Bool = false) -> BillResolver.Resolved {
        BillResolver.resolve(streams, transactions: txns, categories: Category.seed, today: today ?? self.today,
                             hasPayroll: hasPayroll)
    }

    // MARK: What counts as a bill

    @Test func transfersBetweenOwnAccountsAreNotBills() {
        let days = [DayKey(2026, 11, 1), DayKey(2026, 11, 15), DayKey(2026, 12, 1)]
        let txns = days.enumerated().map { i, d in
            Fx.txn("x\(i)", d, 120_000, name: "Online Transfer to SAV ...9032", category: .transfer, pair: "p\(i)")
        }
        let s = plaid("s", "", .semimonthly, cents: 120_000, last: days[2], ids: txns.map(\.id))
        #expect(resolve([s], txns).bills.isEmpty)
    }

    @Test func rentOverZelleIsABillNamedForWhoItPays() {
        let days = [DayKey(2026, 10, 1), DayKey(2026, 10, 15), DayKey(2026, 11, 2), DayKey(2026, 11, 16), DayKey(2026, 12, 1)]
        let txns = days.enumerated().map { i, d in
            Fx.txn("z\(i)", d, 120_000, name: "Zelle payment to JANE DOE REF00001\(i)", category: .transfer)
        }
        let s = plaid("s", "", .semimonthly, cents: 120_000, last: days[4], next: DayKey(2026, 12, 1), ids: txns.map(\.id))
        let bills = resolve([s], txns).bills
        #expect(bills.count == 1)
        let b = bills[0]
        #expect(b.merchant == "Zelle to Jane Doe")
        #expect(b.daysOfMonth == [1, 15])
        #expect(b.nextDay == DayKey(2026, 12, 15))
        let status = RecurringSchedule.monthStatus(bills, month: december, transactions: txns, today: today)
        #expect(status.map(\.expectedDay) == [DayKey(2026, 12, 1), DayKey(2026, 12, 15)])
        #expect(status.map(\.state) == [.paid, .upcoming])
    }

    @Test func cardPaymentsAreBillsOnlyForCardsThatAreNotLinked() {
        let days = [DayKey(2026, 10, 20), DayKey(2026, 11, 20)]
        func rows(_ pair: String?) -> [Transaction] {
            days.enumerated().map { i, d in
                Fx.txn("c\(pair ?? "")\(i)", d, 45_000, name: "NORTHWIND CARD EPAYMENT ACH PMT", merchant: "Northwind Card",
                       category: .cardPayment, pair: pair.map { "\($0)\(i)" })
            }
        }
        let unlinked = rows(nil)
        let a = plaid("a", "Northwind Card", .monthly, cents: 45_000, last: days[1], ids: unlinked.map(\.id))
        #expect(resolve([a], unlinked).bills.map(\.merchant) == ["Northwind Card payment"])
        // Paid into a linked card: the card's own due date already shows it.
        let linked = rows("p")
        let b = plaid("b", "Northwind Card", .monthly, cents: 45_000, last: days[1], ids: linked.map(\.id))
        #expect(resolve([b], linked).bills.isEmpty)
    }

    @Test func paychecksTheScheduleShowsAndTransfersInAreNotIncome() {
        let pay = [Fx.txn("p1", DayKey(2026, 11, 15), -300_000, name: "ACME PAYROLL", category: .salary),
                   Fx.txn("p2", DayKey(2026, 11, 30), -300_000, name: "ACME PAYROLL", category: .salary)]
        let moved = [Fx.txn("m1", DayKey(2026, 11, 3), -50_000, name: "Transfer from CHK", category: .transfer, pair: "q")]
        let rent = [Fx.txn("r1", DayKey(2026, 11, 5), -90_000, name: "TENANT RENT", category: .otherIncome)]
        let streams = [
            plaid("pay", "Acme", .semimonthly, cents: 300_000, last: DayKey(2026, 11, 30), ids: ["p1", "p2"], direction: .inflow),
            plaid("move", "", .monthly, cents: 50_000, last: DayKey(2026, 11, 3), ids: ["m1"], direction: .inflow),
            plaid("rent", "", .monthly, cents: 90_000, last: DayKey(2026, 11, 5), ids: ["r1"], direction: .inflow),
        ]
        let r = resolve(streams, pay + moved + rent, hasPayroll: true)
        #expect(r.income.map(\.id) == ["rent"])
        #expect(r.income[0].merchant == "Tenant Rent")
        #expect(resolve(streams, pay + moved + rent, hasPayroll: false).income.map(\.id).sorted() == ["pay", "rent"])
    }

    // MARK: Names

    @Test func barePlanNameTakesTheMerchantFromTheCharges() {
        let days = [DayKey(2026, 10, 3), DayKey(2026, 11, 3), DayKey(2026, 12, 3)]
        let txns = days.enumerated().map { i, d in Fx.txn("a\(i)", d, 2_000, name: "ACMEAI SUBSCRIPTION", category: .software) }
        let s = plaid("s", "Pro", .monthly, cents: 2_000, last: days[2], ids: txns.map(\.id))
        let b = resolve([s], txns).bills
        #expect(b.map(\.merchant) == ["Acmeai Pro"])
        #expect(b[0].categoryID == .software)
        #expect(RecurringSchedule.monthStatus(b, month: december, transactions: txns, today: today).map(\.state) == [.paid])
    }

    @Test func blankPlaidNameUsesWhatTheTransactionListShows() {
        let txns = [Fx.txn("e1", DayKey(2026, 11, 2), 4_740, name: "LAKESHORE ELECTRIC DES:UTILITY ID:XXXXX INDN:DOE", merchant: "Lakeshore Electric", category: .household),
                    Fx.txn("e2", DayKey(2026, 12, 1), 5_100, name: "LAKESHORE ELECTRIC DES:UTILITY ID:XXXXX INDN:DOE", merchant: "Lakeshore Electric", category: .household)]
        let s = plaid("s", "", .monthly, cents: 4_900, last: DayKey(2026, 12, 1), ids: ["e1", "e2"])
        let b = resolve([s], txns).bills
        #expect(b.map(\.merchant) == ["Lakeshore Electric"])
        #expect(b[0].categoryID == .household)
        // Without a merchant name, the company comes out of the bank's ACH wording.
        let plain = txns.map { t -> Transaction in var t = t; t.merchantName = nil; return t }
        #expect(resolve([s], plain).bills.map(\.merchant) == ["Lakeshore Electric"])
        // Nothing to go on at all: the category's name.
        let s2 = plaid("s2", "", .monthly, cents: 4_900, last: DayKey(2026, 12, 1), primary: "RENT_AND_UTILITIES",
                       detailed: "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY")
        #expect(resolve([s2], []).bills.map(\.merchant) == ["Household"])
    }

    @Test func bankWordingIsCleanedUp() {
        #expect(BillName.clean("ORIG CO NAME:LAKESHORE ELECTRIC ORIG ID:9000 DESC DATE:120126 CO ENTRY DESCR:BILL PAY SEC:PPD") == "Lakeshore Electric")
        #expect(BillName.clean("CITY OF SPRINGFIELD DES:UTILITY ID:XXXXX INDN:DOE JOHN CO ID:XXXXX PPD") == "City Of Springfield")
        #expect(BillName.clean("Zelle payment to JANE DOE REF000012") == "Zelle to Jane Doe")
        #expect(BillName.clean("Venmo payment to Sam Lee 1234567") == "Venmo to Sam Lee")
        #expect(BillName.clean("SQ *CORNER CAFE #123 CHICAGO IL") == "Corner Cafe")
        #expect(BillName.clean("ACME AUTO INS *AUTO 800-555-0100 DC") == "Acme Auto Ins")
        #expect(BillName.clean("Spotify USA") == "Spotify")
        #expect(BillName.isWeak("") && BillName.isWeak(" Pro ") && BillName.isWeak("Payment") && BillName.isWeak("1234"))
        #expect(!BillName.isWeak("Acme Editor") && !BillName.isWeak("Spotify Premium"))
    }

    // MARK: Schedule and status

    @Test func stoppedChargesAreNotShownAsLate() {
        // Last charged Oct 1. Plaid still predicts Nov 1 and calls it active.
        let days = [DayKey(2026, 8, 1), DayKey(2026, 9, 1), DayKey(2026, 10, 1)]
        let txns = days.enumerated().map { i, d in Fx.txn("o\(i)", d, 1_150, name: "Pro", merchant: "Pro") }
        let s = plaid("s", "Pro", .monthly, cents: 1_150, last: days[2], next: DayKey(2026, 11, 1), ids: txns.map(\.id))
        // Nov 1 and Dec 1 both missed: it has stopped.
        #expect(resolve([s], txns).bills.isEmpty)
        // On Nov 20 only Nov 1 was missed: late.
        let nov = resolve([s], txns, today: DayKey(2026, 11, 20)).bills
        #expect(nov.count == 1 && nov[0].nextDay == DayKey(2026, 11, 1))
        let status = RecurringSchedule.monthStatus(nov, month: MonthKey(year: 2026, month: 11), transactions: txns,
                                                   today: DayKey(2026, 11, 20))
        #expect(status.map(\.state) == [.overdue])
    }

    @Test func oneMissedDueDayIsLateAfterGrace() {
        let days = [DayKey(2026, 9, 1), DayKey(2026, 10, 1), DayKey(2026, 11, 1)]
        let txns = days.enumerated().map { i, d in Fx.txn("g\(i)", d, 8_000, name: "PEOPLES GAS", merchant: "Peoples Gas") }
        let s = plaid("s", "Peoples Gas", .monthly, cents: 8_000, last: days[2], ids: txns.map(\.id))
        let b = resolve([s], txns).bills
        #expect(b.count == 1 && b[0].nextDay == DayKey(2026, 12, 1))
        #expect(RecurringSchedule.monthStatus(b, month: december, transactions: txns, today: today).map(\.state) == [.overdue])
        #expect(RecurringSchedule.monthStatus(b, month: december, transactions: txns, today: DayKey(2026, 12, 6)).map(\.state) == [.upcoming])
    }

    @Test func nothingIsExpectedBeforeTheFirstCharge() {
        let txns = [Fx.txn("n1", DayKey(2026, 11, 20), 1_000, name: "NEW GYM", merchant: "New Gym"),
                    Fx.txn("n2", DayKey(2026, 12, 20), 1_000, name: "NEW GYM", merchant: "New Gym")]
        let s = plaid("s", "New Gym", .monthly, cents: 1_000, last: DayKey(2026, 12, 20), ids: ["n1", "n2"])
        let b = resolve([s], txns, today: DayKey(2026, 12, 21)).bills
        #expect(RecurringSchedule.monthStatus(b, month: MonthKey(year: 2026, month: 10), transactions: txns,
                                              today: DayKey(2026, 12, 21)).isEmpty)
        #expect(RecurringSchedule.monthStatus(b, month: MonthKey(year: 2026, month: 11), transactions: txns,
                                              today: DayKey(2026, 12, 21)).map(\.state) == [.paid])
    }

    @Test func chargesAfterPlaidsListStillCount() {
        let txns = [Fx.txn("a", DayKey(2026, 10, 5), 1_599, name: "NETFLIX.COM", merchant: "Netflix"),
                    Fx.txn("b", DayKey(2026, 11, 5), 1_599, name: "NETFLIX.COM", merchant: "Netflix"),
                    Fx.txn("c", DayKey(2026, 12, 4), 1_599, name: "NETFLIX.COM", merchant: "Netflix"),
                    Fx.txn("other", DayKey(2026, 12, 4), 1_599, account: "card", name: "NETFLIX.COM", merchant: "Netflix")]
        let s = plaid("s", "Netflix", .monthly, cents: 1_599, last: DayKey(2026, 11, 5), next: DayKey(2026, 12, 5), ids: ["a", "b"])
        let b = resolve([s], txns).bills
        #expect(b[0].lastDay == DayKey(2026, 12, 4))
        #expect(b[0].transactionIDs == ["a", "b", "c"])     // not the other account's row
        #expect(b[0].nextDay == DayKey(2027, 1, 5))
        let st = RecurringSchedule.monthStatus(b, month: december, transactions: txns, today: today)
        #expect(st.map(\.state) == [.paid] && st[0].paid?.id == "c")
    }

    @Test func sameBillSeenTwiceIsShownOnce() {
        let txns = [Fx.txn("a", DayKey(2026, 11, 5), 1_599, name: "NETFLIX", merchant: "Netflix"),
                    Fx.txn("b", DayKey(2026, 12, 5), 1_599, account: "card", name: "NETFLIX", merchant: "Netflix")]
        let s1 = plaid("s1", "Netflix", .monthly, cents: 1_599, last: DayKey(2026, 11, 5), ids: ["a"])
        let s2 = plaid("s2", "Netflix", .monthly, cents: 1_599, last: DayKey(2026, 12, 5), ids: ["b"], account: "card")
        let b = resolve([s1, s2], txns).bills
        #expect(b.count == 1 && b[0].id == "s2" && Set(b[0].transactionIDs) == ["a", "b"])
    }

    @Test func dueDaysComeFromWhenItActuallyCharged() {
        // Paid on the 1st and the 15th, moved a day by weekends.
        let days = [(10, 1), (10, 15), (11, 2), (11, 16), (12, 1)].map { DayKey(2026, $0.0, $0.1) }
        let txns = days.enumerated().map { i, d in Fx.txn("d\(i)", d, 50_000, name: "LANDLORD LLC", merchant: "Landlord") }
        let s = plaid("s", "Landlord", .semimonthly, cents: 50_000, last: days[4], ids: txns.map(\.id))
        #expect(resolve([s], txns).bills[0].daysOfMonth == [1, 15])
        // Monthly: the most common day, not the latest.
        let m = [(9, 28), (10, 28), (11, 30)].map { DayKey(2026, $0.0, $0.1) }
        let mt = m.enumerated().map { i, d in Fx.txn("m\(i)", d, 2_000, name: "GYM", merchant: "Gym") }
        let ms = plaid("m", "Gym", .monthly, cents: 2_000, last: m[2], ids: mt.map(\.id))
        let r = resolve([ms], mt, today: DayKey(2026, 12, 2)).bills[0]
        #expect(r.daysOfMonth == [28] && r.nextDay == DayKey(2026, 12, 28))
    }

    // MARK: Decoding

    @Test func plaidStreamsWithBlankNamesAndTransactionIDsDecode() throws {
        let json = """
        {"outflow_streams":[{"stream_id":"s1","account_id":"chk","merchant_name":"","description":"ONLINE TRANSFER TO SAV",
        "frequency":"SEMI_MONTHLY","average_amount":{"amount":1200.00},"last_amount":{"amount":1200.00},
        "first_date":"2026-06-01","last_date":"2026-12-01","predicted_next_date":"2026-12-15","is_active":true,
        "status":"MATURE","transaction_ids":["t1","t2"]}],"inflow_streams":[]}
        """
        let r = try PlaidCoding.makeDecoder().decode(RecurringGetResponse.self, from: Data(json.utf8))
        let s = try #require(r.toDomain().first)
        #expect(s.merchant == "ONLINE TRANSFER TO SAV" && s.detail == "ONLINE TRANSFER TO SAV")
        #expect(s.transactionIDs == ["t1", "t2"] && s.firstDay == DayKey(2026, 6, 1) && s.cadence == .semimonthly)
    }

    @Test func streamsSavedBeforeTheNewFieldsStillDecode() throws {
        let old = RecurringStream(id: "x", merchant: "Netflix", cadence: .monthly, typicalCents: 1_599,
                                  lastDay: DayKey(2026, 11, 5), source: .plaid)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        for key in ["transactionIDs", "detail", "pfcPrimary", "pfcDetailed", "firstDay", "daysOfMonth"] { json[key] = nil }
        let back = try JSONDecoder().decode(RecurringStream.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back == old)
    }

    @Test func blankMerchantNamesOnTransactionsFallBackToTheName() {
        let t = Fx.txn("t", DayKey(2026, 12, 1), 100, name: "ACME CO", merchant: " ")
        #expect(t.displayMerchant == "ACME CO")
    }
}
