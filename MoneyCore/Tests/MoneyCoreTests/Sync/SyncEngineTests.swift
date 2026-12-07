import Foundation
import Testing
@testable import MoneyCore

@Suite("SyncEngine: full sync")
struct SyncEngineFullTests {
    @Test func happyPathPaginatesAppliesOnceAndSavesEverything() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_granite", name: "Granite Card")
        let total = await rig.mock.bank.transactionsByInstitution["ins_granite"]!.count
        #expect(total > 300)

        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes.count == 1)
        #expect(report.outcomes[0].result == .success)
        #expect(report.outcomes[0].newTransactions == total)
        #expect(report.outcomes[0].institutionName == "Granite Card")
        #expect(report.allSucceeded && report.newTransactions == total)

        let applies = await rig.store.applyCalls
        #expect(applies.count == 1)                       // one atomic apply for the whole loop
        #expect(applies[0].added.count == total)
        #expect(applies[0].cursor == "c\(total)")
        let syncCalls = await rig.mock.calls(to: .transactionsSync)
        #expect(syncCalls.count == (total + 99) / 100)

        let saved = try #require(await rig.store.item(item.id))
        #expect(saved.transactionsCursor == "c\(total)")
        #expect(saved.historyComplete)
        #expect(saved.status == .ok && saved.lastErrorCode == nil)
        #expect(saved.lastSyncAt == TestWorld.noon)
        #expect(saved.liabilitiesFetchedAt == TestWorld.noon)
        #expect(await rig.store.liabilities.count == 1)
        #expect(await rig.store.recurring[item.id]?.isEmpty == false)
        // The access token is in the vault, never in the stored item.
        #expect(try rig.vault.accessToken(itemID: item.id)?.hasPrefix("access-") == true)
        #expect(!String(describing: saved).contains("access-"))
    }

    @Test func midLoopFailureDiscardsAndRestartsFromSavedCursor() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_granite")
        let total = await rig.mock.bank.transactionsByInstitution["ins_granite"]!.count

        await rig.mock.enqueueFailure(.transport("offline"), on: .transactionsSync, skippingCalls: 2)
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes[0].result == .success)
        let applies = await rig.store.applyCalls
        #expect(applies.count == 1)
        #expect(applies[0].added.count == total)           // nothing from the failed attempt was kept or duplicated
        #expect(Set(applies[0].added).count == total)
        // Restart began again from the saved cursor (none yet): the first page is requested twice.
        let cursors = await rig.mock.calls(to: .transactionsSync).map(\.detail)
        #expect(cursors.prefix(5).elementsEqual(["", "c100", "c200", "", "c100"]))
        _ = item
    }

    @Test func cursorIsNotSavedWhenEveryAttemptFails() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_granite")
        for _ in 0..<4 { await rig.mock.enqueueFailure(.transport("offline"), on: .transactionsSync, skippingCalls: 1) }
        // Each restart attempt: page 1 ok, page 2 fails. 1 try + 3 restarts exhausts them.
        let report = await rig.engine.syncAll(mode: .full)
        guard case .failed = report.outcomes[0].result else { Issue.record("expected failure"); return }
        #expect(await rig.store.applyCalls.isEmpty)
        #expect(await rig.store.cursor(item.id) == nil)
        #expect(await rig.store.transactions.isEmpty)
    }

    @Test func mutationDuringPaginationRestartsAndSucceeds() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.injectMutationDuringPagination(times: 2)
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes[0].result == .success)
        let applies = await rig.store.applyCalls
        #expect(applies.count == 1)
        #expect(await rig.store.cursor(item.id) == applies[0].cursor)
        #expect(applies[0].added.count == report.outcomes[0].newTransactions)
    }

    @Test func mutationBeyondRestartLimitFails() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        _ = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.injectMutationDuringPagination(times: 10)
        let report = await rig.engine.syncAll(mode: .full)
        guard case .failed = report.outcomes[0].result else { Issue.record("expected failure"); return }
        #expect(await rig.store.applyCalls.isEmpty)
    }

    @Test func secondSyncPicksUpOnlyNewTransactions() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_granite")
        _ = await rig.engine.syncAll(mode: .full)
        let fresh = PlaidTransaction(transactionId: "new1", accountId: "acc_granite", amount: Decimal(string: "9.99")!,
                                     date: TestWorld.today.iso, name: "Corner Bean Coffee", pending: false)
        await rig.mock.appendTransactions([fresh], institutionID: "ins_granite")
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes[0].newTransactions == 1)
        #expect(await rig.store.applyCalls.last?.added == ["new1"])
        #expect(await rig.store.transactions["new1"]?.amountCents == 999)
        _ = item
    }

    @Test func liabilitiesAreFetchedAtMostOncePerDay() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_granite")
        _ = await rig.engine.syncAll(mode: .full)
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.mock.calls(to: .liabilities).count == 1)
        rig.clock.advance(23 * 3600)
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.mock.calls(to: .liabilities).count == 1)
        rig.clock.advance(2 * 3600)
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.mock.calls(to: .liabilities).count == 2)
    }

    @Test func investmentsFirstSyncLooks730DaysThenTwoWeeks() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_summit")
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes[0].result == .success)
        let first = try #require(await rig.mock.calls(to: .investmentTransactions).first?.detail)
        #expect(first == "\(TestWorld.today.adding(days: -730).iso)...\(TestWorld.today.iso)@0")
        #expect(await rig.store.investmentTxns.count > 20)
        #expect(await rig.store.holdings.count == 3)
        #expect(await rig.store.item(item.id)?.investmentsHistoryComplete == true)
        #expect(await rig.mock.calls(to: .liabilities).isEmpty)   // no cards here, so no pointless call

        await rig.mock.clearCalls()
        _ = await rig.engine.syncAll(mode: .full)
        let second = try #require(await rig.mock.calls(to: .investmentTransactions).first?.detail)
        #expect(second == "\(TestWorld.today.adding(days: -14).iso)...\(TestWorld.today.iso)@0")
    }

    @Test func investmentPagesAreWalkedByOffset() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        let expected = await rig.mock.bank.investmentTransactions.filter { $0.accountId == "acc_401k" }.count
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.investmentTxns.count == expected)
    }

    @Test func investmentProductNotReadyBacksOff() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_summit")
        await rig.mock.setProductNotReady(.investmentTransactions)
        var outcomes: [ItemSyncResult] = []
        for _ in 0..<6 { outcomes.append(await rig.engine.syncAll(mode: .full).outcomes[0].result) }
        let expectedDelays: [TimeInterval] = [60, 120, 300, 600, 600, 600]
        let expected = expectedDelays.map { ItemSyncResult.notReady(retryAfter: TestWorld.noon.addingTimeInterval($0)) }
        #expect(outcomes == expected)
        #expect(await rig.store.item(item.id)?.investmentsHistoryComplete == false)
        #expect(!(await rig.store.snapshots.isEmpty))      // the rest of the sync still happened

        await rig.mock.setProductNotReady(.investmentTransactions, times: 0)
        #expect(await rig.engine.syncAll(mode: .full).outcomes[0].result == .success)
        #expect(await rig.store.item(item.id)?.investmentsHistoryComplete == true)
    }

    @Test func snapshotsAreWrittenForEveryAccountIncludingInvestments() async throws {
        let rig = TestWorld.rig()
        for id in ["ins_lakeshore", "ins_granite", "ins_summit"] { try await TestWorld.link(rig, id) }
        _ = await rig.engine.syncAll(mode: .full)
        let snapshots = await rig.store.snapshots.values
        #expect(Set(snapshots.map(\.accountID)) == ["acc_checking", "acc_savings", "acc_granite", "acc_401k"])
        #expect(snapshots.allSatisfy { $0.source == .live && $0.day == TestWorld.today })
        let accounts = await rig.store.accounts
        for s in snapshots { #expect(accounts[s.accountID]?.currentCents == s.balanceCents) }
        let card = try #require(accounts["acc_granite"])
        #expect(card.kind == .credit && (card.currentCents ?? 0) > 0)   // owed stays positive
    }

    @Test func rateLimitsBackOffExponentiallyWithinTheCall() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.enqueueFailure(.rateLimited, on: .accountsGet)
        await rig.mock.enqueueFailure(.rateLimited, on: .accountsGet)
        #expect(await rig.engine.syncAll(mode: .full).outcomes[0].result == .success)
        #expect(rig.sleeps.recorded == [2, 4])

        let rig2 = TestWorld.rig()
        _ = try await TestWorld.link(rig2, "ins_granite")
        for _ in 0..<3 { await rig2.mock.enqueueFailure(.rateLimited, on: .accountsGet) }
        guard case .failed = await rig2.engine.syncAll(mode: .full).outcomes[0].result else { Issue.record("expected failure"); return }
        #expect(await rig2.mock.calls(to: .accountsGet).count == 3)   // max 3 tries
    }

    @Test func institutionOutageKeepsDataAndReportsStaleness() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_lakeshore", name: "Lakeshore Bank")
        _ = await rig.engine.syncAll(mode: .full)
        let before = await rig.store.transactions.count
        await rig.mock.enqueueFailure(.institutionUnavailable(code: "INSTITUTION_DOWN"), on: .accountsGet)
        let report = await rig.engine.syncAll(mode: .full)
        guard case .failed(let message) = report.outcomes[0].result else { Issue.record("expected failure"); return }
        #expect(message.contains("Lakeshore Bank") && message.contains("last synced"))
        #expect(await rig.store.transactions.count == before)
        #expect(await rig.store.item(item.id)?.lastErrorCode == "INSTITUTION_DOWN")
    }
}

