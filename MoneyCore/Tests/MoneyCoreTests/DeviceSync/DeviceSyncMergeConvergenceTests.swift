import Foundation
import Testing
@testable import MoneyCore

/// Random edits on both devices, then syncing in either order: both devices end with the same data.
extension DeviceSyncMergeTests {
    @Test func mergeConvergesInEitherOrder() throws {
        var phonePayload = merged(bank("plaid-x", account: "ax", txns: ["t1", "t2", "t3", "t4"]), bank("plaid-y", account: "ay", txns: ["u1", "u2"]))
        phonePayload.categories = Array(Category.seed.prefix(4))
        var macPayload = bank("import:abc", account: "abc-a", txns: ["m1", "m2", "m3"])
        macPayload.items[0].institutionName = "Test Import"
        macPayload.categories = Array(Category.seed.prefix(4))
        var phone = side(phonePayload, role: .phone)
        var mac = side(macPayload, role: .mac, owns: ["import:abc": t0])
        try exchange(&phone, &mac, now: t0)   // the first sync
        #expect(sameData(phone.payload, mac.payload))

        // 40 edits on each device, each recorded as the app would. Both clocks read the same, so an edit to the same
        // field at the same step ties; every fifth step both devices edit the same note to make sure some do.
        var rng = SplitMix64(seed: 20_261_208)
        for i in 0..<40 {
            let at = t1.addingTimeInterval(Double(i))
            if i % 5 == 0 {
                edit(&phone, txn: "t1") { $0.note = "Phone \(i)" }
                edit(&mac, txn: "t1") { $0.note = "Mac \(i)" }
            }
            randomEdit(&phone, &rng, now: at)
            observe(&phone, now: at)
            randomEdit(&mac, &rng, now: at)
            observe(&mac, now: at)
        }
        let tieAt = t1.addingTimeInterval(40)
        edit(&phone, txn: "t2") { $0.note = "Phone wins the tie" }
        observe(&phone, now: tieAt)
        edit(&mac, txn: "t2") { $0.note = "Mac loses the tie" }
        observe(&mac, now: tieAt)
        #expect(!sameData(phone.payload, mac.payload))

        // A→B→A twice, B→A→B twice, and crossing twice, each from the same start.
        let ends = try Schedule.allCases.map { try sync(phone, mac, $0, from: t3) }
        expectSameEverywhere(ends)
        for end in ends {
            #expect(end.phone.payload.transactions.first { $0.id == "t2" }?.note == "Phone wins the tie")
        }
    }

    /// Every kind of synced field deleted on one device and edited on the other, in either order of time.
    @Test func everyKindOfDeletionConverges() throws {
        let a1 = ManualAsset(id: uuid("E1"), name: "Test Car", valueCents: 900_000, updatedAt: t0)
        let a2 = ManualAsset(id: uuid("E2"), name: "Test Bike", valueCents: 50_000, updatedAt: t0)
        let r1 = Rule(id: uuid("E3"), matchKind: .merchantContains, matchValue: "coffee", categoryID: .dining, priority: 1)
        let r2 = Rule(id: uuid("E4"), matchKind: .merchantContains, matchValue: "grocer", categoryID: .groceries, priority: 2)
        let (nov, dec) = (MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 12))
        let day1 = DayKey(2026, 12, 1), day2 = DayKey(2026, 12, 2)

