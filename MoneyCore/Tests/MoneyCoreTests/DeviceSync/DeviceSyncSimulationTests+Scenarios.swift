import Foundation
import Testing
@testable import MoneyCore

/// The named cases: random runs under heavier faults or another order, and scripted runs of one situation each.
extension DeviceSyncSimulationTests {
    static let modes: [DeviceSyncMode] = [.nearby, .iCloud]

    // MARK: Random runs

    /// Three times the usual losses: exchanges cut short, bundles never merged, uploads landing late and out of
    /// order, and every bundle merged twice now and then (`applyTwice`). Once faults stop, both still converge.
    @Test(arguments: seeds(100, salt: 2))
    func lostAndDuplicatedBundlesStillConverge(seed: UInt64) async throws {
        try await Self.run(seed, steps: 40, faults: SimWorld.Faults(dropExchange: 0.25, loseDelivery: 0.25, delayUpload: 0.6,
                                                                    editDuringMerge: 0.15))
    }

    /// The same history, then the rest in two orders (on Nearby the Mac merges first or second; on iCloud the Mac's
    /// cycle comes first or second): both end with the same data.
    @Test(arguments: seeds(75, salt: 3))
    func differentOrdersConverge(seed: UInt64) async throws {
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        do {
            let (a, b) = try await Self.endsInTwoOrders(seed)
            let da = try await a.convergedData(), db = try await b.convergedData()
            for table in Set(da.keys).union(db.keys).sorted() where da[table] != db[table] {
                let onlyA = (da[table] ?? []).filter { !(db[table] ?? []).contains($0) }.prefix(3)
                let onlyB = (db[table] ?? []).filter { !(da[table] ?? []).contains($0) }.prefix(3)
                throw b.fail("the two orders end with different \(table).\n iPhone first: \(Array(onlyA))\n Mac first: \(Array(onlyB))")
            }
            let ea = await a.phone.extras, eb = await b.phone.extras
            if ea != eb { throw b.fail("the two orders end with different extras") }
        } catch let v as SimViolation {
            Issue.record(Comment(rawValue: v.description))
        }
    }

    /// A seed's first 30 steps, then the world copied and the rest run in two orders, each to quiescence and its
    /// checks: the iPhone first in one, the Mac first in the other.
    static func endsInTwoOrders(_ seed: UInt64, categoryEditor: Bool = false) async throws -> (iPhoneFirst: SimWorld, macFirst: SimWorld) {
        let a = try await SimWorld(seed: seed)
        a.categoryEditor = categoryEditor
        try await a.setUp()
        for _ in 0..<30 { try await a.randomStep() }
        let b = try await SimWorld(forkOf: a)
        a.macMergesFirst = false
        b.macMergesFirst = true
        b.iCloudMacFirst = true
        for w in [a, b] {
            try await w.quiesce()
            try await w.checkConverged()
        }
        return (a, b)
    }

    /// F7, ruled and pinned. The first sync folds same-named custom categories once on each side, from what that merge
    /// sees, stamped then (`collapseFirstSyncDuplicates`). The app can't add or rename a category, so this can't
    /// happen today. With an editor, a category added or renamed around a first sync folds or not by delivery order,
    /// and a rename can be lost (seed 591939176490). These are the three seeds that showed it, with the old random
    /// op. Each order still converges on its own; only the comparison of the two orders is a known issue, so this
    /// test fails (the known issue isn't recorded) once the fold is fixed and the editor can land. Seed 3657812489685
    /// ends the same in both orders since an iCloud cycle sends nothing before its transport has fetched, as the app's
    /// does; it's checked as such.
    @Test(arguments: f7Seeds)
    func firstSyncFoldDependsOnOrderWhenCategoriesCanBeRenamed(seed: UInt64) async throws {
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        do {
            let (a, b) = try await Self.endsInTwoOrders(seed, categoryEditor: true)
            let da = try await a.convergedData(), db = try await b.convergedData()
            let folded = Self.f7Tables[seed] ?? []
            for table in Set(da.keys).union(db.keys).sorted() {
                if folded.contains(table) {
                    withKnownIssue("F7: a category added or renamed around a first sync folds by delivery order") {
                        #expect(da[table] == db[table], "\(table)")
                    }
                } else {
                    #expect(da[table] == db[table], "\(table)")
                }
            }
            let ea = await a.phone.extras, eb = await b.phone.extras
            #expect(ea == eb)
        } catch let v as SimViolation {
            Issue.record(Comment(rawValue: v.description))
        }
    }

