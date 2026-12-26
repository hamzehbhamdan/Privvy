import Foundation
import Testing
@testable import MoneyCore

@Suite("Synthetic bank and mock Plaid")
struct SyntheticBankTests {
    private let today = TestWorld.today
    private typealias Ids = SyntheticBank.AccountIDs

    @Test func sameSeedGivesIdenticalData() {
        let a = SyntheticBank.generate(today: today, seed: 42)
        let b = SyntheticBank.generate(today: today, seed: 42)
        #expect(a == b)
        #expect(a != SyntheticBank.generate(today: today, seed: 43))
        var r1 = SplitMix64(seed: 1), r2 = SplitMix64(seed: 1)
        #expect(r1.next() == r2.next())
    }

    @Test func coversAboutFourteenMonthsEndingToday() {
        let bank = SyntheticBank.generate(today: today)
        let days = bank.allTransactions.compactMap { DayKey(iso: $0.date) }
        #expect(days.max()! <= today)
        #expect(days.max()!.days(since: today) >= -1)
        #expect(today.days(since: days.min()!) >= 13 * 30)
        #expect(bank.allTransactions.count > 800, "count \(bank.allTransactions.count)")
        #expect(Set(bank.allTransactions.map(\.transactionId)).count == bank.allTransactions.count)
        #expect(bank.institutions.map(\.name) == ["Lakeshore Bank", "Granite Card", "Harbor Rewards", "Summit 401(k)", "Northpoint IRA"])
    }

    @Test func salaryArrivesOnThe15thAndLastBusinessDay() {
        let bank = SyntheticBank.generate(today: today)
        let pay = bank.allTransactions.filter { $0.name == "Brightwell Labs Payroll" }
        #expect(pay.count >= 26)
        #expect(pay.allSatisfy { $0.amount < 0 && $0.personalFinanceCategory?.primary == "INCOME" })
        let february = pay.filter { $0.date.hasPrefix("2026-02") }.map(\.date)
        #expect(february == ["2026-02-13", "2026-02-27"])   // 15th is a Sunday; Feb 28 is a Saturday
        #expect(pay.allSatisfy { !SyntheticBankBuilder.isWeekend(DayKey(iso: $0.date)!) })
    }

    @Test func cardPaymentsPairWithCardSideRows() {
        let bank = SyntheticBank.generate(today: today)
        let all = bank.allTransactions
        for (card, name) in [(Ids.graniteCard, "Granite Card Payment"), (Ids.harborCard, "Harbor Rewards Payment")] {
            let checkingSide = all.filter { $0.accountId == Ids.checking && $0.name == name }
            let cardSide = all.filter { $0.accountId == card && $0.name == "Payment Thank You" }
            #expect(checkingSide.count >= 10)
            #expect(checkingSide.count == cardSide.count)
            for out in checkingSide {
                let match = cardSide.first { $0.amount == -out.amount }
                let gap = match.flatMap { DayKey(iso: $0.date) }.map { $0.days(since: DayKey(iso: out.date)!) }
                #expect(match != nil)
                #expect((0...1).contains(gap ?? 99))
                #expect(out.personalFinanceCategory?.primary == "LOAN_PAYMENTS")
                #expect(match?.personalFinanceCategory?.detailed == "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT")
            }
        }
        let transfers = all.filter { $0.name == "Transfer to Savings" }
        let received = all.filter { $0.name == "Transfer from Checking" }
        #expect(transfers.count == received.count && transfers.count >= 12)
        #expect(zip(transfers, received).allSatisfy { $0.amount == -$1.amount && $0.date == $1.date })
    }

    @Test func balancesMatchTheActivityAndNeverGoNegative() {
        let bank = SyntheticBank.generate(today: today)
        for id in [Ids.checking, Ids.savings] {
            let account = bank.accounts.first { $0.accountId == id }!
            var running = PlaidMoney.cents(account.balances.current!)
            var lowest = running
            for t in bank.allTransactions.filter({ $0.accountId == id }).reversed() {
                running += PlaidMoney.cents(t.amount)      // undo: money out lowered the balance
                lowest = min(lowest, running)
            }
            #expect(lowest >= 0)
        }
        for id in [Ids.graniteCard, Ids.harborCard] {
            let account = bank.accounts.first { $0.accountId == id }!
            let owed = bank.allTransactions.filter { $0.accountId == id }.reduce(Int64(0)) { $0 + PlaidMoney.cents($1.amount) }
            #expect(PlaidMoney.cents(account.balances.current!) == owed)
            #expect(owed >= 0)
            #expect(account.balances.limit != nil && account.balances.available != nil)
        }
        for id in [Ids.retirement401k, Ids.ira] {
            let account = bank.accounts.first { $0.accountId == id }!
            let value = bank.holdings.filter { $0.accountId == id }.reduce(Decimal(0)) { $0 + ($1.institutionValue ?? 0) }
            #expect(account.balances.current == value && value > 0)
        }
    }