        // Two of each kind, so each device can delete one of every kind.
        var p = merged(bank("plaid-x", account: "ax", txns: ["t1"]), bank("plaid-y", account: "ay", txns: ["t2"]))
        p.transactions[0].setUserCategory(.dining); p.transactions[0].note = "Lunch"
        p.transactions[1].setUserCategory(.travel); p.transactions[1].note = "Trip"
        for i in p.accounts.indices { p.accounts[i].includeInNetWorth = false; p.accounts[i].isHidden = true }
        p.categories = [Category(id: "custom-a", name: "Pets", colorHex: "#884400", kind: .spending, sortOrder: 40),
                        Category(id: "custom-b", name: "Garden", colorHex: "#448800", kind: .spending, sortOrder: 41)]
        p.rules = [r1, r2]
        p.merchantMap = [MerchantMapping(normalizedMerchant: "coffee shop", categoryID: .dining, source: .user, updatedAt: t0),
                         MerchantMapping(normalizedMerchant: "test grocer", categoryID: .groceries, source: .user, updatedAt: t0)]
        p.budgets = [BudgetPlan(month: nov, lines: [.dining: 10_000], createdBy: .user),
                     BudgetPlan(month: dec, lines: [.dining: 20_000], createdBy: .user)]
        p.manualAssets = [a1, a2]
        p.snapshots += [BalanceSnapshot(accountID: a1.snapshotAccountID, day: day1, balanceCents: 900_000, source: .assets),
                        BalanceSnapshot(accountID: a2.snapshotAccountID, day: day1, balanceCents: 50_000, source: .assets),
                        BalanceSnapshot(accountID: "ax", day: day2, balanceCents: 4_000, source: .statement),
                        BalanceSnapshot(accountID: "ay", day: day2, balanceCents: 6_000, source: .statement)]
        var phone = side(p, role: .phone)
        phone.extras = ["setting/compare.monthsBack": Data("12".utf8), "setting/investments.compareSP500": Data("false".utf8),
                        "dismissed/rule-1": Data("true".utf8), "dismissed/rule-2": Data("true".utf8)]
        var mac = side(BackupPayload(exportedAt: t0), role: .mac)
        try exchange(&phone, &mac, now: t0)
        #expect(comparable(phone) == comparable(mac) && phone.extras == mac.extras)

        func change<T>(_ list: inout [T], where match: (T) -> Bool, _ body: (inout T) -> Void) {
            if let i = list.firstIndex(where: match) { body(&list[i]) }
        }
        // The first of each: the Mac edits it, then the phone deletes it later.
        func editFirst(_ s: inout SyncSide) {
            edit(&s, txn: "t1") { $0.setUserCategory(.groceries); $0.note = "Mac lunch" }
            change(&s.payload.categories, where: { $0.id == "custom-a" }) { $0.name = "Mac pets" }
            change(&s.payload.rules, where: { $0.id == r1.id }) { $0.priority = 7 }
            change(&s.payload.merchantMap, where: { $0.normalizedMerchant == "coffee shop" }) { $0.categoryID = .groceries }
            change(&s.payload.budgets, where: { $0.month == nov }) { $0.lines = [.dining: 15_000] }
            change(&s.payload.manualAssets, where: { $0.id == a1.id }) { $0.valueCents = 800_000 }
            change(&s.payload.snapshots, where: { $0.accountID == "ax" && $0.day == day2 }) { $0.balanceCents = 4_100 }
            s.extras["setting/compare.monthsBack"] = Data("6".utf8)
            s.extras["dismissed/rule-1"] = Data("false".utf8)
        }
        func deleteFirst(_ s: inout SyncSide) {
            edit(&s, txn: "t1") { $0.setUserCategory(nil); $0.note = nil }
            change(&s.payload.accounts, where: { $0.id == "ax" }) { $0.includeInNetWorth = true; $0.isHidden = false }
            s.payload.categories.removeAll { $0.id == "custom-a" }
            s.payload.rules.removeAll { $0.id == r1.id }
            s.payload.merchantMap.removeAll { $0.normalizedMerchant == "coffee shop" }
            s.payload.budgets.removeAll { $0.month == nov }
            s.payload.manualAssets.removeAll { $0.id == a1.id }
            s.payload.snapshots.removeAll { $0.accountID == a1.snapshotAccountID || ($0.accountID == "ax" && $0.day == day2) }
            s.extras["setting/compare.monthsBack"] = nil
            s.extras["dismissed/rule-1"] = nil
        }
        // The second of each: the Mac deletes it, then the phone edits it later (except the account flags, which an
        // edit can only set back to what was deleted).
        func deleteSecond(_ s: inout SyncSide) {
            edit(&s, txn: "t2") { $0.setUserCategory(nil); $0.note = nil }
            change(&s.payload.accounts, where: { $0.id == "ay" }) { $0.includeInNetWorth = true; $0.isHidden = false }
            s.payload.categories.removeAll { $0.id == "custom-b" }
            s.payload.rules.removeAll { $0.id == r2.id }
            s.payload.merchantMap.removeAll { $0.normalizedMerchant == "test grocer" }
            s.payload.budgets.removeAll { $0.month == dec }
            s.payload.manualAssets.removeAll { $0.id == a2.id }
            s.payload.snapshots.removeAll { $0.accountID == a2.snapshotAccountID || ($0.accountID == "ay" && $0.day == day2) }
            s.extras["setting/investments.compareSP500"] = nil
            s.extras["dismissed/rule-2"] = nil
        }
        func editSecond(_ s: inout SyncSide) {
            edit(&s, txn: "t2") { $0.setUserCategory(.shopping); $0.note = "Phone trip" }
            change(&s.payload.categories, where: { $0.id == "custom-b" }) { $0.name = "Phone garden" }
            change(&s.payload.rules, where: { $0.id == r2.id }) { $0.priority = 9 }
            change(&s.payload.merchantMap, where: { $0.normalizedMerchant == "test grocer" }) { $0.categoryID = .shopping }
            change(&s.payload.budgets, where: { $0.month == dec }) { $0.lines = [.dining: 25_000] }
            change(&s.payload.manualAssets, where: { $0.id == a2.id }) { $0.valueCents = 60_000 }
            change(&s.payload.snapshots, where: { $0.accountID == a2.snapshotAccountID && $0.day == day1 }) { $0.balanceCents = 60_000 }
            change(&s.payload.snapshots, where: { $0.accountID == "ay" && $0.day == day2 }) { $0.balanceCents = 6_100 }
            s.extras["setting/investments.compareSP500"] = Data("true".utf8)
            s.extras["dismissed/rule-2"] = Data("false".utf8)
        }
        editFirst(&mac); observe(&mac, now: t1)
        deleteFirst(&phone); observe(&phone, now: t1.addingTimeInterval(10))
        deleteSecond(&mac); observe(&mac, now: t1.addingTimeInterval(10))
        editSecond(&phone); observe(&phone, now: t1.addingTimeInterval(20))

