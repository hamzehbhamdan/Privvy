import Foundation
import Testing
@testable import MoneyCore

/// Holds a "sleep" open until the test lets it go, so a sync can be paused mid-run.
actor SleepGate {
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false
    func wait() async {
        isWaiting = true
        await withCheckedContinuation { waiter = $0 }
        isWaiting = false
    }
    func release() { waiter?.resume(); waiter = nil }
}

@Suite("SyncEngine: optional products, light pages, overlap, restarts")
struct SyncRobustnessTests {
    @Test func recurringServerErrorStillSavesSnapshotsAndLiabilities() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.enqueueFailure(.other(code: "INTERNAL_SERVER_ERROR", message: "boom"), on: .recurring)
        let result = await rig.engine.syncAll(mode: .full).outcomes[0].result
        guard case .notReady = result else { Issue.record("expected notReady, got \(result)"); return }
        #expect(!(await rig.store.snapshots.isEmpty))
        #expect(await rig.store.liabilities.count == 1)
        #expect(await rig.store.applyCalls.count == 1)
        #expect(await rig.store.item(item.id)?.status == .ok)
        // The next run is healthy again.
        #expect(await rig.engine.syncAll(mode: .full).outcomes[0].result == .success)
    }

    @Test func liabilitiesNotReadyDoesNotAbortTheRest() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.setProductNotReady(.liabilities)
        let result = await rig.engine.syncAll(mode: .full).outcomes[0].result
        guard case .notReady = result else { Issue.record("expected notReady, got \(result)"); return }
        #expect(!(await rig.store.snapshots.isEmpty))
        #expect(await rig.store.recurring[item.id]?.isEmpty == false)
        #expect(await rig.store.item(item.id)?.liabilitiesFetchedAt == nil)   // not counted: retried next time
    }

    @Test func loginRequiredInAnOptionalStepStillEndsTheSync() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.enqueueFailure(.itemLoginRequired, on: .recurring)
        #expect(await rig.engine.syncAll(mode: .full).outcomes[0].result == .loginRequired)
        #expect(await rig.store.item(item.id)?.status == .loginRequired)
    }

    @Test func discardedLightPageDoesNotAdvanceLastSync() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_granite")
        let result = await rig.engine.syncAll(mode: .light).outcomes[0].result
        guard case .notReady = result else { Issue.record("expected notReady, got \(result)"); return }
        let last = await rig.store.item(item.id)?.lastSyncAt
        #expect(last == nil)
        #expect(SyncEngine.isSyncDue(lastSync: last, now: TestWorld.noon))
    }

    @Test func secondSyncOfTheSameItemWhileOneIsRunningIsRefused() async throws {
        let mock = MockPlaidAPI(today: TestWorld.today)
        let store = InMemorySyncStore()
        let vault = InMemoryVault()
        let gate = SleepGate()
        let engine = SyncEngine(api: mock, store: store, vault: vault, now: { TestWorld.noon },
                                sleep: { _ in await gate.wait() }, timeZone: TimeZone(identifier: "UTC")!)
        let token = try await mock.sandboxCreatePublicToken(institutionID: "ins_lakeshore", products: ["transactions"])
        let item = try await engine.completeLink(publicToken: token, institutionID: "ins_lakeshore", institutionName: "Lakeshore")

        // The first run stops at a rate-limit backoff; while it waits, a second run must not start.
        await mock.enqueueFailure(.rateLimited, on: .accountsGet)
        let first = Task { try await engine.sync(itemID: item.id) }
        while !(await gate.isWaiting) { await Task.yield() }
        let second = try await engine.sync(itemID: item.id)
        guard case .failed(let message) = second.result else { Issue.record("expected failed, got \(second.result)"); return }
        #expect(message == "Already syncing. Try again in a moment.")
        let reset = try await engine.resetAccount("acc_checking", itemID: item.id)
        guard case .failed = reset.result else { Issue.record("expected failed"); return }

        await gate.release()
        #expect(try await first.value.result == .success)
        // Once finished the item can sync again.
        #expect(try await engine.sync(itemID: item.id).result == .success)
    }

    /// The app's engine and the background refresh's write one store: while one is inside a bank's page loop, the other's
    /// sync of that bank is refused, so each row is applied once and the cursor saved is the loop's last.
    @Test func twoEnginesNeverSyncOneBankAtOnce() async throws {
        let mock = MockPlaidAPI(today: TestWorld.today)
        let store = InMemorySyncStore()
        let vault = InMemoryVault()
        let gate = SleepGate()
        let utc = TimeZone(identifier: "UTC")!
        let app = SyncEngine(api: mock, store: store, vault: vault, now: { TestWorld.noon }, sleep: { _ in await gate.wait() },
                             timeZone: utc)
        let background = SyncEngine(api: mock, store: store, vault: vault, now: { TestWorld.noon }, sleep: { _ in },
                                    timeZone: utc)
        let token = try await mock.sandboxCreatePublicToken(institutionID: "ins_lakeshore", products: ["transactions"])
        let item = try await app.completeLink(publicToken: token, institutionID: "ins_lakeshore", institutionName: "Lakeshore")

        // The app's full sync waits out a rate limit inside the transactions loop; the background refresh runs meanwhile.
        await mock.enqueueFailure(.rateLimited, on: .transactionsSync)
        let first = Task { await app.syncAll(mode: .full) }
        while !(await gate.isWaiting) { await Task.yield() }
        let refused = await background.syncAll(mode: .light)
        guard case .failed(let message) = try #require(refused.outcomes.only).result else {
            Issue.record("expected the background refresh to be refused"); return
        }
        #expect(message == "Already syncing. Try again in a moment.")
        await gate.release()
        #expect(try #require(await first.value.outcomes.only).result == .success)

        let calls = await store.applyCalls.filter { $0.itemID == item.id }
        let added = calls.flatMap(\.added)
        #expect(!added.isEmpty && Set(added).count == added.count)
        let saved = try #require(await store.loadItems().first { $0.id == item.id })
        #expect(saved.transactionsCursor == calls.last?.cursor)
        // Once it's done, the other engine syncs the bank from that cursor and finds nothing new.
        let after = await background.syncAll(mode: .light)
        #expect(after.outcomes.only?.result == .success && after.newTransactions == 0)
    }

    /// A Sync that meets the background refresh on a bank skips that bank and says so: the refresh is a light sync, so
    /// the bank's full sync is still to come. The Sync after it runs in full.
    @Test func aSyncRefusedForTheBackgroundRefreshSaysSo() async throws {
        let mock = MockPlaidAPI(today: TestWorld.today)
        let store = InMemorySyncStore()
        let vault = InMemoryVault()
        let gate = SleepGate()
        let utc = TimeZone(identifier: "UTC")!
        let app = SyncEngine(api: mock, store: store, vault: vault, now: { TestWorld.noon }, sleep: { _ in }, timeZone: utc)
        let background = SyncEngine(api: mock, store: store, vault: vault, now: { TestWorld.noon },
                                    sleep: { _ in await gate.wait() }, timeZone: utc)
        let token = try await mock.sandboxCreatePublicToken(institutionID: "ins_lakeshore", products: ["transactions"])
        let item = try await app.completeLink(publicToken: token, institutionID: "ins_lakeshore", institutionName: "Lakeshore")

        // The background refresh waits out a rate limit on the bank; the app's Sync runs meanwhile.
        await mock.enqueueFailure(.rateLimited, on: .accountsGet)
        let refresh = Task { await background.syncAll(mode: .light) }
        while !(await gate.isWaiting) { await Task.yield() }
        for refused in [await app.syncAll(mode: .full).outcomes.only, await app.syncAll(mode: .rebuild).outcomes.only] {
            let outcome = try #require(refused)
            #expect(outcome.itemID == item.id && outcome.newTransactions == 0)
            #expect(outcome.result == .failed(message: "Already syncing in the background, so it was skipped. Try again in a moment."))
        }
        #expect(await store.applyCalls.isEmpty)
        await gate.release()
        _ = await refresh.value

        #expect(try #require(await app.syncAll(mode: .full).outcomes.only).result == .success)
    }

    /// Removing a bank holds its sync claim. It's refused while the background refresh syncs the bank, which would save
    /// the bank back after the delete, and a Sync that meets the removal skips the bank. A sync after it saves nothing.
    @Test func removingABankAndSyncingItNeverOverlap() async throws {
        let mock = MockPlaidAPI(today: TestWorld.today)
        let store = InMemorySyncStore()
        let vault = InMemoryVault()
        let gate = SleepGate()
        let utc = TimeZone(identifier: "UTC")!
        let app = SyncEngine(api: mock, store: store, vault: vault, now: { TestWorld.noon }, sleep: { _ in }, timeZone: utc)
        let background = SyncEngine(api: mock, store: store, vault: vault, now: { TestWorld.noon },
                                    sleep: { _ in await gate.wait() }, timeZone: utc)
        let token = try await mock.sandboxCreatePublicToken(institutionID: "ins_lakeshore", products: ["transactions"])
        let item = try await app.completeLink(publicToken: token, institutionID: "ins_lakeshore", institutionName: "Lakeshore")

        // The background refresh waits out a rate limit on the bank; Remove meanwhile is refused.
        await mock.enqueueFailure(.rateLimited, on: .accountsGet)
        let refresh = Task { await background.syncAll(mode: .light) }
        while !(await gate.isWaiting) { await Task.yield() }
        await #expect(throws: SyncError.alreadySyncing(background: true)) { try await app.removeItem(id: item.id) }
        #expect(await mock.calls(to: .itemRemove).isEmpty)
        await gate.release()
        _ = await refresh.value
        #expect(await store.item(item.id) != nil)
        #expect(try vault.accessToken(itemID: item.id) != nil)

        // The removal waits out a rate limit at Plaid; a Sync meanwhile skips the bank.
        await mock.enqueueFailure(.rateLimited, on: .itemRemove)
        let removal = Task { try await background.removeItem(id: item.id) }
        while !(await gate.isWaiting) { await Task.yield() }
        let refused = try #require(await app.syncAll(mode: .full).outcomes.only)
        #expect(refused.result == .failed(message: "Already syncing. Try again in a moment."))
        await gate.release()
        try await removal.value
        #expect(await store.item(item.id) == nil)
        #expect(try vault.accessToken(itemID: item.id) == nil)
        await #expect(throws: SyncError.itemNotFound(item.id)) { _ = try await app.sync(itemID: item.id) }
        #expect(try await store.loadItems().isEmpty)
    }

    @Test func emptyInvestmentAnswerKeepsStoredTrades() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        let before = await rig.store.investmentTxns.count
        #expect(before > 0)
        for t in await rig.mock.bank.investmentTransactions { await rig.mock.removeInvestmentTransaction(id: t.investmentTransactionId) }
        #expect(await rig.engine.syncAll(mode: .full).outcomes[0].result == .success)
        #expect(await rig.store.investmentTxns.count == before)
    }

    @Test func networkErrorRestartsAfterAPauseButMutationRestartsAtOnce() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        _ = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.injectMutationDuringPagination(times: 1)
        #expect(await rig.engine.syncAll(mode: .full).outcomes[0].result == .success)
        #expect(rig.sleeps.recorded.isEmpty)

        let rig2 = TestWorld.rig(pageSize: 100)
        _ = try await TestWorld.link(rig2, "ins_granite")
        await rig2.mock.enqueueFailure(.transport("offline"), on: .transactionsSync, skippingCalls: 1)
        await rig2.mock.enqueueFailure(.other(code: "INTERNAL_SERVER_ERROR", message: "x"), on: .transactionsSync, skippingCalls: 1)
        #expect(await rig2.engine.syncAll(mode: .full).outcomes[0].result == .success)
        #expect(rig2.sleeps.recorded == [2, 4])
    }

    @Test func permanentClientErrorFailsWithoutRestarting() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        _ = try await TestWorld.link(rig, "ins_granite")
        await rig.mock.enqueueFailure(.other(code: "INVALID_REQUEST", message: "bad"), on: .transactionsSync)
        guard case .failed = await rig.engine.syncAll(mode: .full).outcomes[0].result else { Issue.record("expected failure"); return }
        #expect(await rig.mock.calls(to: .transactionsSync).count == 1)
        #expect(rig.sleeps.recorded.isEmpty)
    }
}
