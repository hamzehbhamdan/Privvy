import Foundation
import MoneyCore

/// Where an import goes: an account made for imports earlier, or a new one.
enum ImportTarget: Hashable {
    case existing(accountID: String)
    case new(name: String, kind: AccountKind)
}

extension AppModel {
    /// Accounts created by earlier imports (Plaid accounts never take imported rows).
    /// Only this device's own: statements for an account the other device added are imported there (sync on or off).
    var importedAccounts: [Account] {
        let ids = Set(ledger.items.filter(\.isImported).map(\.id))
        return ledger.accounts.filter { ids.contains($0.itemID) && receivedImportOwner(accountID: $0.id) == nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// "iPhone" or "Mac" when this imported account came from that device and is still its copy, with sync on or off,
    /// else nil. Its statements and statement balances are added there, where the import lives: added here, the other
    /// device's next sync would replace them without a word. Never in a demo, which can't hold imports.
    func receivedImportOwner(accountID: String) -> String? {
        guard let a = ledger.account(accountID), Item.isImported(a.itemID),
              deviceSync.isPeersCopy(a.itemID) else { return nil }
        return Device.isMac ? "iPhone" : "Mac"
    }

    /// Whether a statement may go into this account here: it exists and isn't an import from the other device.
    func mayImport(into accountID: String) -> Bool {
        ledger.account(accountID) != nil && receivedImportOwner(accountID: accountID) == nil
    }

    /// Saves imported rows to an imported account, records the statement's closing balance as a checked balance
    /// for net worth history, remembers the template and the file, then recomputes. Returns false on failure.
    func importStatement(rows: [ParsedRow], into target: ImportTarget, closingCents: Cents?,
                         template: StatementTemplate, fingerprint: String) async -> Bool {
        guard !isDemo else { show("End the demo to import statements."); return false }
        guard let lastDay = rows.map(\.day).max() else { return false }
        // Taken once, with the ledger it holds: a demo started meanwhile never gets the rest of the import.
        let store = session.store, ledger = self.ledger
        do {
            var account: Account
            switch target {
            case .existing(let id):
                guard let a = ledger.account(id) else { show("That account is gone."); return false }
                if let device = receivedImportOwner(accountID: id) {
                    show(DeviceSyncWording.importRefusal(otherDevice: device))
                    return false
                }
                account = a
            case .new(let name, let kind):
                let key = UUID().uuidString.lowercased()
                let item = Item(id: Item.importPrefix + key, institutionName: name, lastSyncAt: Date(), historyComplete: true)
                try await store.upsertItem(item)
                account = Account(id: "imported:" + key, itemID: item.id, name: name, kind: kind,
                                  subtype: kind == .depository ? "checking" : kind == .credit ? "credit card" : nil)
            }
            // The newest statement sets the current balance.
            let statementDate = lastDay.utcDate
            if let closingCents, (account.balanceAsOf ?? .distantPast) <= statementDate {
                account.currentCents = closingCents
                account.balanceAsOf = statementDate
            }
            try await store.upsertAccounts([account])

            // Ids skip occurrence numbers already stored for this account, so an overlapping statement's new
            // copy of an identical row is added rather than mistaken for the saved one.
            let existingIDs = Set(ledger.transactions.lazy.filter { $0.accountID == account.id }.map(\.id))
            let ids = ImportDedup.transactionIDs(for: rows, accountID: account.id, existingIDs: existingIDs)
            let txns: [Transaction] = zip(rows, ids).map { r, id in
                Transaction(id: id, accountID: account.id, day: r.day, amountCents: r.amountCents, name: r.description)
            }
            try await store.applyTransactionSync(itemID: account.itemID, added: txns, modified: [], removedIDs: [],
                                                 nextCursor: "imported")
            if let closingCents {
                try await store.upsertSnapshots([BalanceSnapshot(accountID: account.id, day: lastDay,
                                                                 balanceCents: closingCents, source: .statement)])
            }
            if var item = ledger.items.first(where: { $0.id == account.itemID }) {
                item.lastSyncAt = Date()
                try await store.upsertItem(item)
            }

            var lib = ImportLibrary.load()
            var saved = template
            saved.accountID = account.id
            lib.upsert(saved)
            if !lib.importedFiles.contains(fingerprint) { lib.importedFiles.append(fingerprint) }
            try lib.save()

            await recompute()
            show("Imported \(rows.count) transaction\(rows.count == 1 ? "" : "s") into \(account.name).")
            return true
        } catch {
            show("Import failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Investment accounts a statement's value can go to: linked or imported.
    var investmentAccounts: [Account] {
        ledger.accounts.filter { $0.kind == .investment && !$0.isHidden && receivedImportOwner(accountID: $0.id) == nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Saves an investment statement's ending (and optionally starting) value as checked balances. They pin the
    /// account's history: past days are rebuilt or estimated to pass through them. An imported account also takes
    /// the newest value as its balance; a linked account keeps the balance its institution reports.
    func importStatementValues(closing: (day: DayKey, cents: Cents), opening: (day: DayKey, cents: Cents)?,
                               into target: ImportTarget, layout: ValueLayout?, fingerprint: String) async -> Bool {
        guard !isDemo else { show("End the demo to import statements."); return false }
        let store = session.store, ledger = self.ledger
        do {
            var account: Account
            switch target {
            case .existing(let id):
                guard let a = ledger.account(id) else { show("That account is gone."); return false }
                if let device = receivedImportOwner(accountID: id) {
                    show(DeviceSyncWording.importRefusal(otherDevice: device))
                    return false
                }
                account = a
            case .new(let name, _):
                let key = UUID().uuidString.lowercased()
                let item = Item(id: Item.importPrefix + key, institutionName: name, lastSyncAt: Date(), historyComplete: true)
                try await store.upsertItem(item)
                account = Account(id: "imported:" + key, itemID: item.id, name: name, kind: .investment, subtype: nil)
            }
            let imported = Item.isImported(account.itemID)
            if imported {
                let asOf = closing.day.utcDate
                if (account.balanceAsOf ?? .distantPast) <= asOf {
                    account.currentCents = closing.cents
                    account.balanceAsOf = asOf
                }
                try await store.upsertAccounts([account])
                if var item = ledger.items.first(where: { $0.id == account.itemID }) {
                    item.lastSyncAt = Date()
                    try await store.upsertItem(item)
                }
            }
            var snaps = [BalanceSnapshot(accountID: account.id, day: closing.day, balanceCents: closing.cents, source: .statement)]
            if let opening, opening.day < closing.day {
                snaps.append(BalanceSnapshot(accountID: account.id, day: opening.day, balanceCents: opening.cents, source: .statement))
            }
            try await store.upsertSnapshots(snaps)

            var lib = ImportLibrary.load()
            if var layout {
                layout.accountID = account.id
                lib.upsert(layout)
            }
            if !lib.importedFiles.contains(fingerprint) { lib.importedFiles.append(fingerprint) }
            try lib.save()

            await recompute()
            show("Added the \(Fmt.short(closing.day)) value, \(Fmt.money(closing.cents)), to \(account.name).")
            return true
        } catch {
            show("Import failed: \(error.localizedDescription)")
            return false
        }
    }
}