        let firstKeys = [EditKeys.txnCategory("t1"), EditKeys.txnNote("t1"), EditKeys.accountInNetWorth("ax"), EditKeys.accountHidden("ax"),
                         EditKeys.category("custom-a"), EditKeys.rule(r1.id), EditKeys.merchant("coffee shop"), EditKeys.budget(nov.description),
                         EditKeys.asset(a1.id), EditKeys.snapshot(accountID: a1.snapshotAccountID, dayRaw: day1.raw),
                         EditKeys.snapshot(accountID: "ax", dayRaw: day2.raw), "setting/compare.monthsBack", "dismissed/rule-1"]
        let ends = try Schedule.allCases.map { try sync(phone, mac, $0, from: t3) }
        expectSameEverywhere(ends)
        for end in ends {
            for s in [end.phone, end.mac] {
                // Every kind's deletion reached both devices and stayed.
                for key in firstKeys { #expect(s.state.stamps.stamps[key]?.deleted == true, "\(key)") }
                // The later edits beat the earlier deletions.
                let t2 = try #require(txn(s, "t2"))
                #expect(t2.userCategoryID == .shopping && t2.note == "Phone trip")
                #expect(s.payload.categories.map(\.name) == ["Phone garden"])
                #expect(s.payload.rules.map(\.priority) == [9])
                #expect(s.payload.merchantMap.map(\.categoryID) == [.shopping])
                #expect(s.payload.budgets.map(\.month) == [dec])
                #expect(s.payload.manualAssets.map(\.valueCents) == [60_000])
                #expect(s.extras == ["setting/investments.compareSP500": Data("true".utf8), "dismissed/rule-2": Data("false".utf8)])
                let t1 = try #require(txn(s, "t1"))
                #expect(t1.userCategoryID == nil && t1.categoryID == nil && t1.note == nil)
                #expect(s.payload.accounts.allSatisfy { $0.includeInNetWorth && !$0.isHidden })
                #expect(s.payload.snapshots.filter { $0.source != .live }.map(\.balanceCents).sorted() == [6_100, 60_000])
            }
        }
    }

    // MARK: Helpers

    enum Schedule: CaseIterable { case phoneFirst, macFirst, crossing }

