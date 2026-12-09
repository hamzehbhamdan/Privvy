import Foundation
import Testing
@testable import MoneyCore

/// Undo first sync after a long history (Task 10b): the two-device simulation (Task 10a) runs a seeded history of edits,
/// bank activity and imports on both devices after the first sync, then the iPhone undoes it.
extension DeviceSyncFaultTests {
    /// Eight seeds by default (160 with `DEVICESYNC_SOAK=1`).
    static let undoSeeds = DeviceSyncSimulationTests.seeds(8, salt: 10_000)

    /// After the undo, on the iPhone:
    /// - everything it and the Mac edited since goes back to the copy (notes, categories, account choices, rules,
    ///   merchant matches, budgets, assets, settings);
    /// - its own banks keep their item as it is now (cursor included), their accounts and every row, the newest too;
    /// - what the Mac sent is gone;
    /// - sync is off and the copy is used up, so a second undo is refused and changes nothing.
    @Test(arguments: undoSeeds)
    func undoAfterRandomHistoryKeepsOwnBanksAndRevertsTheRest(seed: UInt64) async throws {
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        let world = try await SimWorld(seed: seed, faults: .none)
        do {
            try await Self.undoScenario(world, seed: seed)
        } catch let v as SimViolation {
            Issue.record(Comment(rawValue: v.description))
        }
    }

    static func randomEdit(_ w: SimWorld) async throws {
        let d = w.rng.chance(0.5) ? w.phone : w.mac
        switch w.rng.int(0...5) {
        case 0, 1: try await w.editNote(d)
        case 2: try await w.editCategory(d)
        case 3: try await w.editAccount(d)
        case 4: await w.editExtras(d)
        default: try await w.editRule(d)
        }
    }

    static func undoScenario(_ w: SimWorld, seed: UInt64) async throws {
        let label = Comment(rawValue: "seed \(seed)")
        try await w.setUp(mode: .nearby)
        // Some history on both sides before the first sync.
        for _ in 0..<w.rng.int(3...6) { try await randomEdit(w) }
        try await w.plaidAdd()
        let beforeSync = try await w.phone.export()
        try await w.roundTrip()
        let copy = try #require(await w.phone.undo, label)
        #expect(Self.digest(copy.payload) == Self.digest(beforeSync), label)
        #expect(copy.state.firstSyncAt == nil, label)

        // The history after it: edits on both sides, new rows at the bank, new banks, statements, exchanges.
        for _ in 0..<w.rng.int(10...16) {
            switch w.rng.int(0...9) {
            case 0, 1, 2: try await randomEdit(w)
            case 3, 4: try await w.plaidAdd()
            case 5: try await w.plaidModify()
            case 6: try await w.linkBank()
            case 7: try await w.importNew(w.mac)
            default: try await w.roundTrip()
            }
        }
        try await w.roundTrip()

        let current = try await w.phone.export()
        let state = try #require(await w.phone.saved, label)
        #expect(state.firstSyncAt != nil, label)
        let owned = Set(DeviceSyncBundle.owned(items: current.items, state: state).keys)
        let received = state.receivedItemIDs
        #expect(!owned.isEmpty, label)
        #expect(owned.isDisjoint(with: received), label)

        try await w.undoFirstSync(w.phone)
        let restored = try await w.phone.export()

        // Its own banks: the item as it is now, the accounts, every row.
        let items = Dictionary(restored.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in owned {
            let kept = try #require(items[id], "an owned item \(id) was lost. \(label.rawValue)")
            let now = try #require(current.items.first { $0.id == id })
            #expect(kept.transactionsCursor == now.transactionsCursor, "cursor of \(id) went back. \(label.rawValue)")
        }
        let ownedAccounts = Set(current.accounts.filter { owned.contains($0.itemID) }.map(\.id))
        #expect(ownedAccounts.isSubset(of: Set(restored.accounts.map(\.id))), label)
        let restoredRows = Dictionary(restored.transactions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in current.transactions where ownedAccounts.contains(t.accountID) {
            let kept = try #require(restoredRows[t.id], "a row \(t.id) of an owned bank was lost. \(label.rawValue)")
            #expect(kept.amountCents == t.amountCents && kept.name == t.name && kept.day == t.day, label)
        }

        // What the Mac sent is gone.
        for id in received {
            #expect(items[id] == nil, "received \(id) stayed. \(label.rawValue)")
        }
        let strayAccounts = Set(restored.accounts.filter { received.contains($0.itemID) }.map(\.id))
        #expect(strayAccounts.isEmpty, label)
        #expect(!restored.transactions.contains { strayAccounts.contains($0.accountID) }, label)

        // Edits go back to the copy, rows the copy has and the rest of the data.
        for t in copy.payload.transactions {
            guard let kept = restoredRows[t.id] else { continue }
            #expect(kept.note == t.note && kept.userCategoryID == t.userCategoryID, "an edit of \(t.id) stayed. \(label.rawValue)")
        }
        let restoredAccounts = Dictionary(restored.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for a in copy.payload.accounts {
            guard let kept = restoredAccounts[a.id] else { continue }
            #expect(kept.includeInNetWorth == a.includeInNetWorth && kept.isHidden == a.isHidden,
                    "an account choice for \(a.id) stayed. \(label.rawValue)")
        }
        #expect(Set(restored.rules.map(\.id)) == Set(copy.payload.rules.map(\.id)), label)
        #expect(Set(restored.merchantMap.map(\.normalizedMerchant)) == Set(copy.payload.merchantMap.map(\.normalizedMerchant)), label)
        #expect(Set(restored.manualAssets.map(\.id)) == Set(copy.payload.manualAssets.map(\.id)), label)
        #expect(Set(copy.payload.categories.map(\.id)).isSubset(of: Set(restored.categories.map(\.id))), label)
        #expect(await w.phone.extras == DeviceSyncExtrasCodec.encode(DeviceSyncExtrasCodec.decode(copy.extras)), label)

        // Sync is off and the copy is used up: a second undo is refused and changes nothing.
        #expect(await w.phone.mode == .off, label)
        #expect(await w.phone.undo == nil, label)
        let digestAfter = Self.digest(restored)
        let extrasAfter = await w.phone.extras
        try await w.undoFirstSync(w.phone)
        #expect(Self.digest(try await w.phone.export()) == digestAfter, label)
        #expect(await w.phone.extras == extrasAfter, label)
        #expect(await w.phone.undo == nil, label)
    }
}