@Suite("SyncEngine: independence, light mode, linking")
struct SyncEngineOtherTests {
    @Test func loginRequiredMarksItemAndOthersContinue() async throws {
        let rig = TestWorld.rig()
        let bank = try await TestWorld.link(rig, "ins_lakeshore", name: "Lakeshore Bank")
        let card = try await TestWorld.link(rig, "ins_granite", name: "Granite Card")
        await rig.mock.setLoginRequired(true, institutionID: "ins_lakeshore")
        let report = await rig.engine.syncAll(mode: .full)
        let byID = Dictionary(uniqueKeysWithValues: report.outcomes.map { ($0.itemID, $0) })
        #expect(byID[bank.id]?.result == .loginRequired)
        #expect(byID[card.id]?.result == .success)
        #expect(byID[card.id]?.newTransactions ?? 0 > 0)
        #expect(!report.allSucceeded)
        #expect(await rig.store.item(bank.id)?.status == .loginRequired)
        #expect(await rig.store.item(bank.id)?.lastErrorCode == "ITEM_LOGIN_REQUIRED")
        #expect(await rig.store.item(card.id)?.status == .ok)

        // Data is kept, and a later healthy sync clears the flag without a new item.
        await rig.mock.setLoginRequired(false, institutionID: "ins_lakeshore")
        let second = await rig.engine.syncAll(mode: .full)
        #expect(second.outcomes.allSatisfy { $0.result == .success })
        #expect(await rig.store.item(bank.id)?.status == .ok)
        #expect(await rig.store.loadItemsCount == 2)
    }

