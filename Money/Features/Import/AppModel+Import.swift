import Foundation
import MoneyCore

/// Where an import goes: an account made for imports earlier, or a new one.
enum ImportTarget: Hashable {
    case existing(accountID: String)
    case new(name: String, kind: AccountKind)
}

extension AppModel {
    /// Accounts created by earlier imports (Plaid accounts never take imported rows).
    var importedAccounts: [Account] {
        let ids = Set(ledger.items.filter(\.isImported).map(\.id))
        return ledger.accounts.filter { ids.contains($0.itemID) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Saves imported rows to an imported account, records the statement's closing balance as a checked balance
    /// for net worth history, remembers the template and the file, then recomputes. Returns false on failure.
    func importStatement(rows: [ParsedRow], into target: ImportTarget, closingCents: Cents?,
                         template: StatementTemplate, fingerprint: String) async -> Bool {
        guard !isDemo else { show("End the demo to import statements."); return false }
        guard let lastDay = rows.map(\.day).max() else { return false }
        do {
            var account: Account
            switch target {
            case .existing(let id):
                guard let a = ledger.account(id) else { show("That account is gone."); return false }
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

            var seen: [String: Int] = [:]
            let txns: [Transaction] = rows.map { r in
                let key = ImportDedup.key(accountID: account.id, day: r.day, amountCents: r.amountCents, description: r.description)
                let n = seen[key, default: 0]
                seen[key] = n + 1
                return Transaction(id: ImportDedup.transactionID(accountID: account.id, row: r, occurrence: n),
                                   accountID: account.id, day: r.day, amountCents: r.amountCents, name: r.description)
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
}