    /// Two rounds of syncing in the given order. Each merge must settle, and the second round must change nothing.
    func sync(_ phone: SyncSide, _ mac: SyncSide, _ schedule: Schedule, from start: Date) throws -> (phone: SyncSide, mac: SyncSide) {
        var (p, m) = (phone, mac)
        for round in 0..<2 {
            let at = start.addingTimeInterval(Double(round) * 10)
            var changed: [Bool] = []
            switch schedule {
            case .phoneFirst:
                changed.append(try deliver(&p, to: &m, at))
                changed.append(try deliver(&m, to: &p, at.addingTimeInterval(1)))
            case .macFirst:
                changed.append(try deliver(&m, to: &p, at))
                changed.append(try deliver(&p, to: &m, at.addingTimeInterval(1)))
            case .crossing:
                // Both make their bundles before either merges.
                let toMac = try send(&p, now: at), toPhone = try send(&m, now: at)
                changed.append(receive(&m, toMac, now: at).changed)
                changed.append(receive(&p, toPhone, now: at).changed)
                #expect(unsettledKeys(m, now: at.addingTimeInterval(0.5)) == [], "\(schedule)")
                #expect(unsettledKeys(p, now: at.addingTimeInterval(0.5)) == [], "\(schedule)")
            }
            if round == 1 { #expect(changed == [false, false], "\(schedule)") }
        }
        return (p, m)
    }

    /// Both devices agree after every schedule, and every schedule ends the same.
    func expectSameEverywhere(_ ends: [(phone: SyncSide, mac: SyncSide)]) {
        for (schedule, end) in zip(Schedule.allCases, ends) {
            #expect(comparable(end.phone) != nil)
            #expect(comparable(end.phone) == comparable(end.mac), "\(schedule)")
            #expect(end.phone.extras == end.mac.extras, "\(schedule)")
            #expect(comparable(end.phone) == comparable(ends[0].phone), "\(schedule)")
            #expect(end.phone.extras == ends[0].phone.extras, "\(schedule)")
        }
    }

    /// One device sends and the other merges. Checks the merge leaves nothing for the next observe; returns `changed`.
    func deliver(_ from: inout SyncSide, to: inout SyncSide, _ now: Date) throws -> Bool {
        let out = receive(&to, try send(&from, now: now), now: now)
        #expect(unsettledKeys(to, now: now.addingTimeInterval(0.5)) == [])
        return out.changed
    }

    /// The payload as both devices must agree on it: no cursors, and no derived data (each device recomputes its own).
    func comparable(_ s: SyncSide) -> [String: [String]]? {
        var p = s.payload
        p.items = p.items.map(DeviceSyncBundle.copyWithoutSyncCursor)
        p.netWorthDays = []
        p.historyChecks = []
        return DeviceSyncMerge.fingerprint(p)
    }

    /// One random edit of a synced kind, made the way the app's store makes it.
    func randomEdit(_ s: inout SyncSide, _ rng: inout SplitMix64, now: Date) {
        var p = s.payload
        func index(_ count: Int) -> Int? { count == 0 ? nil : rng.int(0...(count - 1)) }
        func uuid() -> UUID {
            let a = rng.next(), b = rng.next()
            return UUID(uuidString: String(format: "%08llX-%04llX-4%03llX-8%03llX-%012llX",
                                           a >> 32, (a >> 16) & 0xFFFF, a & 0xFFF, b >> 52, b & 0xFFFF_FFFF_FFFF))!
        }
        let customs = p.categories.filter { $0.id.rawValue.hasPrefix("custom-") }
        let categories: [CategoryID] = [.dining, .groceries, .travel] + customs.map(\.id)

        switch rng.int(0...9) {
        case 0:   // a transaction's category
            if let i = index(p.transactions.count) { p.transactions[i].setUserCategory(rng.chance(0.25) ? nil : rng.pick(categories)) }
        case 1:   // a transaction's note
            if let i = index(p.transactions.count) { p.transactions[i].note = rng.chance(0.3) ? nil : "Note \(rng.int(0...999))" }
        case 2:   // an account's flags
            if let i = index(p.accounts.count) {
                if rng.chance(0.5) { p.accounts[i].isHidden.toggle() } else { p.accounts[i].includeInNetWorth.toggle() }
            }
        case 3:   // rules
            if p.rules.isEmpty || rng.chance(0.4) {
                p.rules.append(Rule(id: uuid(), matchKind: .merchantContains, matchValue: "shop \(rng.int(0...49))",
                                    categoryID: rng.pick(categories), priority: rng.int(0...199)))
            } else if let i = index(p.rules.count) {
                if rng.chance(0.5) { p.rules[i].priority = rng.int(0...199) } else { p.rules.remove(at: i) }
            }
        case 4:   // custom categories
            if customs.isEmpty || rng.chance(0.4) {
                let n = rng.int(0...999_999)
                p.categories.append(Category(id: CategoryID("custom-\(n)"), name: "Custom \(n)", colorHex: "#336699",
                                             kind: .spending, sortOrder: 50 + rng.int(0...49)))
            } else if let c = index(customs.count), let i = p.categories.firstIndex(where: { $0.id == customs[c].id }) {
                if rng.chance(0.5) { p.categories[i].name = "Renamed \(rng.int(0...999))" } else { p.categories.remove(at: i) }
            }
        case 5:   // budgets
            let month = rng.pick([MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 12), MonthKey(year: 2027, month: 1)])
            p.budgets.removeAll { $0.month == month }
            if !rng.chance(0.3) {
                p.budgets.append(BudgetPlan(month: month, lines: [rng.pick(categories): Cents(1_000 * rng.int(1...50))],
                                            notes: rng.chance(0.5) ? [.dining: "Note \(rng.int(0...99))"] : [:],
                                            savingsGoalCents: Cents(10_000 * rng.int(0...9)), createdBy: .user))
            }
        case 6:   // manual assets and their values
            if p.manualAssets.isEmpty || rng.chance(0.35) {
                p.manualAssets.append(ManualAsset(id: uuid(), name: "Asset \(rng.int(0...99))", valueCents: Cents(rng.int(0...999_999)),
                                                  updatedAt: now))
            } else if let i = index(p.manualAssets.count) {
                if rng.chance(0.6) {
                    let value = Cents(rng.int(0...999_999))
                    p.manualAssets[i].valueCents = value
                    p.manualAssets[i].updatedAt = now
                    let reading = BalanceSnapshot(accountID: p.manualAssets[i].snapshotAccountID, day: DayKey(2026, 12, rng.int(1...5)),
                                                  balanceCents: value, source: .assets)
                    p.snapshots.removeAll { $0.accountID == reading.accountID && $0.day == reading.day }
                    p.snapshots.append(reading)
                } else {
                    let gone = p.manualAssets.remove(at: i)
                    p.snapshots.removeAll { $0.accountID == gone.snapshotAccountID }
                }
            }
        case 7:   // statement balances on bank accounts (imported accounts take none)
            let bankAccounts = p.accounts.filter { !$0.itemID.hasPrefix(Item.importPrefix) }
            if let i = index(bankAccounts.count) {
                let account = bankAccounts[i].id, day = DayKey(2026, 12, rng.int(1...3))
                let held = p.snapshots.first { $0.accountID == account && $0.day == day }
                p.snapshots.removeAll { $0.accountID == account && $0.day == day }
                if held?.source != .statement || rng.chance(0.5) {
                    p.snapshots.append(BalanceSnapshot(accountID: account, day: day, balanceCents: Cents(rng.int(0...99_999)), source: .statement))
                }
            }
        case 8:   // merchant categories the person set
            let merchant = rng.pick(["coffee shop", "test grocer", "fuel stop"])
            p.merchantMap.removeAll { $0.normalizedMerchant == merchant }
            if !rng.chance(0.3) {
                p.merchantMap.append(MerchantMapping(normalizedMerchant: merchant, categoryID: rng.pick(categories), source: .user, updatedAt: now))
            }
        default:  // shared settings and the other extras
            let dismissed = "dismissed/rule-\(rng.int(0...3))"
            let key = rng.pick(["setting/compare.monthsBack", "setting/investments.compareSP500", dismissed, "placelist/coffee"])
            // A value of the key's own type: a yes or no for the yes/no setting (a number there isn't one, and a bundle never
            // carries a setting that isn't, see `DeviceSyncBundle.make`).
            let value = key == "setting/investments.compareSP500" ? "\(rng.chance(0.5))" : "\(rng.int(0...23))"
            s.extras[key] = rng.chance(0.25) ? nil : Data(value.utf8)
        }
        s.payload = p
    }
}