    /// Without an editor, custom categories come from the start (and from backups): every device starts with some,
    /// never two of one name on one device, and some names on both the iPhone and the Mac, so the first sync folds.
    @Test func randomRunsStartWithCustomCategoriesTheFirstSyncFolds() async throws {
        var shared = 0
        for seed in Self.seeds(20, salt: 4) {
            let world = try await SimWorld(seed: seed)
            try await world.setUp()
            let fold = { (c: MoneyCore.Category) in c.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            let builtIn = Set(Category.seed.map(\.id))
            var names: [String: Set<String>] = [:]
            for d in world.phones + world.macs {
                let custom = try await d.export().categories.filter { !builtIn.contains($0.id) }
                #expect(Set(custom.map(fold)).count == custom.count, "seed \(seed): \(d.label) holds two of one name")
                names[d.label] = Set(custom.map(fold))
            }
            #expect(names.values.contains { !$0.isEmpty }, "seed \(seed): no custom categories")
            if !(names["iPhone A"] ?? []).isDisjoint(with: names["Mac A"] ?? []) { shared += 1 }
        }
        #expect(shared >= 5, "only \(shared) of 20 seeds start with a name on both the iPhone and the Mac")
    }

    /// Without an editor, every device also starts with a rule for one merchant all of them share, often with the same
    /// category, so the first sync folds rules too and the order check covers it (fix round 1, I1).
    @Test func randomRunsStartWithSameMerchantRulesTheFirstSyncFolds() async throws {
        var exact = 0
        for seed in Self.seeds(20, salt: 4) {
            let world = try await SimWorld(seed: seed)
            try await world.setUp()
            let phoneRules = try await world.phone.export().rules, macRules = try await world.mac.export().rules
            let match = { (r: Rule) in "\(r.matchKind.rawValue) \(r.matchValue.lowercased())" }
            let shared = Set(phoneRules.map(match)).intersection(macRules.map(match))
            #expect(!shared.isEmpty, "seed \(seed): no rule for one merchant on both")
            let same = { (r: Rule) in "\(match(r)) \(r.categoryID.rawValue)" }
            if !Set(phoneRules.map(same)).isDisjoint(with: macRules.map(same)) { exact += 1 }
        }
        #expect(exact >= 5, "only \(exact) of 20 seeds start with the same rule on the iPhone and the Mac")
    }

    static let f7Seeds: [UInt64] = [591_939_176_490, 2_797_775_300_529, 3_657_812_489_685]
    /// What differs between the two orders on each, today.
    static let f7Tables: [UInt64: Set<String>] = [
        591_939_176_490: ["categories"],
        2_797_775_300_529: ["categories"],
    ]

    // MARK: Time

    /// One clock minutes ahead, the other minutes behind: an edit made after seeing the other device's still wins,
    /// even though its clock reads earlier. Each way round, on each transport.
    @Test(arguments: modes, [true, false])
    func clockSkewNeverLosesAnEdit(mode: DeviceSyncMode, macAhead: Bool) async throws {
        let world = try await Self.syncedWorld(mode)
        let (ahead, behind) = macAhead ? (world.mac, world.phone) : (world.phone, world.mac)
        world.skews[ahead.label] = 300
        world.skews[behind.label] = -300
        let txn = try #require(world.bankTxns(try await world.phone.export()).first?.id)
        let rule = Rule(matchKind: .merchantContains, matchValue: "test grocer", categoryID: .groceries)

        try await ahead.store.setTransactionNote(id: txn, note: "Test note ahead")
        try await ahead.store.upsertRule(rule)
        for _ in 0..<2 { try await world.roundTrip() }
        world.advance(60)
        // A minute later by the true time, but nine minutes earlier by its own clock.
        try await behind.store.setTransactionNote(id: txn, note: "Test note behind")
        var edited = rule
        edited.categoryID = .household
        try await behind.store.upsertRule(edited)
        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            let p = try await d.export()
            #expect(p.transactions.first { $0.id == txn }?.note == "Test note behind", "\(d.label)")
            #expect(p.rules.first { $0.id == rule.id }?.categoryID == .household, "\(d.label)")
        }
    }

