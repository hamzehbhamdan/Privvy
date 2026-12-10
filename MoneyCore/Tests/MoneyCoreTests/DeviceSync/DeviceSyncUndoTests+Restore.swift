import Foundation
import Synchronization
import Testing
@testable import MoneyCore

/// Undo first sync writes with the store's checked write (final review m1): a bank refresh that lands between the
/// export the undo was worked out from and its write isn't overwritten. The write is refused, and the undo is worked
/// out again from a fresh export, so the rows that refresh brought stay.
extension DeviceSyncUndoTests {
    actor FakeStore {
        private(set) var payload: BackupPayload
        private(set) var saves: UInt64 = 0
        private(set) var writes = 0
        private(set) var exports = 0
        /// Runs once, just after the next export: a save lands before the undo's write.
        private var landing: ((inout BackupPayload) -> Void)?

        init(_ payload: BackupPayload) { self.payload = payload }

        func landAfterNextExport(_ change: @escaping @Sendable (inout BackupPayload) -> Void) { landing = change }

        func export() -> (BackupPayload, UInt64) {
            exports += 1
            defer {
                if let change = landing {
                    landing = nil
                    change(&payload)
                    saves += 1
                }
            }
            return (payload, saves)
        }

        func write(_ p: BackupPayload, _ mark: UInt64) -> Bool {
            guard mark == saves else { return false }
            payload = p
            saves += 1
            writes += 1
            return true
        }
    }

    @Test func undoWrittenAfterARefreshLandedKeepsTheRefreshsRows() async throws {
        let before = bank("plaid-a", account: "acct-a", txns: [txn("t1", "acct-a", note: "before")])
        let copy = UndoCopy(payload: before, extras: [:], state: DeviceSyncState(deviceID: "phone-1", role: .phone),
                            savedAt: t0)
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.firstSyncAt = t0
        let store = FakeStore(bank("plaid-a", account: "acct-a", txns: [txn("t1", "acct-a", note: "after")]))
        // A refresh of the iPhone's own bank lands just after the undo exported.
        await store.landAfterNextExport { p in p.transactions.append(Transaction(
            id: "t-refresh", accountID: "acct-a", day: DayKey(2026, 12, 3), amountCents: 1_200, name: "Grocer")) }

        let done = try await DeviceSyncUndo.restore(copy, state: state, export: { await store.export() },
                                                    write: { await store.write($0, $1) })
        #expect(done)
        #expect(await store.exports == 2)
        #expect(await store.writes == 1)
        let now = await store.payload
        #expect(now.transactions.map(\.id).sorted() == ["t-refresh", "t1"])
        #expect(now.transactions.first { $0.id == "t1" }?.note == "before")
    }

    @Test func undoGivesUpWhenSavesKeepLanding() async throws {
        let copy = UndoCopy(payload: bank("plaid-a", account: "acct-a", txns: []), extras: [:],
                            state: DeviceSyncState(deviceID: "phone-1", role: .phone), savedAt: t0)
        let store = FakeStore(bank("plaid-a", account: "acct-a", txns: [txn("t1", "acct-a")]))
        let tries = Mutex(0)
        let done = try await DeviceSyncUndo.restore(copy, state: copy.state, tries: 3, export: {
            tries.withLock { $0 += 1 }
            await store.landAfterNextExport { $0.transactions[0].note = "edited" }
            return await store.export()
        }, write: { await store.write($0, $1) })
        #expect(!done)
        #expect(tries.withLock { $0 } == 3)
        #expect(await store.writes == 0)
    }
}
