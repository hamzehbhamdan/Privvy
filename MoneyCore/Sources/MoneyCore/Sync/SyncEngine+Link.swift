import Foundation

// Link flow and item removal.
extension SyncEngine {
    /// A Link token for a new connection, or for update mode when `updateItemID` is given
    /// (re-authentication: never create a new item to fix a login).
    public func createLinkToken(updateItemID: String? = nil) async throws -> String {
        let userID = try vault.clientUserID()
        let api = self.api
        if let updateItemID {
            guard let token = try vault.accessToken(itemID: updateItemID) else {
                throw SyncError.missingAccessToken(itemID: updateItemID)
            }
            let request = LinkTokenCreateRequest.update(clientUserID: userID, accessToken: token, redirectURI: redirectURI)
            return try await call(nil) { try await api.createLinkToken(request) }.linkToken
        }
        // A link token creates no item, so retrying costs nothing. If the plan doesn't include liabilities or
        // investments, Plaid refuses the token; fall back to transactions only.
        let full = LinkTokenCreateRequest.newLink(clientUserID: userID, redirectURI: redirectURI)
        do {
            return try await call(nil) { try await api.createLinkToken(full) }.linkToken
        } catch PlaidError.productUnavailable {
            let basic = LinkTokenCreateRequest.newLink(clientUserID: userID, redirectURI: redirectURI, transactionsOnly: true)
            return try await call(nil) { try await api.createLinkToken(basic) }.linkToken
        }
    }

    /// Exchange Link's public token and create the item. Refuses a second item for the same institution
    /// before any exchange happens (Trial slots are permanent). The access token goes to the vault only.
    public func completeLink(publicToken: String, institutionID: String?, institutionName: String) async throws -> Item {
        if let institutionID {
            let existing = try await store.loadItems()
            if let duplicate = existing.first(where: { $0.institutionID == institutionID }) {
                throw SyncError.duplicateInstitution(duplicate.institutionName)
            }
        }
        let api = self.api
        let exchange = try await call(nil) { try await api.exchangePublicToken(publicToken) }
        try vault.setAccessToken(exchange.accessToken, itemID: exchange.itemId)
        let item = Item(id: exchange.itemId, institutionID: institutionID, institutionName: institutionName)
        try await store.upsertItem(item)
        return item
    }

    /// Update-mode Link finished: clear the login flag so the banner goes away, then sync normally.
    public func markReauthenticated(itemID: String) async throws {
        guard var item = try await store.loadItems().first(where: { $0.id == itemID }) else {
            throw SyncError.itemNotFound(itemID)
        }
        item.status = .ok
        item.lastErrorCode = nil
        try await store.upsertItem(item)
    }

    /// `/item/remove`, then delete the token and the stored item. If Plaid can't be reached the local item stays,
    /// so a retry can still free the connection. Plaid already not knowing the item counts as removed.
    public func removeItem(id: String) async throws {
        if let token = try vault.accessToken(itemID: id) {
            let api = self.api
            do {
                try await call(nil) { try await api.removeItem(accessToken: token) }
            } catch PlaidError.invalidAccessToken {
                // Already gone on Plaid's side.
            }
        }
        try vault.removeAccessToken(itemID: id)
        try await store.deleteItem(id: id)
    }

    /// Pull-to-refresh: live balances for one item, saved as today's snapshots.
    public func refreshBalances(itemID: String) async throws {
        guard let token = try vault.accessToken(itemID: itemID) else { throw SyncError.missingAccessToken(itemID: itemID) }
        let api = self.api
        let response = try await call(nil) { try await api.getBalances(accessToken: token) }
        let accounts = response.accounts.map { $0.toDomain(itemID: itemID, asOf: now()) }
        try await store.upsertAccounts(accounts)
        try await saveSnapshots(accounts)
    }
}