    /// Both devices change the same fields at the very same moment, neither having seen the other's change: the
    /// iPhone's values win, on both.
    @Test(arguments: modes)
    func equalTimestampsBreakTowardTheiPhone(mode: DeviceSyncMode) async throws {
        let world = try await Self.syncedWorld(mode)
        let txn = try #require(world.bankTxns(try await world.phone.export()).first?.id)
        world.advance(60)
        try await world.phone.store.setTransactionNote(id: txn, note: "Test note iPhone")
        try await world.mac.store.setTransactionNote(id: txn, note: "Test note Mac")
        await world.phone.editExtras { $0.settings.monthsBack = 7 }
        await world.mac.editExtras { $0.settings.monthsBack = 9 }
        let key = EditKeys.txnNote(txn)
        let p = try await world.build(world.phone).state.stamps.stamps[key]
        let m = try await world.build(world.mac).state.stamps.stamps[key]
        #expect(p?.editedAt == m?.editedAt && p?.editedAt == world.clock, "the two stamps aren't the same time")

        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            #expect(try await d.export().transactions.first { $0.id == txn }?.note == "Test note iPhone", "\(d.label)")
        }
        #expect(await world.mac.extras == world.phone.extras)
    }

    // MARK: Deletions

    /// One device deletes a rule and a category while the other changes them, neither having seen the other: the
    /// later of the two holds on both, whichever it is.
    @Test(arguments: modes, [true, false])
    func deleteVersusEditOnOtherDeviceResolvesTheSameEverywhere(mode: DeviceSyncMode, deleteIsLater: Bool) async throws {
        let world = try await Self.syncedWorld(mode)
        let rule = Rule(matchKind: .merchantContains, matchValue: "test books", categoryID: .shopping)
        let pets = Category(id: CategoryID("custom-test-pets"), name: "Test Pets", colorHex: "#336699", kind: .spending,
                            sortOrder: 100)
        try await world.phone.store.upsertRule(rule)
        try await world.phone.store.setCategories(try await world.phone.export().categories + [pets])
        for _ in 0..<2 { try await world.roundTrip() }

        func delete() async throws {
            try await world.phone.store.deleteRule(id: rule.id)
            try await world.phone.store.setCategories(try await world.phone.export().categories.filter { $0.id != pets.id })
            _ = try await world.build(world.phone)
        }
        func edit() async throws {
            var r = rule
            r.categoryID = .gifts
            try await world.mac.store.upsertRule(r)
            var list = try await world.mac.export().categories
            if let i = list.firstIndex(where: { $0.id == pets.id }) { list[i].name = "Test Garden" }
            try await world.mac.store.setCategories(list)
            _ = try await world.build(world.mac)
        }
        world.advance(30)
        if deleteIsLater { try await edit() } else { try await delete() }
        world.advance(30)
        if deleteIsLater { try await delete() } else { try await edit() }

        try await world.quiesce()
        try await world.checkConverged()
        for d in [world.phone, world.mac] {
            let p = try await d.export()
            if deleteIsLater {
                #expect(!p.rules.contains { $0.id == rule.id } && !p.categories.contains { $0.id == pets.id }, "\(d.label)")
            } else {
                #expect(p.rules.first { $0.id == rule.id }?.categoryID == .gifts, "\(d.label)")
                #expect(p.categories.first { $0.id == pets.id }?.name == "Test Garden", "\(d.label)")
            }
        }
    }

    /// A bank leaves the Mac only through the iPhone's removal: a bundle that just lacks it changes nothing there;
    /// unlinking it on the iPhone (which records the removal) takes it off the Mac.
    @Test(arguments: modes)
    func bankUnlinkedOnPhoneDisappearsOnMacOnlyThroughRemovalStamp(mode: DeviceSyncMode) async throws {
        let world = try await Self.syncedWorld(mode)
        try await world.linkBank()
        for _ in 0..<2 { try await world.roundTrip() }
        let banks = world.bankIDs(try await world.phone.export())
        let onMac = Self.itemIDs(try await world.mac.export())
        try #require(banks.count == 2 && Set(banks).isSubset(of: onMac))

        // A bundle without the second bank and no removal of it (half loaded, or from a phone that lost it).
        var lacking = try await world.build(world.phone).bundle
        let gone = banks[1], accounts = Set(lacking.bank.accounts.filter { $0.itemID == gone }.map(\.id))
        lacking.owned[gone] = nil
        lacking.bank.items.removeAll { $0.id == gone }
        lacking.bank.accounts.removeAll { $0.itemID == gone }
        lacking.bank.transactions.removeAll { accounts.contains($0.accountID) }
        lacking.bank.snapshots.removeAll { accounts.contains($0.accountID) }
        await world.deliver(lacking, to: world.mac)
        try await world.mergeArrived(world.mac)
        #expect(Self.itemIDs(try await world.mac.export()).contains(gone), "a bank left the Mac without a removal")

        // Unlinked on the iPhone: its removal travels, and the Mac lets the bank go.
        try await world.phone.store.deleteItem(id: banks[0])
        await world.recordRemoval(world.phone, banks[0])
        try await world.quiesce()
        try await world.checkConverged()
        #expect(!Self.itemIDs(try await world.mac.export()).contains(banks[0]))
        let removal = try #require(await world.mac.saved?.removals[banks[0]])
        #expect(removal.deviceID == world.phone.deviceID && removal.isByOwner)
        #expect(Self.itemIDs(try await world.mac.export()).contains(gone))
    }

    // MARK: Ownership

    /// Everything the iPhone can do, one after another, each followed by a sync: the Mac's own statements are still
    /// on the Mac after every iPhone bundle, and back on the iPhone in the end.
    @Test(arguments: modes)
    func macImportsSurviveEveryPhoneBundle(mode: DeviceSyncMode) async throws {
        let world = try await Self.syncedWorld(mode)
        try await world.importNew(world.mac)
        for _ in 0..<2 { try await world.roundTrip() }
        let macImports = Set(try await world.mac.export().items.map(\.id).filter { $0.hasPrefix("import:mac-a") })
        try #require(macImports.count == 2)
        let phone = world.phone
        func onAgain() async throws {
            await world.markEvent()
            try await world.turnOn(phone, mode)
            try await world.pairUp()
        }
        let steps: [(String, () async throws -> Void)] = [
            ("new transactions", { try await world.plaidAdd() }),
            ("changed amounts", { try await world.plaidModify() }),
            ("transactions removed by the bank", { try await world.plaidRemove() }),
            ("a backup saved", { await phone.setBackup(try await phone.export()) }),
            ("a bank linked", { try await world.linkBank() }),
            ("a bank unlinked", { try await world.unlinkBank() }),
            ("a statement imported", { try await world.importNew(phone) }),
            ("the backup restored", { try await world.restoreBackup(phone) }),
            ("a relaunch", { try await world.relaunch(phone) }),
            ("sync off and on", { try await world.turnOff(phone, removeSyncedBanks: false); try await onAgain() }),
            ("sync off, removing the Mac's data, and on", {
                try await world.turnOff(phone, removeSyncedBanks: true)
                try await onAgain()
            }),
            ("the first sync undone, and sync on", { try await world.undoFirstSync(phone); try await onAgain() }),
            ("all data deleted, and sync on", { try await world.deleteAllData(phone); try await onAgain() }),
        ]
        for (what, action) in steps {
            world.step += 1
            world.note("the iPhone: \(what)")
            try await action()
            try await world.afterStep()
            for _ in 0..<2 { try await world.roundTrip() }
            #expect(macImports.isSubset(of: Self.itemIDs(try await world.mac.export())), "after \(what)")
        }
        try await world.quiesce()
        try await world.checkConverged()
        #expect(macImports.isSubset(of: Self.itemIDs(try await world.phone.export())))
    }

    /// Both devices made "Test Pets" (one with a trailing space) and the same rule before their first sync: one
    /// category and one rule remain on both, the iPhone's; the Mac's rows follow it. Later syncs and a second first
    /// sync (sync off and on) change nothing more.
    @Test(arguments: modes)
    func firstSyncWithOverlappingCategoriesCollapsesDuplicatesOnce(mode: DeviceSyncMode) async throws {
        let world = try await SimWorld(seed: 31, faults: .none)
        try await world.linkBank()
        try await world.importNew(world.mac)
        let mine = Category(id: CategoryID("custom-phone-pets"), name: "Test Pets", colorHex: "#336699", kind: .spending,
                            sortOrder: 100)
        let theirs = Category(id: CategoryID("custom-mac-pets"), name: "test pets ", colorHex: "#993366", kind: .spending,
                              sortOrder: 101)
        try await world.phone.store.setCategories(try await world.phone.export().categories + [mine])
        try await world.mac.store.setCategories(try await world.mac.export().categories + [theirs])
        try await world.phone.store.upsertRule(Rule(matchKind: .merchantContains, matchValue: "test gym", categoryID: mine.id))
        try await world.mac.store.upsertRule(Rule(matchKind: .merchantContains, matchValue: "test gym", categoryID: theirs.id))
        let macRow = try #require(try await world.mac.export().transactions.first { $0.id.hasPrefix("imp:") }?.id)
        try await world.mac.store.setTransactionCategory(id: macRow, categoryID: theirs.id, note: nil)

        try await world.pairBoth(mode)
        try await world.quiesce()
        try await world.checkConverged()
        func check(_ when: String) async throws {
            for d in [world.phone, world.mac] {
                let p = try await d.export()
                let pets = p.categories.filter { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == "test pets" }
                #expect(pets.map(\.id) == [mine.id], "\(d.label) \(when)")
                #expect(p.rules.filter { $0.matchValue == "test gym" }.map(\.categoryID) == [mine.id], "\(d.label) \(when)")
                #expect(p.transactions.first { $0.id == macRow }?.categoryID == mine.id, "\(d.label) \(when)")
            }
        }
        try await check("after the first sync")
        let settled = try await world.convergedData()

        await world.markEvent()
        for d in [world.phone, world.mac] { try await world.turnOff(d, removeSyncedBanks: false) }
        try await world.quiesce()
        try await world.checkConverged()
        try await check("after a second first sync")
        // The second first sync found nothing more to fold: the data is what the first one left.
        let again = try await world.convergedData()
        for table in Set(settled.keys).union(again.keys).sorted() {
            #expect(settled[table] == again[table], "\(table) changed in the second first sync")
        }
    }

    // MARK: Size

    /// 10,000 transactions on the iPhone: its bundle made, sent and merged on the Mac, and the Mac's reply merged
    /// back, all in under 10 seconds in a debug build.
    @Test func tenThousandTransactionsSyncWithinBudget() async throws {
        // Timed alone: the random runs wait while it holds every slot.
        await SimSlots.shared.enterAll()
        defer { Task { await SimSlots.shared.leaveAll() } }
        let world = try await SimWorld(seed: 41, faults: .none)
        let item = Item(id: "plaid-iphone-a-big", institutionID: "ins_test", institutionName: "Test Bank", status: .ok,
                        lastSyncAt: world.clock, historyComplete: true)
        try await world.phone.store.upsertItem(item)
        try await world.phone.store.upsertAccounts([Account(id: "acct-big-1", itemID: item.id, name: "Test Checking",
                                                            kind: .depository, subtype: "checking", currentCents: 100_000,
                                                            balanceAsOf: world.clock)])
        let txns = (0..<10_000).map { i in
            Transaction(id: "txn-big-\(i)", accountID: "acct-big-1", day: DayKey(2026, 1 + i % 12, 1 + i % 28),
                        amountCents: Cents(100 + i % 9_000), name: Self.bigMerchants[i % Self.bigMerchants.count],
                        pfcPrimary: "GENERAL_MERCHANDISE", categoryID: .shopping, categorySource: .plaid)
        }
        try await world.phone.store.applyTransactionSync(itemID: item.id, added: txns, modified: [], removedIDs: [],
                                                         nextCursor: SimSecrets.cursor(1))
        try await world.importNew(world.mac)
        try await world.turnOn(world.phone, .nearby)
        try await world.turnOn(world.mac, .nearby)
        try await world.pairUp()

        let clock = ContinuousClock()
        var size = 0
        let elapsed = try await clock.measure {
            let mine = try await world.build(world.phone)
            size = mine.data.count
            #expect(try await world.nearbyExchange(world.phone, world.mac))
        }
        let held = try await world.mac.export().transactions.filter { $0.accountID == "acct-big-1" }.count
        print("tenThousandTransactionsSyncWithinBudget: round trip \(elapsed), iPhone bundle \(size) bytes")
        #expect(held == 10_000)
        #expect(elapsed < .seconds(10), "a round trip of 10,000 transactions took \(elapsed)")
        try await world.quiesce()
        try await world.checkConverged()
    }

    static let bigMerchants = ["Test Coffee", "Test Grocer", "Test Books", "Test Gym", "Test Cinema", "Test Fuel"]
}