    @Test func pendingExpirationFromThePlaidErrorMarksItem() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        await rig.mock.enqueueFailure(.pendingExpiration(code: "PENDING_EXPIRATION"), on: .accountsGet)
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes[0].result == .loginRequired)
        #expect(await rig.store.item(item.id)?.status == .pendingExpiration)
    }

    @Test func lightModeSavesCursorOnlyWhenTheOnePageIsTheLast() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_granite")
        let total = await rig.mock.bank.transactionsByInstitution["ins_granite"]!.count

        let first = await rig.engine.syncAll(mode: .light)
        guard case .notReady = first.outcomes[0].result else { Issue.record("expected notReady"); return }
        #expect(first.outcomes[0].newTransactions == 0)
        #expect(await rig.store.applyCalls.isEmpty)               // has_more == true: page discarded
        #expect(await rig.store.cursor(item.id) == nil)
        #expect(await rig.mock.calls(to: .transactionsSync).count == 1)   // exactly one page
        #expect(!(await rig.store.snapshots.isEmpty))             // snapshots still saved
        #expect(await rig.mock.calls(to: .liabilities).isEmpty)   // light mode skips the heavy calls
        #expect(await rig.mock.calls(to: .recurring).isEmpty)

        _ = await rig.engine.syncAll(mode: .full)                 // foreground catch-up
        await rig.mock.appendTransactions(
            [PlaidTransaction(transactionId: "late", accountId: "acc_granite", amount: 5, date: TestWorld.today.iso, name: "x", pending: false)],
            institutionID: "ins_granite")
        let light = await rig.engine.syncAll(mode: .light)
        #expect(light.outcomes[0].newTransactions == 1)
        #expect(await rig.store.cursor(item.id) == "c\(total + 1)")
    }

    @Test func lightModeStopsCleanlyAtTheDeadline() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_lakeshore")
        _ = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.clearCalls()
        let expired = await rig.engine.syncAll(mode: .light, deadline: TestWorld.noon)
        #expect(expired.stoppedForDeadline && expired.outcomes.isEmpty)
        #expect(await rig.mock.calls.isEmpty)

        let roomy = await rig.engine.syncAll(mode: .light, deadline: TestWorld.noon.addingTimeInterval(25))
        #expect(!roomy.stoppedForDeadline && roomy.outcomes.count == 2)
    }

    @Test func deadlineReachedWhileBackingOffStopsCleanly() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        let clock = rig.clock
        let engine = SyncEngine(api: rig.mock, store: rig.store, vault: rig.vault, now: { clock.now },
                                sleep: { clock.advance($0) }, timeZone: TimeZone(identifier: "UTC")!)
        await rig.mock.enqueueFailure(.rateLimited, on: .accountsGet)
        await rig.mock.enqueueFailure(.rateLimited, on: .accountsGet)
        // Backoff sleeps 2s then 4s; the 5s budget runs out before the third try.
        let report = await engine.syncAll(mode: .light, deadline: TestWorld.noon.addingTimeInterval(5))
        #expect(report.stoppedForDeadline)
        #expect(await rig.mock.calls(to: .accountsGet).count == 2)
        #expect(await rig.mock.calls(to: .transactionsSync).isEmpty)
        #expect(await rig.store.cursor(item.id) == nil)
    }

    @Test func duplicateInstitutionIsRefusedBeforeAnyExchange() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_lakeshore", name: "Lakeshore Bank")
        let publicToken = try await rig.mock.sandboxCreatePublicToken(institutionID: "ins_lakeshore", products: ["transactions"])
        await #expect(throws: SyncError.duplicateInstitution("Lakeshore Bank")) {
            _ = try await rig.engine.completeLink(publicToken: publicToken, institutionID: "ins_lakeshore", institutionName: "Lakeshore Bank")
        }
        #expect(await rig.mock.calls(to: .publicTokenExchange).count == 1)   // only the first link exchanged
        #expect(await rig.store.loadItemsCount == 1)
    }

    @Test func linkCreatesItemAndKeepsTokenInVaultOnly() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_northpoint", name: "Northpoint IRA")
        #expect(item.id == "item_northpoint" && item.institutionID == "ins_northpoint" && item.status == .ok)
        #expect(try rig.vault.accessToken(itemID: item.id) != nil)
        #expect(await rig.store.item(item.id)?.transactionsCursor == nil)
    }

    @Test func linkTokenUsesVaultUserIDAndUpdateModeNeedsAToken() async throws {
        let rig = TestWorld.rig()
        let new = try await rig.engine.createLinkToken(updateItemID: nil)
        #expect(new.hasSuffix("new"))
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        #expect(try await rig.engine.createLinkToken(updateItemID: item.id).hasSuffix("update"))
        await #expect(throws: SyncError.missingAccessToken(itemID: "nope")) { _ = try await rig.engine.createLinkToken(updateItemID: "nope") }
    }

    @Test func removeItemCallsPlaidThenDeletesTokenAndItem() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        try await rig.engine.removeItem(id: item.id)
        #expect(await rig.mock.calls(to: .itemRemove).count == 1)
        #expect(try rig.vault.accessToken(itemID: item.id) == nil)
        #expect(await rig.store.item(item.id) == nil)
        // The institution can now be linked again.
        let again = try await TestWorld.link(rig, "ins_lakeshore")
        #expect(again.id == item.id)
    }

    @Test func removeKeepsLocalItemWhenPlaidIsUnreachable() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        await rig.mock.enqueueFailure(.transport("offline"), on: .itemRemove)
        await #expect(throws: PlaidError.transport("offline")) { try await rig.engine.removeItem(id: item.id) }
        #expect(try rig.vault.accessToken(itemID: item.id) != nil)
        #expect(await rig.store.item(item.id) != nil)
    }

    @Test func demoLinkingAndFullSyncLoadsEveryInstitution() async throws {
        let rig = TestWorld.rig()
        let linked = try await PlaidClientFactory.linkDemoInstitutions(engine: rig.engine)
        #expect(linked.count == 5)
        #expect(try await PlaidClientFactory.linkDemoInstitutions(engine: rig.engine).isEmpty)   // idempotent
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes.count == 5 && report.allSucceeded)
        #expect(await rig.store.accounts.count == 6)
        #expect(await rig.store.liabilities.count == 2)
        #expect(await rig.store.holdings.count == 5)
    }

    @Test func syncIsDueAfterSixHours() {
        let now = TestWorld.noon
        #expect(SyncEngine.isSyncDue(lastSync: nil, now: now))
        #expect(!SyncEngine.isSyncDue(lastSync: now.addingTimeInterval(-6 * 3600), now: now))
        #expect(SyncEngine.isSyncDue(lastSync: now.addingTimeInterval(-6 * 3600 - 1), now: now))
        #expect(!SyncEngine.isSyncDue(lastSync: now.addingTimeInterval(-60), now: now))
    }

    @Test func backoffScheduleIsOneTwoFiveTenMinutes() {
        let policy = BackoffPolicy()
        #expect([1, 2, 3, 4, 5, 9].map { policy.nextRetry(after: $0) } == [60, 120, 300, 600, 600, 600])
        #expect(policy.nextRetry(after: 0) == 60)
        #expect(policy.retryDate(from: TestWorld.noon, attempt: 2) == TestWorld.noon.addingTimeInterval(120))
    }
}
