import Foundation
@testable import MoneyCore

/// What the person does on each device, chosen from the seed: edits, the iPhone's banks, statement imports, sync
/// settings, and the faults in between. Then quiescence and the checks that follow it.
extension SimWorld {
    static let merchants = ["Test Coffee", "Test Grocer", "Test Books", "Test Gym"]
    static let notes = ["", "Test note 1", "Test note 2", "Test note 3"]
    static let customNames = ["Test Pets", "Test Garden", "Test Pets "]
    static let placePhrases = ["coffee", "grocer", "book"]

    func nextSeq() -> Int { seq += 1; return seq }

    func tag(_ d: SimDevice) -> String { d.label.lowercased().replacingOccurrences(of: " ", with: "-") }

    func uuid() -> UUID {
        let a = rng.next(), b = rng.next()
        return withUnsafeBytes(of: (a, b)) { raw in
            UUID(uuid: (raw[0], raw[1], raw[2], raw[3], raw[4], raw[5], raw[6], raw[7],
                        raw[8], raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15]))
        }
    }

    func sorted<T>(_ items: [T], by key: (T) -> String) -> [T] { items.sorted { key($0) < key($1) } }

    func categoryIDs(_ p: BackupPayload) -> [CategoryID] {
        sorted(p.categories, by: \.id.rawValue).map(\.id)
    }

    // MARK: Edits on either device

    func editNote(_ d: SimDevice) async throws {
        let txns = sorted(try await d.export().transactions, by: \.id)
        guard !txns.isEmpty else { return }
        let t = rng.pick(txns), text = rng.pick(Self.notes)
        note("\(d.label) notes \(t.id): '\(text)'")
        try await d.store.setTransactionNote(id: t.id, note: text)
    }

    func editCategory(_ d: SimDevice) async throws {
        let p = try await d.export()
        let txns = sorted(p.transactions, by: \.id)
        guard !txns.isEmpty else { return }
        let t = rng.pick(txns)
        let category: CategoryID? = rng.chance(0.25) ? nil : rng.pick(categoryIDs(p))
        // The app sets a category or leaves it: the iPhone's sheet and the Mac's menu pass none for "unchanged", and
        // nothing clears one (fix round 1, I3). The draw stays, so seeds replay as before.
        guard let category else { note("\(d.label) leaves \(t.id)'s category"); return }
        note("\(d.label) sets \(t.id)'s category to \(category.rawValue)")
        try await d.store.setTransactionCategory(id: t.id, categoryID: category, note: nil)
    }

    func editAccount(_ d: SimDevice) async throws {
        let accounts = sorted(try await d.export().accounts, by: \.id)
        guard !accounts.isEmpty else { return }
        let a = rng.pick(accounts)
        let counted: Bool? = rng.chance(0.5) ? rng.chance(0.5) : nil
        let hidden: Bool? = rng.chance(0.5) ? rng.chance(0.5) : nil
        note("\(d.label) sets \(a.id) counted \(String(describing: counted)) hidden \(String(describing: hidden))")
        try await d.store.updateAccountSettings(id: a.id, includeInNetWorth: counted, isHidden: hidden)
    }

    func editRule(_ d: SimDevice) async throws {
        let p = try await d.export()
        let rules = sorted(p.rules, by: \.id.uuidString)
        if rules.isEmpty || rng.chance(0.4) {
            let r = Rule(id: uuid(), matchKind: .merchantContains, matchValue: rng.pick(Self.merchants).lowercased(),
                         categoryID: rng.pick(categoryIDs(p)), priority: rng.int(1...3) * 10)
            note("\(d.label) adds rule \(r.id.uuidString.prefix(8)) \(r.matchValue) -> \(r.categoryID.rawValue)")
            try await d.store.upsertRule(r)
        } else if rng.chance(0.6) {
            var r = rng.pick(rules)
            r.categoryID = rng.pick(categoryIDs(p))
            note("\(d.label) edits rule \(r.id.uuidString.prefix(8)) -> \(r.categoryID.rawValue)")
            try await d.store.upsertRule(r)
        } else {
            let r = rng.pick(rules)
            note("\(d.label) deletes rule \(r.id.uuidString.prefix(8))")
            try await d.store.deleteRule(id: r.id)
        }
    }

    func editMerchant(_ d: SimDevice) async throws {
        let p = try await d.export()
        let m = MerchantMapping(normalizedMerchant: rng.pick(Self.merchants).lowercased(), categoryID: rng.pick(categoryIDs(p)),
                                source: .user, updatedAt: now(d))
        note("\(d.label) maps \(m.normalizedMerchant) -> \(m.categoryID.rawValue)")
        try await d.store.upsertMerchantMappings([m])
    }

    func editBudget(_ d: SimDevice) async throws {
        let p = try await d.export()
        let ids = categoryIDs(p)
        var lines: [CategoryID: Cents] = [:]
        for _ in 0..<rng.int(1...4) { lines[rng.pick(ids)] = Cents(500 * rng.int(1...90)) }
        let plan = BudgetPlan(month: MonthKey(year: 2026, month: rng.pick([11, 12])), lines: lines,
                              notes: rng.chance(0.5) ? [rng.pick(ids): "Test budget note \(rng.int(0...9))"] : [:],
                              savingsGoalCents: Cents(10_000 * rng.int(0...5)), createdBy: .user)
        note("\(d.label) saves the \(plan.month) budget")
        try await d.store.saveBudget(plan)
    }

    func editAsset(_ d: SimDevice) async throws {
        let assets = sorted(try await d.export().manualAssets, by: \.id.uuidString)
        let day = DayKey(2026, 12, rng.int(1...9))
        if assets.isEmpty || rng.chance(0.3) {
            let a = ManualAsset(id: uuid(), name: "Test Car \(rng.int(1...9))", valueCents: Cents(rng.int(1...90) * 10_000),
                                updatedAt: now(d))
            note("\(d.label) adds asset \(a.id.uuidString.prefix(8)) on \(day)")
            try await d.store.upsertManualAsset(a, day: day)
            return
        }
        var a = rng.pick(assets)
        switch rng.int(0...3) {
        case 0, 1:
            a.valueCents = Cents(rng.int(1...90) * 10_000)
            a.updatedAt = now(d)
            note("\(d.label) values asset \(a.id.uuidString.prefix(8)) on \(day)")
            try await d.store.upsertManualAsset(a, day: day)
        case 2:
            note("\(d.label) renames asset \(a.id.uuidString.prefix(8))")
            try await d.store.updateManualAsset(id: a.id, name: "Test Car \(rng.int(1...9))", includeInNetWorth: rng.chance(0.7))
        default:
            note("\(d.label) deletes asset \(a.id.uuidString.prefix(8))")
            try await d.store.deleteManualAsset(id: a.id)
        }
    }

    /// The custom categories a device starts with, as a restored backup leaves them: the app has no screen to add or
    /// rename one, so after this only restores (and the first sync's fold) change them. Each name at most once per
    /// device, spelled differently on each, so a name on both devices is what the first sync folds.
    func seedCategories(_ d: SimDevice) async throws {
        var list = try await d.export().categories
        for name in Self.startingNames where rng.chance(0.5) {
            let spelled = rng.pick([name, name.lowercased() + " ", name.uppercased()])
            let c = Category(id: CategoryID("custom-\(nextSeq())"), name: spelled, colorHex: "#336699", kind: .spending,
                             sortOrder: 100 + rng.int(0...9))
            note("\(d.label) starts with category \(c.id.rawValue) '\(c.name)'")
            list.append(c)
        }
        try await d.store.setCategories(list)
    }

    static let startingNames = ["Test Pets", "Test Garden", "Test Books"]

    /// Rules for the same merchant on every device before the first sync, made apart (the app adds them with
    /// "Always"): often the same category too, which the first sync folds into the iPhone's copy.
    func seedRules() async throws {
        let merchant = rng.pick(Self.merchants).lowercased()
        for d in phones + macs {
            let p = try await d.export()
            let category = rng.chance(0.6) ? CategoryID.dining : rng.pick(categoryIDs(p))
            let r = Rule(id: uuid(), matchKind: .merchantContains, matchValue: rng.chance(0.5) ? merchant : merchant.uppercased(),
                         categoryID: category, priority: 10)
            note("\(d.label) starts with rule \(r.id.uuidString.prefix(8)) \(r.matchValue) -> \(r.categoryID.rawValue)")
            try await d.store.upsertRule(r)
        }
    }

    /// A custom category added, renamed or deleted, as a future category editor would. Only with `categoryEditor`:
    /// the app has no such screen. Never two of the same name on one device: such an editor must refuse that.
    func editCategories(_ d: SimDevice) async throws {
        var list = try await d.export().categories
        let builtIn = Set(Category.seed.map(\.id))
        let custom = sorted(list.filter { !builtIn.contains($0.id) }, by: \.id.rawValue)
        let fold = { (name: String) in name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let free = Self.customNames.filter { name in !custom.contains { fold($0.name) == fold(name) } }
        if !free.isEmpty, custom.isEmpty || rng.chance(0.5) {
            let c = Category(id: CategoryID("custom-\(nextSeq())"), name: rng.pick(free), colorHex: "#336699",
                             kind: .spending, sortOrder: 100 + rng.int(0...9))
            note("\(d.label) adds category \(c.id.rawValue) '\(c.name)'")
            list.append(c)
        } else if !custom.isEmpty, !free.isEmpty, rng.chance(0.5),
                  let i = list.firstIndex(where: { $0.id == rng.pick(custom).id }) {
            list[i].name = rng.pick(free)
            note("\(d.label) renames category \(list[i].id.rawValue) '\(list[i].name)'")
        } else if custom.isEmpty {
            return
        } else {
            let gone = rng.pick(custom)
            note("\(d.label) deletes category \(gone.id.rawValue)")
            list.removeAll { $0.id == gone.id }
        }
        try await d.store.setCategories(list)
    }

    func editExtras(_ d: SimDevice) async {
        let choice = rng.int(0...4)
        let phrase = rng.pick(Self.placePhrases.filter(DeviceSyncExtrasCodec.isPhraseKey))
        let value = rng.int(0...9)
        note("\(d.label) changes extra \(choice) (\(phrase), \(value))")
        await d.editExtras { v in
            switch choice {
            case 0: v.settings.backfillPrices = value % 2 == 0
            case 1: v.settings.compareSP500 = value % 2 == 1
            case 2: v.settings.monthsBack = 3 + value
            case 3:
                if v.dismissed.contains(phrase) { v.dismissed.remove(phrase) } else { v.dismissed.insert(phrase) }
            default:
                if value < 3 { v.placeLists[phrase] = nil } else {
                    v.placeLists[phrase] = .init(title: "Test \(phrase)", decisions: ["test \(phrase) \(value % 3)": value % 2 == 0])
                }
            }
        }
    }

    /// A statement balance on a bank account (an edit), or one taken away.
    func editStatementBalance(_ d: SimDevice) async throws {
        let p = try await d.export()
        let banks = Set(p.items.filter { !$0.isImported }.map(\.id))
        let accounts = sorted(p.accounts.filter { banks.contains($0.itemID) }, by: \.id)
        guard !accounts.isEmpty else { return }
        let a = rng.pick(accounts), day = DayKey(2026, 12, rng.int(1...3))
        if rng.chance(0.3), p.snapshots.contains(where: { $0.accountID == a.id && $0.day == day && $0.source == .statement }) {
            note("\(d.label) removes the statement balance on \(a.id) \(day)")
            try await d.store.deleteStatementSnapshot(accountID: a.id, day: day)
        } else {
            note("\(d.label) adds a statement balance on \(a.id) \(day)")
            try await d.store.upsertSnapshots([BalanceSnapshot(accountID: a.id, day: day, balanceCents: Cents(rng.int(1...999) * 100),
                                                               source: .statement)])
        }
    }

    /// The recompute's categorization of the rows this device owns (never of the other device's copies).
    func categorize(_ d: SimDevice) async throws {
        let p = try await d.export()
        let received = await d.mode != .off ? (await d.saved?.receivedItemIDs ?? []) : []
        let accounts = Set(p.accounts.filter { !received.contains($0.itemID) }.map(\.id))
        let txns = p.transactions.filter { accounts.contains($0.accountID) && $0.userCategoryID == nil }
        guard !txns.isEmpty else { return }
        let result = Categorizer.categorize(txns, rules: p.rules, merchantMap: p.merchantMap)
        note("\(d.label) categorizes its rows")
        try await d.store.applyCategorization(result.assignments)
    }

    // MARK: The iPhone's banks

    func bankIDs(_ p: BackupPayload) -> [String] { sorted(p.items.filter { !$0.isImported }, by: \.id).map(\.id) }

    func linkBank() async throws {
        let d = phone, n = nextSeq(), t = now(d)
        let item = Item(id: "plaid-\(tag(d))-\(n)", institutionID: "ins_test", institutionName: "Test Bank \(n)", status: .ok,
                        lastSyncAt: t, historyComplete: true)
        note("\(d.label) links \(item.id)")
        try await d.store.upsertItem(item)
        // The access token goes to the Keychain only (the secrets check looks for it everywhere else).
        try d.vault.setAccessToken(SimSecrets.token(n), itemID: item.id)
        var accounts = [Account(id: "acct-\(n)-1", itemID: item.id, name: "Test Checking", kind: .depository, subtype: "checking",
                                currentCents: Cents(rng.int(1...999) * 100), balanceAsOf: t)]
        if rng.chance(0.4) {
            accounts.append(Account(id: "acct-\(n)-2", itemID: item.id, name: "Test Card", kind: .credit, subtype: "credit card",
                                    currentCents: Cents(rng.int(1...99) * 100), balanceAsOf: t))
        }
        let investing = rng.chance(0.2)
        if investing {
            accounts.append(Account(id: "acct-\(n)-3", itemID: item.id, name: "Test Brokerage", kind: .investment,
                                    currentCents: 30_000, balanceAsOf: t))
        }
        try await d.store.upsertAccounts(accounts)
        var txns: [Transaction] = []
        for a in accounts where a.kind != .investment {
            for _ in 0..<rng.int(1...3) { txns.append(plaidTxn(account: a.id)) }
        }
        try await d.store.applyTransactionSync(itemID: item.id, added: txns, modified: [], removedIDs: [],
                                               nextCursor: SimSecrets.cursor(n))
        try await d.store.upsertSnapshots(accounts.map {
            BalanceSnapshot(accountID: $0.id, day: DayKey(2026, 12, 9), balanceCents: $0.currentCents ?? 0, source: .live)
        })
        if investing {
            let security = Security(id: "sec-test-\(n)", ticker: "TST\(n)", name: "Test Fund \(n)")
            try await d.store.replaceHoldings(accountIDs: ["acct-\(n)-3"],
                                              holdings: [Holding(accountID: "acct-\(n)-3", securityID: security.id, quantity: 3,
                                                                 price: 100, valueCents: 30_000)],
                                              securities: [security])
        }
        try await bankLoginsChanged(d)
    }

    func plaidTxn(account: String) -> Transaction {
        Transaction(id: "txn-\(nextSeq())", accountID: account, day: DayKey(2026, 12, rng.int(1...8)),
                    amountCents: Cents(rng.int(1...300) * 25), name: rng.pick(Self.merchants), pfcPrimary: "GENERAL_MERCHANDISE",
                    categoryID: CategoryID.shopping, categorySource: .plaid)
    }

    func bankTxns(_ p: BackupPayload) -> [Transaction] {
        let banks = Set(bankIDs(p))
        let accounts = Set(p.accounts.filter { banks.contains($0.itemID) }.map(\.id))
        return sorted(p.transactions.filter { accounts.contains($0.accountID) }, by: \.id)
    }

    func plaidAdd() async throws {
        let p = try await phone.export()
        let banks = Set(bankIDs(p))
        let accounts = sorted(p.accounts.filter { banks.contains($0.itemID) && $0.kind != .investment }, by: \.id)
        guard !accounts.isEmpty else { return }
        let a = rng.pick(accounts)
        let added = (0..<rng.int(1...2)).map { _ in plaidTxn(account: a.id) }
        note("\(phone.label) gets new transactions on \(a.id): \(added.map(\.id))")
        try await phone.store.applyTransactionSync(itemID: a.itemID, added: added, modified: [], removedIDs: [],
                                                   nextCursor: SimSecrets.cursor(nextSeq()))
    }

    func plaidModify() async throws {
        let p = try await phone.export()
        let txns = bankTxns(p)
        guard !txns.isEmpty else { return }
        var t = rng.pick(txns)
        guard let item = p.accounts.first(where: { $0.id == t.accountID })?.itemID else { return }
        t.amountCents += 100
        t.note = nil
        t.userCategoryID = nil
        t.categoryID = nil
        t.categorySource = .none
        note("\(phone.label) gets a changed amount on \(t.id)")
        try await phone.store.applyTransactionSync(itemID: item, added: [], modified: [t], removedIDs: [],
                                                   nextCursor: SimSecrets.cursor(nextSeq()))
    }

    func plaidRemove() async throws {
        let p = try await phone.export()
        let txns = bankTxns(p)
        guard !txns.isEmpty else { return }
        let t = rng.pick(txns)
        guard let item = p.accounts.first(where: { $0.id == t.accountID })?.itemID else { return }
        note("\(phone.label) gets \(t.id) removed by the bank")
        try await phone.store.applyTransactionSync(itemID: item, added: [], modified: [], removedIDs: [t.id],
                                                   nextCursor: SimSecrets.cursor(nextSeq()))
    }

    func unlinkBank() async throws {
        let banks = bankIDs(try await phone.export())
        guard !banks.isEmpty else { return }
        let id = rng.pick(banks)
        note("\(phone.label) unlinks \(id)")
        try await phone.store.deleteItem(id: id)
        try phone.vault.removeAccessToken(itemID: id)
        try await bankLoginsChanged(phone)
        await recordRemoval(phone, id)
    }

    // MARK: Statement imports (either device; the Mac most often)

    /// `receivedImportOwner == nil`: whether a statement (or statement balance) may go into this imported item here.
    /// `AppModel.mayImport` / `receivedImportOwner`: never into the other device's copy, sync on or off.
    func mayImport(_ d: SimDevice, intoItem itemID: String) async -> Bool {
        !DeviceSyncPolicy.isPeersCopy(itemID, state: await d.saved)
    }

    func importNew(_ d: SimDevice) async throws {
        let n = nextSeq(), key = "\(tag(d))-\(n)", t = now(d)
        var item = Item(id: Item.importPrefix + key, institutionName: "Test Statement \(n)", lastSyncAt: t, historyComplete: true)
        note("\(d.label) imports a statement into new \(item.id)")
        try await d.store.upsertItem(item)
        let rows = statementRows()
        let lastDay = rows.map(\.day).max() ?? DayKey(2026, 11, 28)
        let closing = Cents(rng.int(1...999) * 100)
        let account = Account(id: "imported:" + key, itemID: item.id, name: "Test Statement \(n)", kind: .depository,
                              subtype: "checking", currentCents: closing, balanceAsOf: lastDay.utcDate)
        try await d.store.upsertAccounts([account])
        try await addImportedRows(rows, to: account, closing: closing, lastDay: lastDay, on: d, existing: [])
        item.lastSyncAt = t
        try await d.store.upsertItem(item)
    }

    func importInto(_ d: SimDevice) async throws {
        let p = try await d.export()
        let imports = Set(p.items.filter(\.isImported).map(\.id))
        let accounts = sorted(p.accounts.filter { imports.contains($0.itemID) }, by: \.id)
        guard !accounts.isEmpty else { return }
        var account = rng.pick(accounts)
        guard await mayImport(d, intoItem: account.itemID) else {
            note("\(d.label) is told: \(DeviceSyncWording.importRefusal(otherDevice: d.role == .mac ? "iPhone" : "Mac"))")
            return
        }
        note("\(d.label) imports a statement into \(account.id)")
        let rows = statementRows()
        let lastDay = rows.map(\.day).max() ?? DayKey(2026, 11, 28)
        let closing = Cents(rng.int(1...999) * 100)
        if (account.balanceAsOf ?? .distantPast) <= lastDay.utcDate {
            account.currentCents = closing
            account.balanceAsOf = lastDay.utcDate
        }
        try await d.store.upsertAccounts([account])
        let existing = Set(p.transactions.filter { $0.accountID == account.id }.map(\.id))
        try await addImportedRows(rows, to: account, closing: closing, lastDay: lastDay, on: d, existing: existing)
        if var item = p.items.first(where: { $0.id == account.itemID }) {
            item.lastSyncAt = now(d)
            try await d.store.upsertItem(item)
        }
    }

    func statementRows() -> [ParsedRow] {
        (0..<rng.int(1...3)).map {
            ParsedRow(id: $0, day: DayKey(2026, 11, rng.int(1...28)), description: rng.pick(Self.merchants),
                      amountCents: Cents(rng.int(1...200) * 50))
        }
    }

    func addImportedRows(_ rows: [ParsedRow], to account: Account, closing: Cents, lastDay: DayKey, on d: SimDevice,
                         existing: Set<String>) async throws {
        let ids = ImportDedup.transactionIDs(for: rows, accountID: account.id, existingIDs: existing)
        let txns = zip(rows, ids).map { r, id in
            Transaction(id: id, accountID: account.id, day: r.day, amountCents: r.amountCents, name: r.description)
        }
        try await d.store.applyTransactionSync(itemID: account.itemID, added: txns, modified: [], removedIDs: [],
                                               nextCursor: "imported")
        try await d.store.upsertSnapshots([BalanceSnapshot(accountID: account.id, day: lastDay, balanceCents: closing,
                                                           source: .statement)])
    }

    func removeImport(_ d: SimDevice) async throws {
        let imports = sorted(try await d.export().items.filter(\.isImported), by: \.id)
        guard !imports.isEmpty else { return }
        let item = rng.pick(imports)
        note("\(d.label) removes \(item.id)")
        try await d.store.deleteItem(id: item.id)
        await recordRemoval(d, item.id)
    }

    // MARK: Sync settings, as the person changes them

    func turnOffOp(_ d: SimDevice) async throws {
        await markEvent()
        try await turnOff(d, removeSyncedBanks: rng.chance(0.3))
    }

    /// Turns `d` on, on the other device's transport most of the time, then joins them if they aren't (either mode).
    func turnOnOp(_ d: SimDevice) async throws {
        guard await d.mode == .off else { return }
        let otherMode = await other(d).mode
        let m: DeviceSyncMode = otherMode != .off && rng.chance(0.8) ? otherMode : (rng.chance(0.5) ? .iCloud : .nearby)
        try await turnOn(d, m)
        try await pairUp()
    }

    /// The group is the same on either transport: switching needs no new join.
    func switchTransport(_ d: SimDevice) async throws {
        let current = await d.mode
        guard current != .off else { return }
        try await turnOn(d, current == .iCloud ? .nearby : .iCloud)
    }

    /// Both in one group, in either mode: when they aren't joined together, the Mac shows a code (a new one unless
    /// one is live) and the iPhone scans it.
    @discardableResult
    func pairUp() async throws -> Bool {
        let pm = await phone.mode, mm = await mac.mode
        guard pm != .off || mm != .off, await !joinedTogether() else { return false }
        if mm != .off, await !codeIsLive(mac) {
            await markEvent()
            await newCode(mac)
        }
        guard pm != .off, mm != .off else { return false }
        await markEvent()
        return try await scan(phone, mac)
    }

    func newCodeOp() async throws {
        guard await mac.mode != .off else { return }
        await markEvent()
        await newCode(mac)
        if rng.chance(0.7), await phone.mode != .off { try await scan(phone, mac) }
    }

    /// The main removes the other device (Settings › Devices › Remove).
    func removeOp() async throws {
        guard await joinedTogether(), let main = await mainDevice() else { return }
        await markEvent()
        try await removeOther(by: main)
    }

    /// The person adds the other device again (after a removal, a Leave or a close): a code, scanned.
    func reAddOp() async throws {
        guard await !joinedTogether() else { return }
        note("the person adds the other device again")
        try await pairUp()
    }

    /// The person moves to another iPhone (or Mac): the old one stops syncing, the new one is set up on the same
    /// transport. Over iCloud the other device was bound to the old one, so the person turns it off and on (as the
    /// app's message about another device says).
    func switchDevice(_ role: DeviceRole) async throws {
        await markEvent()
        let old = role == .phone ? phone : mac
        let pool = role == .phone ? phones : macs
        guard let next = pool.first(where: { $0 !== old }) else { return }
        note("the person switches from \(old.label) to \(next.label)")
        let staying = other(old)
        let m = await staying.mode
        try await turnOff(old, removeSyncedBanks: false)
        if role == .phone { phone = next } else { mac = next }
        await markEvent()
        guard m != .off else { return }
        try await turnOn(next, m)
        if m == .nearby {
            if role == .phone { await newCode(mac) }
        } else {
            try await turnOff(staying, removeSyncedBanks: false)
            try await turnOn(staying, .iCloud)
        }
        try await pairUp()
    }

    // MARK: One random step

    func randomStep() async throws {
        step += 1
        advance(TimeInterval(rng.chance(0.2) ? 0 : rng.int(1...90)))
        let d = rng.chance(0.5) ? phone : mac
        let r = rng.int(0...999)
        switch r {
        case 0..<70: try await editNote(d)
        case 70..<130: try await editCategory(d)
        case 130..<160: try await editAccount(d)
        case 160..<190: try await editRule(d)
        case 190..<210: try await editMerchant(d)
        case 210..<230: try await editBudget(d)
        case 230..<260: try await editAsset(d)
        case 260..<280: if categoryEditor { try await editCategories(d) } else { try await editCategory(d) }
        case 280..<310: await editExtras(d)
        case 310..<330: try await editStatementBalance(d)
        case 330..<345: try await categorize(d)
        case 345..<365: try await linkBank()
        case 365..<395: try await plaidAdd()
        case 395..<410: try await plaidModify()
        case 410..<425: try await plaidRemove()
        case 425..<435: try await unlinkBank()
        case 435..<460: try await importNew(rng.chance(0.75) ? mac : phone)
        case 460..<480: try await importInto(d)
        case 480..<490: try await removeImport(d)
        case 490..<640: try await nearbyExchange(phone, mac)
        case 640..<720: try await iCloudCycle(phone, fetch: rng.chance(0.8))
        case 720..<800: try await iCloudCycle(mac, fetch: rng.chance(0.8))
        case 800..<815: flushCloud()
        case 815..<830: try await turnOffOp(d)
        case 830..<860: try await turnOnOp(d)
        case 860..<868: try await switchTransport(d)
        case 868..<873: try await newCodeOp()
        case 873..<876: try await removeOp()
        case 876..<878: try await reAddOp()
        case 878..<881: try await switchDevice(.phone)
        case 881..<884: try await switchDevice(.mac)
        case 884..<892:
            await markEvent()
            try await undoFirstSync(d)
        case 892..<900:
            note("\(d.label) saves a backup")
            await d.setBackup(try await d.export())
        case 900..<906: try await restoreBackup(d)
        case 906..<910:
            await markEvent()
            try await deleteAllData(d)
        case 910..<925:
            note("\(d.label) relaunches")
            try await d.relaunch()
            let failures = await d.takeFailures()
            if !failures.isEmpty { throw fail("\(d.label) relaunched with steps that failed: \(failures)") }
        case 925..<945:
            let s: TimeInterval = rng.chance(0.3) ? 0 : TimeInterval(rng.int(-300...300))
            skews[d.label] = s
            note("\(d.label)'s clock is off by \(Int(s)) s")
        case 945..<960:
            // Both clocks read the same: edits on both sides are stamped at the same time by the next exchange.
            skews[phone.label] = skews[mac.label] ?? 0
            note("both clocks read the same")
        case 960..<980: try await applyTwice(d)
        default: try await deliverStale(from: other(d), to: d)
        }
        try await afterStep()
    }

    /// The usual start: some data on each device, then sync on, on one transport.
    func setUp(mode: DeviceSyncMode? = nil) async throws {
        try await linkBank()
        try await importNew(mac)
        if rng.chance(0.5) { try await importNew(phone) }
        if categoryEditor {
            if rng.chance(0.5) { try await editCategories(phone) }
            if rng.chance(0.5) { try await editCategories(mac) }
        } else {
            for d in phones + macs { try await seedCategories(d) }
        }
        if rng.chance(0.5) { try await editRule(mac) }
        if !categoryEditor { try await seedRules() }
        let m = mode ?? (rng.chance(0.5) ? .iCloud : .nearby)
        try await turnOn(phone, m)
        try await turnOn(mac, m)
        try await pairUp()
        try await afterStep()
    }

    func run(steps: Int, mode: DeviceSyncMode? = nil) async throws {
        try await setUp(mode: mode)
        for _ in 0..<steps { try await randomStep() }
        try await quiesce()
        try await checkConverged()
    }

    // MARK: Quiescence

    /// No more faults: both devices on one transport and paired, everything waiting delivered, then round trips until
    /// two in a row change nothing.
    func quiesce() async throws {
        faults = .none
        step += 1
        note("quiescence")
        let pm = await phone.mode, mm = await mac.mode
        let target: DeviceSyncMode = mm != .off ? mm : (pm != .off ? pm : .nearby)
        try await turnOn(phone, target)
        try await turnOn(mac, target)
        try await pairUp()
        cloud.flush(reversed: false)
        try await afterStep()
        var quiet = 0, rounds = 0
        var lastChange = ""
        while quiet < 2 && rounds < 10 {
            rounds += 1
            let before = try await fingerprintOfBoth()
            let detailBefore = try await settleDetail()
            if target == .nearby {
                guard try await nearbyExchange(phone, mac) else { throw fail("the exchange didn't go through in quiescence") }
            } else {
                let (first, second) = iCloudMacFirst ? (mac, phone) : (phone, mac)
                try await iCloudCycle(first)
                try await iCloudCycle(second)
                try await iCloudCycle(first)
            }
            try await duringQuiescence?()
            try await afterStep()
            quiet = try await fingerprintOfBoth() == before ? quiet + 1 : 0
            if quiet == 0 { lastChange = Self.describeChange(detailBefore, try await settleDetail()) }
        }
        roundTripsToSettle = rounds
        // Quiescence is two clean round trips in a row; a sync that keeps changing never gets there.
        if quiet < 2 {
            throw fail("didn't settle: no two clean round trips in a row within \(rounds) round trips. Last round: \(lastChange)")
        }
    }

    /// What each device holds, for saying what a round that didn't settle changed.
    func settleDetail() async throws -> [String: (digest: String, extras: [String: Data], stamps: [String: SyncStamp])] {
        var out: [String: (digest: String, extras: [String: Data], stamps: [String: SyncStamp])] = [:]
        for d in [phone, mac] {
            out[d.label] = (DeviceSyncMerge.digest(try await d.export()) ?? "?", await d.extras, await d.saved?.stamps.stamps ?? [:])
        }
        return out
    }

    static func describeChange(_ a: [String: (digest: String, extras: [String: Data], stamps: [String: SyncStamp])],
                               _ b: [String: (digest: String, extras: [String: Data], stamps: [String: SyncStamp])]) -> String {
        var parts: [String] = []
        for label in a.keys.sorted() {
            guard let x = a[label], let y = b[label] else { continue }
            if x.digest != y.digest { parts.append("\(label) data") }
            if x.extras != y.extras { parts.append("\(label) extras") }
            let keys = Set(x.stamps.keys).union(y.stamps.keys).filter { x.stamps[$0] != y.stamps[$0] }.sorted()
            for k in keys.prefix(4) {
                let show = { (s: SyncStamp?) in s.map { "\($0.deleted ? "deleted" : String($0.valueHash.prefix(6)))@\($0.editedAt.timeIntervalSince1970) by \($0.deviceID)" } ?? "none" }
                parts.append("\(label) stamp \(k): \(show(x.stamps[k])) -> \(show(y.stamps[k]))")
            }
            if keys.count > 4 { parts.append("\(label) \(keys.count - 4) more stamps") }
        }
        return parts.joined(separator: "; ")
    }

    func fingerprintOfBoth() async throws -> [String] {
        var out: [String] = []
        for d in [phone, mac] {
            out.append(DeviceSyncMerge.digest(try await d.export()) ?? "?")
            // Sorted: JSON of a dictionary comes out in any order, which would never look settled.
            out.append((await d.extras).sorted { $0.key < $1.key }.map { "\($0.key)=\(EditKeys.hash($0.value))" }.joined(separator: "\n"))
            // Every stamp but the other device's on a field of a row not held here: each merge takes those again and
            // the next look at the store forgets them, so they come and go with no change to anything (as in
            // `applyTwice`).
            let p = try await d.export()
            let parents = EditKeys.parents(p), accounts = Set(p.accounts.map(\.id))
            let stamps = (await d.saved?.stamps.stamps ?? [:]).filter { Self.parentHeld($0.key, parents: parents, accounts: accounts) }
            out.append(SimSecrets.json(stamps.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.valueHash)\($0.value.deleted)\($0.value.editedAt.timeIntervalSince1970)" }).base64EncodedString())
        }
        return out
    }

    // MARK: After quiescence

    /// The data compared across devices: cursors stay on their device, tables sync doesn't write are left out,
    /// securities nothing refers to don't count, and on the Mac a bank of an iPhone it no longer syncs with stays
    /// (only an iPhone owns banks).
    /// `banks` and `accounts`: a previous iPhone's banks the Mac kept, and their accounts. Rows on those accounts are
    /// left out on both devices: the Mac's statement balance on one also reaches the iPhone (as a row whose account
    /// isn't there), and is the same on both.
    func comparable(_ p: BackupPayload, dropping banks: Set<String> = [], accounts: Set<String> = []) -> [String: [String]] {
        var p = p
        p.items = p.items.filter { !banks.contains($0.id) }.map { var i = $0; i.transactionsCursor = nil; return i }
        p.accounts.removeAll { accounts.contains($0.id) }
        p.transactions.removeAll { accounts.contains($0.accountID) }
        p.snapshots.removeAll { accounts.contains($0.accountID) }
        p.holdings.removeAll { accounts.contains($0.accountID) }
        p.investmentTxns.removeAll { accounts.contains($0.accountID) }
        p.liabilities.removeAll { accounts.contains($0.accountID) }
        p.recurring.removeAll { banks.contains($0.itemID) }
        var used = Set(p.holdings.map(\.securityID))
        for t in p.investmentTxns { if let s = t.securityID { used.insert(s) } }
        p.securities.removeAll { !used.contains($0.id) }
        p.historyChecks = []
        p.netWorthDays = []
        return DeviceSyncMerge.fingerprint(p) ?? [:]
    }

    /// Banks on the Mac from an iPhone it no longer syncs with. An iPhone restored with the recovery key carries on
    /// the old one's engine ID and banks: those are its own.
    func strandedBanks(_ m: BackupPayload) -> Set<String> {
        let mine = phones.filter { $0.deviceID == phone.deviceID }.map { "plaid-\(tag($0))-" }
        return Set(m.items.filter { bank in !bank.isImported && !mine.contains { bank.id.hasPrefix($0) } }.map(\.id))
    }

    /// The iPhone's data as `checkConverged` compares it (the Mac's, once converged, is the same).
    func convergedData() async throws -> [String: [String]] {
        let m = try await mac.export()
        let stranded = strandedBanks(m), accounts = Set(m.accounts.filter { stranded.contains($0.itemID) }.map(\.id))
        return comparable(try await phone.export(), accounts: accounts)
    }

    func checkConverged() async throws {
        let p = try await phone.export(), m = try await mac.export()
        // 1. The same data on both, apart from what stays on its device.
        let stranded = strandedBanks(m), strandedAccounts = Set(m.accounts.filter { stranded.contains($0.itemID) }.map(\.id))
        let a = comparable(p, accounts: strandedAccounts), b = comparable(m, dropping: stranded, accounts: strandedAccounts)
        for table in Set(a.keys).union(b.keys).sorted() where a[table] != b[table] {
            let onlyPhone = (a[table] ?? []).filter { !(b[table] ?? []).contains($0) }.prefix(3)
            let onlyMac = (b[table] ?? []).filter { !(a[table] ?? []).contains($0) }.prefix(3)
            throw fail("after quiescence (\(roundTripsToSettle) round trips) \(table) differ.\n iPhone only: \(Array(onlyPhone))\n Mac only: \(Array(onlyMac))")
        }
        let pe = await phone.extras, me = await mac.extras
        if pe != me { throw fail("after quiescence the extras differ: \(pe.keys.sorted()) vs \(me.keys.sorted())") }

        // 2. No edit lost: every field holds the value of its newest stamp (an exact tie goes to the iPhone).
        var values = EditKeys.extract(p)
        for (k, v) in pe where EditKeys.isAllowedExtra(k) { values[k] = v }
        let parents = EditKeys.parents(p), accounts = Set(p.accounts.map(\.id))
        for (key, stamp) in oracle.sorted(by: { $0.key < $1.key }) where Self.parentHeld(key, parents: parents, accounts: accounts) {
            let held = values[key].map(EditKeys.hash)
            let fine = stamp.deleted ? held == nil : held == stamp.valueHash
            if !fine {
                throw fail("edit lost: \(key) should hold the value stamped \(stamp.editedAt.timeIntervalSince1970) by \(stamp.deviceID)\(stamp.deleted ? " (deleted)" : ""), holds \(held == nil ? "nothing" : "another value")")
            }
        }

        // 3. Deletions stay deleted: an owner's standing removal means neither device holds the item.
        for d in [phone, mac] {
            guard let s = await d.saved else { continue }
            for r in s.removals.values where r.isByOwner && r.deviceID == d.deviceID {
                if p.items.contains(where: { $0.id == r.itemID }) || m.items.contains(where: { $0.id == r.itemID }) {
                    throw fail("\(r.itemID) was removed by its owner \(d.label) but is still held")
                }
            }
        }

        // 4. Ownership: one owner for every statement both hold; the Mac never owns a bank.
        let ps = await phone.loadState(), ms = await mac.loadState()
        let phoneOwns = DeviceSyncBundle.owned(items: p.items, state: ps), macOwns = DeviceSyncBundle.owned(items: m.items, state: ms)
        if let bank = macOwns.keys.first(where: { !$0.hasPrefix(Item.importPrefix) }) { throw fail("the Mac owns bank \(bank)") }
        for item in p.items where item.isImported && m.items.contains(where: { $0.id == item.id }) {
            let owners = (phoneOwns[item.id] != nil ? 1 : 0) + (macOwns[item.id] != nil ? 1 : 0)
            if owners != 1 { throw fail("\(item.id) has \(owners) owners") }
        }

        // No row outlives what it belongs to: every transaction and balance is on an account (or asset) held there.
        for (d, held) in [(phone, p), (mac, m)] {
            let accounts = Set(held.accounts.map(\.id)).union(held.manualAssets.map(\.snapshotAccountID))
            if let t = held.transactions.first(where: { !accounts.contains($0.accountID) }) {
                throw fail("\(d.label) holds transaction \(t.id) of account \(t.accountID), which it doesn't have")
            }
            if let s = held.snapshots.first(where: { !accounts.contains($0.accountID) }) {
                throw fail("\(d.label) holds a \(s.source) balance of account \(s.accountID), which it doesn't have")
            }
        }

        // 5. Applying a bundle twice is applying it once.
        try await applyTwice(phone)
        try await applyTwice(mac)
    }
}
