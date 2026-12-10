import Foundation
import Testing
@testable import MoneyCore

/// Undo first sync, and the words the first sync is summed up in.
@Suite struct DeviceSyncUndoTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func txn(_ id: String, _ account: String, note: String? = nil, category: CategoryID? = nil) -> Transaction {
        Transaction(id: id, accountID: account, day: DayKey(2026, 12, 1), amountCents: 450, name: "Coffee Shop",
                    userCategoryID: category, note: note)
    }

    func bank(_ itemID: String, account: String, txns: [Transaction], security: String? = nil) -> BackupPayload {
        var p = BackupPayload(exportedAt: t0, items: [Item(id: itemID, institutionName: "Bank \(itemID)")],
                              accounts: [Account(id: account, itemID: itemID, name: "Account \(account)", kind: .depository)],
                              transactions: txns)
        if let security {
            p.securities = [Security(id: security, ticker: "TEST", name: "Test Fund")]
            p.holdings = [Holding(accountID: account, securityID: security, quantity: 1, price: 10, valueCents: 1000)]
        }
        p.snapshots = [BalanceSnapshot(accountID: account, day: DayKey(2026, 12, 1), balanceCents: 5000, source: .live)]
        return p
    }

    func joined(_ parts: BackupPayload...) -> BackupPayload {
        var out = BackupPayload(exportedAt: t0)
        for p in parts {
            out.items += p.items; out.accounts += p.accounts; out.transactions += p.transactions
            out.securities += p.securities; out.holdings += p.holdings; out.snapshots += p.snapshots
            out.categories += p.categories
            out.investmentTxns += p.investmentTxns; out.liabilities += p.liabilities; out.recurring += p.recurring
            out.historyChecks += p.historyChecks
        }
        return out
    }

    // MARK: Undo keeps banks linked since

    /// iPhone: the copy from before the first sync comes back, except a bank linked since then stays, with its rows (a
    /// bank link can't be taken back). The Mac's import that arrived with the sync goes.
    @Test func undoKeepsBanksTheIPhoneLinkedAfterTheFirstSync() {
        let before = bank("plaid-a", account: "acct-a", txns: [txn("t1", "acct-a", note: "before")])
        let copy = UndoCopy(payload: before, extras: [:], state: DeviceSyncState(deviceID: "phone-1", role: .phone),
                            savedAt: t0)

        var custom = BackupPayload(exportedAt: t0)
        custom.categories = [Category(id: "custom-gym", name: "Gym", colorHex: "#336699", kind: .spending, sortOrder: 99)]
        let current = joined(bank("plaid-a", account: "acct-a", txns: [txn("t1", "acct-a", note: "after")]),
                             bank("import:mac-1", account: "imported:mac-1", txns: [txn("t-mac", "imported:mac-1")]),
                             bank("plaid-c", account: "acct-c", txns: [txn("t-c", "acct-c", category: "custom-gym")],
                                  security: "sec-c"),
                             custom)
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.receivedItemIDs = ["import:mac-1"]
        state.firstSyncAt = t0

        let restored = DeviceSyncUndo.restoredPayload(copy, current: current, state: state)
        #expect(restored.items.map(\.id).sorted() == ["plaid-a", "plaid-c"])
        #expect(restored.transactions.first { $0.id == "t1" }?.note == "before")
        #expect(restored.transactions.map(\.id).sorted() == ["t-c", "t1"])
        #expect(restored.accounts.map(\.id).sorted() == ["acct-a", "acct-c"])
        #expect(restored.holdings.map(\.accountID) == ["acct-c"])
        #expect(restored.securities.map(\.id) == ["sec-c"])
        #expect(Set(restored.snapshots.map(\.accountID)) == ["acct-a", "acct-c"])
        // A kept row's category comes along, so nothing points at a category that's gone.
        #expect(restored.categories.contains { $0.id == "custom-gym" })
    }

    /// Undo never takes back this device's own bank data. A bank it owns keeps its item exactly as it is now (where its
    /// next refresh starts from included, so nothing delivered since is skipped), its accounts' balances, and every
    /// row: transactions that arrived since, balances, holdings, investment activity, loans, recurring and history
    /// checks. Only the edits go back: a note, a category, a hidden account, a statement balance typed in.
    @Test func undoKeepsThisDevicesOwnBankDataAsItIsNow() {
        var before = bank("plaid-a", account: "acct-a", txns: [txn("t1", "acct-a", note: "before")], security: "sec-a")
        before.items[0].transactionsCursor = "page-1"
        before.accounts[0].currentCents = 1_000
        before.snapshots.append(BalanceSnapshot(accountID: "acct-a", day: DayKey(2026, 11, 30), balanceCents: 900, source: .statement))
        // A bank this iPhone unlinked since stays unlinked: bringing it back would bring back a bank it can't refresh.
        before = joined(before, bank("plaid-gone", account: "acct-gone", txns: [txn("t-gone", "acct-gone")]))
        let copy = UndoCopy(payload: before, extras: [:], state: DeviceSyncState(deviceID: "phone-1", role: .phone),
                            savedAt: t0)

        var current = bank("plaid-a", account: "acct-a",
                           txns: [txn("t1", "acct-a", note: "after"), txn("t-new", "acct-a", note: "since")], security: "sec-a")
        current.items[0].transactionsCursor = "page-2"
        current.items[0].lastSyncAt = t0.addingTimeInterval(3_600)
        current.accounts[0].currentCents = 2_500
        current.accounts[0].isHidden = true
        current.transactions[0].amountCents = 475
        current.snapshots.append(BalanceSnapshot(accountID: "acct-a", day: DayKey(2026, 12, 2), balanceCents: 2_500, source: .live))
        current.snapshots.append(BalanceSnapshot(accountID: "acct-a", day: DayKey(2026, 11, 30), balanceCents: 950, source: .statement))
        current.holdings[0].quantity = 3
        current.investmentTxns = [InvestmentTxn(id: "inv-1", accountID: "acct-a", securityID: "sec-a", day: DayKey(2026, 12, 2),
                                                type: "buy", quantity: 2, price: 10, amountCents: 2_000)]
        current.liabilities = [Liability(accountID: "acct-a", statementCents: 300)]
        current.recurring = [BackupRecurring(itemID: "plaid-a", stream: RecurringStream(
            id: "r-1", accountID: "acct-a", merchant: "Gym", cadence: .monthly, typicalCents: 3_000,
            lastDay: DayKey(2026, 12, 1), source: .plaid))]
        current.historyChecks = [HistoryCheckResult(accountID: "acct-a", day: DayKey(2026, 12, 1), knownCents: 2_500,
                                                    rebuiltCents: 2_500, anchorSource: .live, checkedAt: t0)]
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.firstSyncAt = t0

        let restored = DeviceSyncUndo.restoredPayload(copy, current: current, state: state)
        #expect(restored.items == current.items)
        #expect(restored.items.first?.transactionsCursor == "page-2")
        #expect(restored.transactions.map(\.id).sorted() == ["t-new", "t1"])
        #expect(restored.transactions.first { $0.id == "t1" }?.amountCents == 475)
        #expect(restored.accounts.first?.currentCents == 2_500)
        #expect(restored.holdings == current.holdings)
        #expect(restored.investmentTxns == current.investmentTxns)
        #expect(restored.liabilities == current.liabilities)
        #expect(restored.recurring == current.recurring)
        #expect(restored.historyChecks == current.historyChecks)
        #expect(restored.snapshots.contains { $0.day == DayKey(2026, 12, 2) && $0.source == .live })
        // The edits go back to the copy; a row that arrived since keeps its own, as a bank linked since does.
        #expect(restored.transactions.first { $0.id == "t1" }?.note == "before")
        #expect(restored.transactions.first { $0.id == "t-new" }?.note == "since")
        #expect(restored.accounts.first?.isHidden == false)
        #expect(restored.snapshots.filter { $0.source == .statement }.map(\.balanceCents) == [900])
    }

    /// Mac: a statement imported after the first sync stays; the iPhone's banks that came with the sync go.
    @Test func undoKeepsStatementsTheMacImportedAfterTheFirstSync() {
        let before = bank("import:mac-1", account: "imported:mac-1", txns: [txn("t-mac", "imported:mac-1")])
        let copy = UndoCopy(payload: before, extras: [:], state: DeviceSyncState(deviceID: "mac-1", role: .mac), savedAt: t0)
        let current = joined(before,
                             bank("plaid-a", account: "acct-a", txns: [txn("t1", "acct-a")]),
                             bank("import:mac-2", account: "imported:mac-2", txns: [txn("t-mac-2", "imported:mac-2")]))
        var state = DeviceSyncState(deviceID: "mac-1", role: .mac)
        state.receivedItemIDs = ["plaid-a"]
        state.ownedImports = ["import:mac-1": t0, "import:mac-2": t0.addingTimeInterval(60)]
        state.firstSyncAt = t0

        let restored = DeviceSyncUndo.restoredPayload(copy, current: current, state: state)
        #expect(restored.items.map(\.id).sorted() == ["import:mac-1", "import:mac-2"])
        #expect(restored.transactions.map(\.id).sorted() == ["t-mac", "t-mac-2"])
    }

    /// An undo that didn't finish can be tried again with sync off: the copy keeps the state the undo started from
    /// (which banks and statements were this device's, and what had come from the other one). A copy saved before
    /// there was such a field still loads.
    @Test func undoCopyKeepsTheStateAnUndoStartedWith() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString).copy")
        defer { DeviceSyncUndo.delete(at: url) }
        var copy = UndoCopy(payload: bank("plaid-a", account: "acct-a", txns: []), extras: [:],
                            state: DeviceSyncState(deviceID: "mac-1", role: .mac), savedAt: t0)
        try DeviceSyncUndo.save(copy, to: url)
        #expect(try #require(DeviceSyncUndo.load(from: url)).stateBeforeUndo == nil)

        var started = DeviceSyncState(deviceID: "mac-1", role: .mac)
        started.receivedItemIDs = ["plaid-a"]
        started.ownedImports = ["import:mac-2": t0]
        copy.stateBeforeUndo = started
        try DeviceSyncUndo.save(copy, to: url)
        let loaded = try #require(DeviceSyncUndo.load(from: url))
        #expect(loaded.stateBeforeUndo?.receivedItemIDs == ["plaid-a"])
        #expect(loaded.stateBeforeUndo?.ownedImports == ["import:mac-2": t0])
    }

    // MARK: The first sync's summary

    @Test func firstSyncSummaryUsesTheSpecsWords() {
        var report = MergeReport()
        report.replacedLocalEdits = 10
        report.replacedLocalRows = 2
        #expect(DeviceSyncSummary.firstSync(report, before: BackupPayload(exportedAt: t0), after: BackupPayload(exportedAt: t0),
                                            otherDevice: "iPhone", thisDevice: "Mac")
                == "Your iPhone's version replaced 12 changes made on this Mac.")

        var one = MergeReport()
        one.replacedLocalEdits = 1
        #expect(DeviceSyncSummary.firstSync(one, before: BackupPayload(exportedAt: t0), after: BackupPayload(exportedAt: t0),
                                            otherDevice: "Mac", thisDevice: "iPhone")
                == "Your Mac's version replaced 1 change made on this iPhone.")
    }

    @Test func firstSyncSummaryNamesWhatItAddedAndLeftOut() {
        var report = MergeReport()
        report.addedBanks = ["plaid-b", "plaid-a"]
        report.droppedEdits = 2
        let after = joined(bank("plaid-a", account: "acct-a", txns: []), bank("plaid-b", account: "acct-b", txns: []))
        #expect(DeviceSyncSummary.firstSync(report, before: BackupPayload(exportedAt: t0), after: after,
                                            otherDevice: "iPhone", thisDevice: "Mac")
                == "Synced with your iPhone. Added Bank plaid-a and Bank plaid-b. 2 changes from your iPhone couldn't be read and were left out.")
    }
}