    @Test func includesRefundsPendingRowsAndRecurringStreams() {
        let bank = SyntheticBank.generate(today: today)
        let all = bank.allTransactions
        #expect(all.contains { $0.amount < 0 && $0.accountId == Ids.harborCard && $0.personalFinanceCategory?.primary == "GENERAL_MERCHANDISE" })
        let pending = all.filter(\.pending)
        #expect(!pending.isEmpty)
        #expect(pending.allSatisfy { DayKey(iso: $0.date)! >= today.adding(days: -1) })
        let names = Set(bank.outflowStreams.compactMap(\.description))
        #expect(Set(["Streamflix", "CloudNote", "AI Assist Pro", "Maple Court Apartments", "Transfer to Savings"]).isSubset(of: names))
        // Like real Plaid data: a bare plan name, and a transfer with no merchant name.
        #expect(bank.outflowStreams.contains { $0.merchantName == "Pro" } && bank.outflowStreams.contains { $0.merchantName == "" })
        #expect(bank.inflowStreams.first?.frequency == "SEMI_MONTHLY")
        let streams = RecurringGetResponse(inflowStreams: bank.inflowStreams, outflowStreams: bank.outflowStreams).toDomain()
        #expect(streams.allSatisfy { $0.lastDay <= today && ($0.nextDay ?? today.adding(days: 1)) > today })
        #expect(bank.creditLiabilities.count == 2)
        let granite = bank.creditLiabilities[0]
        #expect(granite.lastStatementIssueDate == "2026-03-01" && granite.nextPaymentDueDate == "2026-03-25")
    }

    // MARK: Mock behavior

    private func linked(_ mock: MockPlaidAPI, _ institution: String) async throws -> String {
        let pub = try await mock.sandboxCreatePublicToken(institutionID: institution, products: ["transactions"])
        return try await mock.exchangePublicToken(pub).accessToken
    }

    @Test func syncPagesWithCursorsUntilDone() async throws {
        let mock = MockPlaidAPI(today: today)
        let token = try await linked(mock, "ins_granite")
        var cursor: String?
        var ids: [String] = []
        var pages = 0
        while true {
            let page = try await mock.syncTransactions(accessToken: token, cursor: cursor, count: 200)
            ids += page.added.map(\.transactionId)
            cursor = page.nextCursor
            pages += 1
            if !page.hasMore {
                #expect(page.isHistoricalUpdateComplete)
                break
            }
            #expect(page.added.count == 200)
        }
        let expected = await mock.bank.transactionsByInstitution["ins_granite"]!.map(\.transactionId)
        #expect(ids == expected)
        #expect(pages == (expected.count + 199) / 200)
        // Caught up: nothing new.
        let again = try await mock.syncTransactions(accessToken: token, cursor: cursor, count: 200)
        #expect(again.added.isEmpty && !again.hasMore)
    }

    @Test func switchesProduceTheExpectedErrors() async throws {
        let mock = MockPlaidAPI(today: today)
        let token = try await linked(mock, "ins_lakeshore")

        await mock.setLoginRequired(true, institutionID: "ins_lakeshore")
        let item = try await mock.getItem(accessToken: token)
        #expect(item.item.error?.errorCode == "ITEM_LOGIN_REQUIRED")
        await #expect(throws: PlaidError.itemLoginRequired) { _ = try await mock.getAccounts(accessToken: token) }
        await mock.setLoginRequired(false, institutionID: "ins_lakeshore")
        _ = try await mock.getAccounts(accessToken: token)

        await mock.setProductNotReady(.transactionsSync, times: 1)
        await #expect(throws: PlaidError.productNotReady) { _ = try await mock.syncTransactions(accessToken: token, cursor: nil, count: 10) }
        _ = try await mock.syncTransactions(accessToken: token, cursor: nil, count: 10)

        await mock.injectMutationDuringPagination()
        _ = try await mock.syncTransactions(accessToken: token, cursor: nil, count: 10)   // first page is never hit
        await #expect(throws: PlaidError.mutationDuringPagination) { _ = try await mock.syncTransactions(accessToken: token, cursor: "c10", count: 10) }
        _ = try await mock.syncTransactions(accessToken: token, cursor: "c10", count: 10)

        await #expect(throws: PlaidError.invalidAccessToken) { _ = try await mock.getItem(accessToken: "access-nope") }
    }

    @Test func unsupportedProductsReportUnavailable() async throws {
        let mock = MockPlaidAPI(today: today)
        let bankToken = try await linked(mock, "ins_lakeshore")
        await #expect(throws: PlaidError.productUnavailable(code: "PRODUCTS_NOT_SUPPORTED")) { _ = try await mock.getHoldings(accessToken: bankToken) }
        await #expect(throws: PlaidError.productUnavailable(code: "NO_LIABILITY_ACCOUNTS")) { _ = try await mock.getLiabilities(accessToken: bankToken) }
        let brokerToken = try await linked(mock, "ins_summit")
        let holdings = try await mock.getHoldings(accessToken: brokerToken)
        #expect(holdings.holdings.count == 3 && holdings.securities.count == 3)
        let page = try await mock.getInvestmentTransactions(accessToken: brokerToken, start: today.adding(days: -730), end: today, offset: 0, count: 10)
        #expect(page.investmentTransactions.count == 10 && page.totalInvestmentTransactions > 10)
    }
}
