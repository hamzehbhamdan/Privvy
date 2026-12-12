import Foundation
import Testing
@testable import MoneyCore

/// Bugs the simulation found, each pinned by a scripted run (or the smallest unit that shows it).
extension DeviceSyncSimulationTests {
    /// A budget's lines are a dictionary keyed by category, which JSON writes as an array in the dictionary's own
    /// order. The same budget built two ways compared as different data, so every merge counted as a change and the
    /// devices never went quiet.
    @Test func budgetWithSeveralLinesIsTheSameDataInAnyOrder() throws {
        let ids: [CategoryID] = [.dining, .groceries, .travel, .health, .gifts, .tech, .software, .household]
        var small: [CategoryID: Cents] = [:]
        for (i, id) in ids.enumerated() { small[id] = Cents(100 * (i + 1)) }
        var large = [CategoryID: Cents](minimumCapacity: 512)
        for (i, id) in ids.enumerated().reversed() { large[id] = Cents(100 * (i + 1)) }
        try #require(Array(small.keys) != Array(large.keys), "the two dictionaries must hold their lines in another order")
        #expect(small == large)

        func payload(_ lines: [CategoryID: Cents]) -> BackupPayload {
            BackupPayload(exportedAt: Date(timeIntervalSince1970: 0), items: [], accounts: [], transactions: [],
                          budgets: [BudgetPlan(month: MonthKey(year: 2026, month: 12), lines: lines, notes: [.dining: "Test"],
                                               createdBy: .user)])
        }
        #expect(DeviceSyncMerge.fingerprint(payload(small)) == DeviceSyncMerge.fingerprint(payload(large)))
        #expect(DeviceSyncMerge.digest(payload(small)) == DeviceSyncMerge.digest(payload(large)))
    }

    /// The store keeps a manual asset's values as snapshots of "manual:<id>" with source `.live` (`upsertManualAsset`,
    /// `setManualAssetValue`), but only `.assets` snapshots traveled, so an asset's value history stayed on the device
    /// it was entered on.
    @Test(arguments: [DeviceSyncMode.nearby, .iCloud])
    func manualAssetValuesTravelWithTheAsset(mode: DeviceSyncMode) async throws {
        let world = try await SimWorld(seed: 7, faults: .none)
        try await world.pairBoth(mode)
        try await world.roundTrip()

        let asset = ManualAsset(id: world.uuid(), name: "Test Car", valueCents: 900_000, updatedAt: world.now(world.phone))
        try await world.phone.store.upsertManualAsset(asset, day: DayKey(2026, 12, 1))
        world.advance(60)
        var revalued = asset
        revalued.valueCents = 850_000
        revalued.updatedAt = world.now(world.mac)
        for _ in 0..<2 { try await world.roundTrip() }
        try await world.mac.store.upsertManualAsset(revalued, day: DayKey(2026, 12, 5))
        for _ in 0..<2 { try await world.roundTrip() }

        let values = { (p: BackupPayload) in
            p.snapshots.filter { $0.accountID == asset.snapshotAccountID }.sorted { $0.day < $1.day }.map(\.balanceCents)
        }
        #expect(values(try await world.phone.export()) == [900_000, 850_000])
        #expect(values(try await world.mac.export()) == [900_000, 850_000])

        try await world.mac.store.deleteManualAsset(id: asset.id)
        for _ in 0..<2 { try await world.roundTrip() }
        #expect(values(try await world.phone.export()).isEmpty)
        #expect(try await world.phone.export().manualAssets.isEmpty)
    }

    /// A bundle that arrives after a newer one from the same device (a slow merge, a late delivery) is stale: it's
    /// never merged. Merged, it took the bank back to an older day (a transaction gone again) and the note just written
    /// on that transaction here went with it, for good: the next look at the data forgot the note's stamp as its row
    /// was gone.
    @Test(arguments: [DeviceSyncMode.nearby, .iCloud])
    func staleBundleNeverOverwritesNewerEdits(mode: DeviceSyncMode) async throws {
        let world = try await Self.syncedWorld(mode)
        let stale = try await world.build(world.phone).bundle
        world.advance(60)
        try await world.plaidAdd()
        for _ in 0..<2 { try await world.roundTrip() }
        let bankTxns = Set(world.bankTxns(try await world.mac.export()).map(\.id))
        let txn = try #require(bankTxns.subtracting(stale.bank.transactions.map(\.id)).sorted().first)
        world.advance(60)
        try await world.mac.store.setTransactionNote(id: txn, note: "Test note newer")

        world.note("the phone's older bundle arrives late on the Mac")
        await world.deliver(stale, to: world.mac)
        try await world.mergeArrived(world.mac)
        try await world.afterStep()
        #expect(try await world.mac.export().transactions.contains { $0.id == txn }, "the bank went back in time")

        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            #expect(try await d.export().transactions.first { $0.id == txn }?.note == "Test note newer", "\(d.label)")
        }
    }

    /// Deleting a rule or a manual asset removes it at once (a batch delete) and left the store's save counter alone,
    /// so a merge worked out before it wrote its older copy over it: the rule came back, and its deletion was lost.
    @Test func ruleOrAssetDeletedDuringAMergeStaysDeleted() async throws {
        let world = try await Self.syncedWorld(.nearby)
        let rule = Rule(matchKind: .merchantContains, matchValue: "test coffee", categoryID: .dining)
        let asset = ManualAsset(id: world.uuid(), name: "Test Car", valueCents: 500_000, updatedAt: world.now(world.phone))
        try await world.phone.store.upsertRule(rule)
        try await world.phone.store.upsertManualAsset(asset, day: DayKey(2026, 12, 1))
        for _ in 0..<2 { try await world.roundTrip() }
        #expect(try await world.mac.export().rules.contains { $0.id == rule.id })

        let counter = { StoreSaveCounter.value(world.phone.store.saveCounterKey) }
        world.advance(60)
        try await world.mac.store.setTransactionNote(id: try #require(world.bankTxns(try await world.mac.export()).first?.id),
                                                    note: "Test note")
        await world.phone.landEditBeforeNextWrite { store in
            let before = StoreSaveCounter.value(store.saveCounterKey)
            try await store.deleteRule(id: rule.id)
            try await store.deleteManualAsset(id: asset.id)
            #expect(StoreSaveCounter.value(store.saveCounterKey) > before, "a deletion is a change")
        }
        let start = counter()
        try await world.roundTrip()
        #expect(counter() > start)
        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            let p = try await d.export()
            #expect(!p.rules.contains { $0.id == rule.id }, "\(d.label) has the rule back")
            #expect(!p.manualAssets.contains { $0.id == asset.id }, "\(d.label) has the asset back")
        }
    }

    /// A backup restored on the device that owns an item made after the backup (on the iPhone a bank linked or a
    /// statement imported since; on a Mac a statement) drops it there without a removal: the owner stopped sending it,
    /// and the other device kept its copy for good.
    @Test(arguments: [DeviceSyncMode.nearby, .iCloud], [DeviceRole.phone, .mac])
    func restoringABackupOnTheOwnerRemovesWhatItNoLongerHolds(mode: DeviceSyncMode, side: DeviceRole) async throws {
        let world = try await Self.syncedWorld(mode)
        let owner = side == .phone ? world.phone : world.mac
        await owner.setBackup(try await owner.export())
        if side == .phone { try await world.linkBank() }
        try await world.importNew(owner)
        for _ in 0..<2 { try await world.roundTrip() }
        let after = Self.itemIDs(try await owner.export()).subtracting(Self.itemIDs(try #require(await owner.backup)))
        try #require(after.count == (side == .phone ? 2 : 1))
        #expect(after.isSubset(of: Self.itemIDs(try await world.other(owner).export())))

        try await world.restoreBackup(owner)
        try await world.afterStep()
        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            #expect(Self.itemIDs(try await d.export()).isDisjoint(with: after), "\(d.label) still holds \(after.sorted())")
        }
    }

    /// The stale check alone: only a bundle from the device it syncs with, in the session last merged, made before
    /// the newest merged from it. The same bundle again (a duplicate) and any other session are merged as usual.
    @Test func staleIsOnlyAnOlderBundleOfTheSessionLastMerged() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var s = DeviceSyncState(deviceID: "mac-1", role: .mac)
        s.peerDeviceID = "phone-1"
        s.peerSessionID = "session-a"
        s.peerBundleAt = t
        func bundle(_ device: String, _ session: String?, _ at: Date) -> DeviceSyncBundle {
            DeviceSyncBundle(deviceID: device, role: .phone, createdAt: at, owned: [:],
                             bank: BankData(items: [], accounts: [], transactions: [], snapshots: [], holdings: [],
                                            securities: [], investmentTxns: [], recurring: [], liabilities: []),
                             edits: [], removals: [], sessionID: session)
        }
        let older = bundle("phone-1", "session-a", t.addingTimeInterval(-1))
        #expect(DeviceSyncPolicy.isStale(older, state: s))
        #expect(!DeviceSyncPolicy.isStale(bundle("phone-1", "session-a", t), state: s))
        #expect(!DeviceSyncPolicy.isStale(bundle("phone-1", "session-b", t.addingTimeInterval(-1)), state: s))
        #expect(!DeviceSyncPolicy.isStale(bundle("phone-1", nil, t.addingTimeInterval(-1)), state: s))
        #expect(!DeviceSyncPolicy.isStale(bundle("phone-2", "session-a", t.addingTimeInterval(-1)), state: s))
        #expect(DeviceSyncPolicy.pickBundle([older], state: s, newestWhenUnbound: false) == nil)
        #expect(!DeviceSyncPolicy.isStale(older, state: s.startingOver()))
    }

    /// Found by `differentOrdersConverge` (seed 3843622993515): the Mac adds a statement balance on a bank account
    /// while the iPhone unlinks that bank. When the iPhone merges first, the balance arrived as a row for an account
    /// it no longer has, and stayed on both for good; when the Mac merges first, it's gone with the bank. A statement
    /// balance is a field of its account: without the account it isn't applied, as a note without its transaction.
    @Test(arguments: modes)
    func statementBalanceOnAnUnlinkedBankGoesWithIt(mode: DeviceSyncMode) async throws {
        let world = try await Self.syncedWorld(mode)
        let p = try await world.phone.export()
        let bank = try #require(world.bankIDs(p).first)
        let account = try #require(p.accounts.first { $0.itemID == bank }?.id)
        try await world.mac.store.upsertSnapshots([BalanceSnapshot(accountID: account, day: DayKey(2026, 12, 2),
                                                                   balanceCents: 65_100, source: .statement)])
        _ = try await world.build(world.mac)
        try await world.phone.store.deleteItem(id: bank)
        await world.recordRemoval(world.phone, bank)
        world.macMergesFirst = false
        world.iCloudMacFirst = false
        if mode == .iCloud {
            // The Mac's bundle with the balance reaches the iPhone before the iPhone's removal reaches the Mac.
            try await world.iCloudCycle(world.mac, fetch: false)
            world.flushCloud()
        }
        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            let held = try await d.export()
            let accounts = Set(held.accounts.map(\.id))
            let orphans = held.snapshots.filter { !$0.accountID.hasPrefix("manual:") && !accounts.contains($0.accountID) }
            #expect(orphans.isEmpty, "\(d.label) holds balances of accounts it doesn't have: \(orphans.map(\.accountID))")
        }
    }

    /// I1 (review of 10a): both devices hold "test coffee -> Dining" under their own IDs before the first sync. The Mac
    /// uploads, then changes its rule to Groceries (stamped, its next upload still waiting). The iPhone's first sync
    /// merges the older bundle and folds the Mac's rule into its own. That fold must not beat the later edit: it's
    /// stamped just after the rule's stamp it saw, never "now". The Mac's rule ends on both, with Groceries.
    @Test func firstSyncRuleFoldNeverLosesALaterRuleEdit() async throws {
        let world = try await SimWorld(seed: 51, faults: .none)
        try await world.linkBank()
        let phoneRule = Rule(matchKind: .merchantContains, matchValue: "test coffee", categoryID: .dining)
        var macRule = Rule(matchKind: .merchantContains, matchValue: "test coffee", categoryID: .dining)
        try await world.phone.store.upsertRule(phoneRule)
        try await world.mac.store.upsertRule(macRule)
        try await world.pairBoth(.iCloud)

        try await world.iCloudCycle(world.mac, fetch: false)
        world.advance(60)
        macRule.categoryID = .groceries
        try await world.mac.store.upsertRule(macRule)
        _ = try await world.build(world.mac)
        world.advance(60)
        try await world.iCloudCycle(world.phone)

        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            let rules = try await d.export().rules
            #expect(rules.first { $0.id == macRule.id }?.categoryID == .groceries, "\(d.label) lost the Mac's later edit")
            #expect(rules.first { $0.id == phoneRule.id }?.categoryID == .dining, "\(d.label)")
        }
    }

    /// The other half of I1: with no later edit, the fold still holds on both, whichever side merges first.
    @Test(arguments: [true, false])
    func firstSyncFoldsExactDuplicateRulesToTheiPhonesCopy(macFirst: Bool) async throws {
        let world = try await SimWorld(seed: 52, faults: .none)
        try await world.linkBank()
        let phoneRule = Rule(matchKind: .merchantContains, matchValue: "test coffee", categoryID: .dining)
        let macRule = Rule(matchKind: .merchantContains, matchValue: "Test Coffee", categoryID: .dining)
        try await world.phone.store.upsertRule(phoneRule)
        try await world.mac.store.upsertRule(macRule)
        try await world.pairBoth(.nearby)
        world.macMergesFirst = macFirst
        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            #expect(try await d.export().rules.filter { $0.matchValue.lowercased() == "test coffee" }.map(\.id) == [phoneRule.id],
                    "\(d.label)")
        }
    }

    /// I2 (review of 10a): quiescence is "two clean round trips in a row". A sync that keeps changing (here, an edit in
    /// every round) never gets there, and that fails the run, naming the seed, rather than checking a state still
    /// moving.
    @Test func quiescenceThatNeverSettlesFailsTheRun() async throws {
        let world = try await Self.syncedWorld(.nearby, seed: 53)
        let txn = try #require(world.bankTxns(try await world.phone.export()).first?.id)
        var round = 0
        let phone = world.phone
        world.duringQuiescence = {
            round += 1
            try await phone.store.setTransactionNote(id: txn, note: "Test note \(round)")
        }
        do {
            try await world.quiesce()
            Issue.record("quiescence was reported though every round changed something")
        } catch let v as SimViolation {
            #expect(v.description.contains("seed 53") && v.description.contains("didn't settle"), "\(v.description.prefix(200))")
        }
        world.duringQuiescence = nil
        try await world.quiesce()
        try await world.checkConverged()
    }

    /// I3 (review of 10a): applying a bundle twice is checked on the realistic duplicate, the first one again, after
    /// whatever this device did since. A "duplicate" that isn't one (it carries a newer edit) changes the data on that
    /// first delivery again, and is caught there.
    @Test func applyingABundleAgainIsCheckedOnTheFirstDuplicate() async throws {
        let world = try await Self.syncedWorld(.nearby, seed: 54)
        let mac = world.mac
        var forged = try #require(world.lastMerged[mac.label])
        var p = try await world.phone.export()
        let i = try #require(p.transactions.firstIndex { world.bankTxns(p).map(\.id).contains($0.id) })
        p.transactions[i].note = "Test note forged"
        let key = EditKeys.txnNote(p.transactions[i].id)
        let value = try #require(EditKeys.extract(p)[key])
        forged.edits.append(EditRecord(key: key, value: value,
                                       stamp: SyncStamp(editedAt: world.now(world.phone).addingTimeInterval(5),
                                                        deviceID: world.phone.deviceID, valueHash: EditKeys.hash(value))))
        world.lastMerged[mac.label] = forged
        do {
            try await world.applyTwice(mac)
            Issue.record("a bundle that changed the data on its first delivery again passed as a duplicate")
        } catch let v as SimViolation {
            #expect(v.description.contains("changed the data"), "\(v.description.prefix(200))")
        }
    }

    // MARK: Fix round 1: found by the soak

    /// S4 (soak, seed 217663733061; ruled, pinned as a known issue like F7): the iPhone uploads "test grocer -> Dining",
    /// then changes it to Transport (its next upload still waiting). The Mac holds its own "test grocer -> Dining".
    /// Merging the older upload first, the Mac folds its rule into a copy of the iPhone's that is already out of date;
    /// merged the other way, the two are never duplicates and nothing folds. Either way the iPhone's later edit
    /// survives and both devices converge; only whether the Mac's stale duplicate is folded differs by order. The Mac's
    /// rule is a known issue when the Mac merges first, so this test fails (the issue isn't recorded) once it's fixed.
    @Test(arguments: [true, false])
    func firstSyncFoldsRulesByTheiPhonesRulesAsTheyAreNow(macFirst: Bool) async throws {
        let world = try await SimWorld(seed: 55, faults: .none)
        try await world.linkBank()
        var phoneRule = Rule(matchKind: .merchantContains, matchValue: "test grocer", categoryID: .dining)
        let macRule = Rule(matchKind: .merchantContains, matchValue: "test grocer", categoryID: .dining)
        try await world.phone.store.upsertRule(phoneRule)
        try await world.mac.store.upsertRule(macRule)
        try await world.pairBoth(.iCloud)

        // The iPhone's first cycle finds nothing of the Mac's. Its upload lands late (CloudKit retrying it), so the Mac
        // merges it first only if it lands before the Mac's first cycle.
        world.faults.delayUpload = 1
        try await world.iCloudCycle(world.phone)
        world.faults.delayUpload = 0
        world.advance(60)
        phoneRule.categoryID = .transport
        try await world.phone.store.upsertRule(phoneRule)
        _ = try await world.build(world.phone)
        world.advance(60)
        if macFirst {
            world.flushCloud()
            try await world.iCloudCycle(world.mac)
        } else {
            try await world.iCloudCycle(world.mac)
            world.flushCloud()
            try await world.iCloudCycle(world.phone)
        }

        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            let rules = try await d.export().rules
            #expect(rules.first { $0.id == phoneRule.id }?.categoryID == .transport, "\(d.label)")
            let macRuleKept = rules.first { $0.id == macRule.id }?.categoryID == .dining
            if macFirst {
                withKnownIssue("S4: a rule folded by an out-of-date copy of the rule it folds into folds by delivery order") {
                    #expect(macRuleKept, "\(d.label) lost the Mac's rule")
                }
            } else {
                #expect(macRuleKept, "\(d.label) lost the Mac's rule")
            }
        }
    }

    /// Soak, seed 2357138962875: the Mac's rule points at its "Test Pets", which folds into the iPhone's. The iPhone
    /// folds first, then deletes the rule. The Mac, merging the iPhone's older upload, pointed the rule at the iPhone's
    /// "Test Pets" stamped now, which beat the deletion and brought the rule back on both. A rule the fold points
    /// elsewhere is stamped just after the stamp the fold saw, so the later deletion wins.
    @Test func firstSyncCategoryFoldNeverBringsBackARuleDeletedLater() async throws {
        let world = try await SimWorld(seed: 56, faults: .none)
        try await world.linkBank()
        let pets = { (id: String, name: String) in
            MoneyCore.Category(id: CategoryID(id), name: name, colorHex: "#336699", kind: .spending, sortOrder: 101)
        }
        try await world.phone.store.setCategories(try await world.phone.export().categories + [pets("custom-phone", "Test Pets")])
        try await world.mac.store.setCategories(try await world.mac.export().categories + [pets("custom-mac", "TEST PETS")])
        let rule = Rule(matchKind: .merchantContains, matchValue: "test coffee", categoryID: CategoryID("custom-mac"))
        try await world.mac.store.upsertRule(rule)
        try await world.pairBoth(.iCloud)

        // The Mac's first cycle finds nothing of the iPhone's; the iPhone's uploads before it merges the Mac's.
        try await world.iCloudCycle(world.mac)
        try await world.iCloudCycle(world.phone)
        #expect(try await world.phone.export().rules.first { $0.id == rule.id }?.categoryID == CategoryID("custom-phone"))
        world.advance(60)
        try await world.phone.store.deleteRule(id: rule.id)
        _ = try await world.build(world.phone)
        world.advance(60)
        try await world.iCloudCycle(world.mac)

        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            #expect(try await d.export().rules.contains { $0.id == rule.id } == false, "\(d.label) brought the deleted rule back")
        }
    }

    /// Soak, seed 2704870048612: the Mac turned sync off and on and showed a new code; the iPhone followed it into
    /// fresh records but kept the session, and with them forgot how late it had dated its bundles. Its next bundles
    /// were dated before the one the Mac had merged, so the Mac took them as late and merged none: a rule edited on the
    /// Mac while off stayed different on each. (Here the iPhone tried to sync a few times within one millisecond; in
    /// life its bundles run ahead of its clock when the Mac's clock is ahead, for as long as the Mac's clock is.) A
    /// session's bundles keep growing through a start-over that keeps the session.
    @Test func followingAStartOverKeepsTheBundlesInOrder() async throws {
        let world = try await SimWorld(seed: 57, faults: .none)
        try await world.linkBank()
        let rule = Rule(matchKind: .merchantContains, matchValue: "test coffee", categoryID: .dining)
        try await world.mac.store.upsertRule(rule)
        try await world.pairBoth(.nearby)
        for _ in 0..<2 { try await world.roundTrip() }

        await world.markEvent()
        try await world.turnOff(world.mac, removeSyncedBanks: false)
        var edited = rule
        edited.categoryID = .travel
        try await world.mac.store.upsertRule(edited)
        world.advance(30)
        try await world.turnOn(world.mac, .nearby)
        await world.markEvent()
        await world.newCode(world.mac)
        // The iPhone tries meanwhile (the Mac's old code no longer lets it in): each try dates a bundle.
        for _ in 0..<3 { _ = try await world.build(world.phone) }
        try await world.scan(world.phone, world.mac)

        try await world.quiesce()
        try await world.checkConverged()
        let phoneBundle = try await world.build(world.phone).bundle
        let macState = await world.mac.loadState()
        #expect(!DeviceSyncPolicy.isStale(phoneBundle, state: macState), "the Mac takes the iPhone's next bundle as late")
    }

    /// I3 with a restore: the iPhone restores a backup from before the Mac's statement import reached it, then gets the
    /// Mac's last bundle again. The import is the Mac's (its owner's), so it comes back, as with any bundle from the Mac
    /// ("absence never deletes"). Nothing else changes, and the delivery after that changes nothing at all.
    @Test func aDuplicateAfterARestoreBringsBackOnlyTheSendersItems() async throws {
        let world = try await SimWorld(seed: 58, faults: .none)
        try await world.linkBank()
        try await world.pairBoth(.nearby)
        for _ in 0..<2 { try await world.roundTrip() }
        await world.phone.setBackup(try await world.phone.export())
        try await world.importNew(world.mac)
        for _ in 0..<2 { try await world.roundTrip() }
        let macImports = Set(try await world.mac.export().items.filter(\.isImported).map(\.id))
        let phoneItems = { Set(try await world.phone.export().items.map(\.id)) }
        let synced = try await phoneItems()
        #expect(!macImports.isEmpty && macImports.isSubset(of: synced))

        try await world.restoreBackup(world.phone)
        let restored = try await phoneItems()
        #expect(macImports.isDisjoint(with: restored))
        try await world.applyTwice(world.phone)
        let again = try await phoneItems()
        #expect(macImports.isSubset(of: again))
        try await world.quiesce()
        try await world.checkConverged()
    }
}
