import Foundation

/// Deterministic in-memory Plaid for tests and the app's Demo mode, serving `SyntheticBank`.
/// Supports the link flow, cursor pagination, and switches for the failures the sync engine must survive.
public actor MockPlaidAPI: PlaidAPI {
    public enum Endpoint: String, Sendable, CaseIterable {
        case linkTokenCreate, publicTokenExchange, itemGet, itemRemove, accountsGet, balanceGet, transactionsSync
        case recurring, liabilities, holdings, investmentTransactions, institution, sandboxPublicToken, sandboxResetLogin
    }

    public struct Call: Sendable, Equatable {
        public var endpoint: Endpoint
        public var institutionID: String?
        /// Endpoint-specific detail: the cursor for sync, "start...end@offset" for investment transactions.
        public var detail: String?
    }

    public private(set) var bank: SyntheticBank
    public private(set) var calls: [Call] = []

    private var accessTokens: [String: String] = [:]      // access token → institution id
    private var publicTokens: [String: String] = [:]      // public token → institution id
    private var removedInstitutions: Set<String> = []
    private var loginRequired: Set<String> = []
    private var productNotReady: [Endpoint: Int] = [:]    // endpoint → remaining failing calls (Int.max = until cleared)
    private var scripted: [Endpoint: [ScriptedFailure]] = [:]
    private var mutationInjections = 0
    private var extraTransactions: [String: [PlaidTransaction]] = [:]
    private var extraInvestment: [PlaidInvestmentTransaction] = []
    private var removedInvestmentIDs: Set<String> = []
    private var linkCounter = 0
    private var pagesServed: [String: Int] = [:]

    private struct ScriptedFailure {
        var error: PlaidError
        var skip: Int
        var institutionID: String?
    }

    public init(today: DayKey, seed: UInt64 = SyntheticBank.defaultSeed) {
        self.bank = SyntheticBank.generate(today: today, seed: seed)
    }

    public init(bank: SyntheticBank) { self.bank = bank }

    // MARK: Test and demo controls

    public var institutionIDs: [String] { bank.institutions.map(\.id) }

    /// While on, every call for the institution fails with ITEM_LOGIN_REQUIRED and `/item/get` reports it.
    public func setLoginRequired(_ on: Bool, institutionID: String) {
        if on { loginRequired.insert(institutionID) } else { loginRequired.remove(institutionID) }
    }

    /// PRODUCT_NOT_READY for the next `times` calls to the endpoint (default: until cleared with `times: 0`).
    public func setProductNotReady(_ endpoint: Endpoint, times: Int = .max) {
        productNotReady[endpoint] = times > 0 ? times : nil
    }

    /// The next `times` paginated sync calls (those carrying a cursor) fail with
    /// TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION.
    public func injectMutationDuringPagination(times: Int = 1) { mutationInjections = times }

    /// Make a call fail once. `skippingCalls` lets earlier calls through first (e.g. fail the 2nd sync page).
    public func enqueueFailure(_ error: PlaidError, on endpoint: Endpoint, skippingCalls skip: Int = 0, institutionID: String? = nil) {
        scripted[endpoint, default: []].append(ScriptedFailure(error: error, skip: skip, institutionID: institutionID))
    }

    /// New activity that appears after the current end of an institution's history (picked up by the saved cursor).
    public func appendTransactions(_ transactions: [PlaidTransaction], institutionID: String) {
        extraTransactions[institutionID, default: []] += transactions
    }

    /// A trade that shows up at the bank after the first fetch (served by `getInvestmentTransactions`).
    public func appendInvestmentTransactions(_ transactions: [PlaidInvestmentTransaction]) {
        extraInvestment += transactions
    }

    /// A trade the bank canceled: it is no longer returned.
    public func removeInvestmentTransaction(id: String) { removedInvestmentIDs.insert(id) }

    public func calls(to endpoint: Endpoint) -> [Call] { calls.filter { $0.endpoint == endpoint } }
    public func clearCalls() { calls = [] }

    // MARK: Link

    public func createLinkToken(_ request: LinkTokenCreateRequest) async throws -> LinkTokenCreateResponse {
        try record(.linkTokenCreate)
        return LinkTokenCreateResponse(linkToken: "link-sandbox-demo-\(request.accessToken == nil ? "new" : "update")", expiration: nil)
    }

    public func sandboxCreatePublicToken(institutionID: String, products: [String]) async throws -> String {
        try record(.sandboxPublicToken, institutionID: institutionID)
        guard bank.institution(id: institutionID) != nil else {
            throw PlaidError.other(code: "INVALID_INSTITUTION", message: "Unknown institution.")
        }
        linkCounter += 1
        let token = "public-sandbox-demo-\(institutionID)-\(linkCounter)"
        publicTokens[token] = institutionID
        return token
    }

    public func exchangePublicToken(_ publicToken: String) async throws -> PublicTokenExchangeResponse {
        try record(.publicTokenExchange)
        guard let institutionID = publicTokens.removeValue(forKey: publicToken),
              let institution = bank.institution(id: institutionID) else {
            throw PlaidError.other(code: "INVALID_PUBLIC_TOKEN", message: "That link session is not valid.")
        }
        removedInstitutions.remove(institutionID)
        let token = "access-sandbox-demo-\(institutionID)"
        accessTokens[token] = institutionID
        return PublicTokenExchangeResponse(accessToken: token, itemId: institution.itemID)
    }

    public func getInstitution(id: String) async throws -> PlaidInstitution {
        try record(.institution, institutionID: id)
        guard let institution = bank.institution(id: id) else {
            throw PlaidError.other(code: "INVALID_INSTITUTION", message: "Unknown institution.")
        }
        return PlaidInstitution(institutionId: id, name: institution.name, products: ["transactions"])
    }

    public func sandboxResetLogin(accessToken: String) async throws {
        let institutionID = try institution(for: accessToken)
        try record(.sandboxResetLogin, institutionID: institutionID)
        loginRequired.insert(institutionID)
    }

    // MARK: Item and accounts

    public func getItem(accessToken: String) async throws -> ItemGetResponse {
        let institutionID = try institution(for: accessToken)
        try record(.itemGet, institutionID: institutionID)
        try fail(.itemGet, institutionID)
        let error = loginRequired.contains(institutionID)
            ? PlaidErrorBody(errorType: "ITEM_ERROR", errorCode: "ITEM_LOGIN_REQUIRED",
                             errorMessage: "the login details of this item have changed", displayMessage: "Sign in again.")
            : nil
        let institution = bank.institution(id: institutionID)
        let item = PlaidItem(itemId: institution?.itemID ?? institutionID, institutionId: institutionID, error: error)
        return ItemGetResponse(item: item, status: nil)
    }

    public func removeItem(accessToken: String) async throws {
        let institutionID = try institution(for: accessToken)
        try record(.itemRemove, institutionID: institutionID)
        try fail(.itemRemove, institutionID)
        accessTokens[accessToken] = nil
        removedInstitutions.insert(institutionID)
    }

    public func getAccounts(accessToken: String) async throws -> AccountsGetResponse {
        try serveAccounts(accessToken, endpoint: .accountsGet)
    }

    public func getBalances(accessToken: String) async throws -> AccountsGetResponse {
        try serveAccounts(accessToken, endpoint: .balanceGet)
    }

    private func serveAccounts(_ accessToken: String, endpoint: Endpoint) throws -> AccountsGetResponse {
        let institutionID = try gate(accessToken, endpoint)
        return AccountsGetResponse(accounts: bank.accounts(for: institutionID), item: nil)
    }

    // MARK: Transactions

    /// The cursor is "c<n>": n rows already delivered. Everything is delivered as `added`, oldest first.
    public func syncTransactions(accessToken: String, cursor: String?, count: Int) async throws -> TransactionsSyncResponse {
        let institutionID = try institution(for: accessToken)
        try record(.transactionsSync, institutionID: institutionID, detail: cursor ?? "")
        try fail(.transactionsSync, institutionID)
        if loginRequired.contains(institutionID) { throw PlaidError.itemLoginRequired }
        try notReady(.transactionsSync)
        if let cursor, !cursor.isEmpty, mutationInjections > 0 {
            mutationInjections -= 1
            throw PlaidError.mutationDuringPagination
        }
        let all = (bank.transactionsByInstitution[institutionID] ?? []) + (extraTransactions[institutionID] ?? [])
        var offset = 0
        if let cursor, !cursor.isEmpty {
            guard cursor.hasPrefix("c"), let n = Int(cursor.dropFirst()), (0...all.count).contains(n) else {
                throw PlaidError.other(code: "INVALID_TRANSACTIONS_CURSOR", message: "The sync cursor is not valid.")
            }
            offset = n
        }
        let end = min(offset + max(count, 1), all.count)
        let hasMore = end < all.count
        return TransactionsSyncResponse(
            added: Array(all[offset..<end]), nextCursor: "c\(end)", hasMore: hasMore,
            transactionsUpdateStatus: hasMore ? "INITIAL_UPDATE_COMPLETE" : "HISTORICAL_UPDATE_COMPLETE")
    }

    public func getRecurring(accessToken: String) async throws -> RecurringGetResponse {
        let institutionID = try gate(accessToken, .recurring)
        let ids = Set(bank.institution(id: institutionID)?.accountIDs ?? [])
        return RecurringGetResponse(inflowStreams: bank.inflowStreams.filter { ids.contains($0.accountId) },
                                    outflowStreams: bank.outflowStreams.filter { ids.contains($0.accountId) })
    }

    public func getLiabilities(accessToken: String) async throws -> LiabilitiesGetResponse {
        let institutionID = try gate(accessToken, .liabilities)
        let accounts = bank.accounts(for: institutionID)
        let ids = Set(accounts.filter { $0.type == "credit" }.map(\.accountId))
        guard !ids.isEmpty else { throw PlaidError.productUnavailable(code: "NO_LIABILITY_ACCOUNTS") }
        return LiabilitiesGetResponse(accounts: accounts,
                                      liabilities: PlaidLiabilities(credit: bank.creditLiabilities.filter { ids.contains($0.accountId ?? "") }))
    }

    // MARK: Investments

    public func getHoldings(accessToken: String) async throws -> HoldingsGetResponse {
        let institutionID = try gate(accessToken, .holdings)
        let accounts = bank.accounts(for: institutionID)
        let ids = Set(accounts.filter { $0.type == "investment" }.map(\.accountId))
        guard !ids.isEmpty else { throw PlaidError.productUnavailable(code: "PRODUCTS_NOT_SUPPORTED") }
        return HoldingsGetResponse(accounts: accounts, holdings: bank.holdings.filter { ids.contains($0.accountId) },
                                   securities: bank.securities)
    }

    public func getInvestmentTransactions(accessToken: String, start: DayKey, end: DayKey,
                                          offset: Int, count: Int) async throws -> InvestmentTransactionsGetResponse {
        let institutionID = try institution(for: accessToken)
        try record(.investmentTransactions, institutionID: institutionID, detail: "\(start.iso)...\(end.iso)@\(offset)")
        try fail(.investmentTransactions, institutionID)
        if loginRequired.contains(institutionID) { throw PlaidError.itemLoginRequired }
        try notReady(.investmentTransactions)
        let accounts = bank.accounts(for: institutionID)
        let ids = Set(accounts.filter { $0.type == "investment" }.map(\.accountId))
        guard !ids.isEmpty else { throw PlaidError.productUnavailable(code: "PRODUCTS_NOT_SUPPORTED") }
        let matching = (bank.investmentTransactions + extraInvestment).filter {
            !removedInvestmentIDs.contains($0.investmentTransactionId) && ids.contains($0.accountId) && $0.date >= start.iso && $0.date <= end.iso
        }
        let page = Array(matching.dropFirst(max(offset, 0)).prefix(max(count, 1)))
        return InvestmentTransactionsGetResponse(accounts: accounts, investmentTransactions: page, securities: bank.securities,
                                                 totalInvestmentTransactions: matching.count)
    }

    // MARK: Plumbing

    private func institution(for accessToken: String) throws -> String {
        guard let id = accessTokens[accessToken] else { throw PlaidError.invalidAccessToken }
        return id
    }

    private func record(_ endpoint: Endpoint, institutionID: String? = nil, detail: String? = nil) throws {
        calls.append(Call(endpoint: endpoint, institutionID: institutionID, detail: detail))
    }

    /// Resolve the token, log the call, then apply scripted failures, login-required and not-ready switches.
    private func gate(_ accessToken: String, _ endpoint: Endpoint) throws -> String {
        let institutionID = try institution(for: accessToken)
        try record(endpoint, institutionID: institutionID)
        try fail(endpoint, institutionID)
        if loginRequired.contains(institutionID) { throw PlaidError.itemLoginRequired }
        try notReady(endpoint)
        return institutionID
    }

    private func fail(_ endpoint: Endpoint, _ institutionID: String) throws {
        guard var queue = scripted[endpoint],
              let index = queue.firstIndex(where: { $0.institutionID == nil || $0.institutionID == institutionID }) else { return }
        if queue[index].skip > 0 {
            queue[index].skip -= 1
            scripted[endpoint] = queue
            return
        }
        let failure = queue.remove(at: index)
        scripted[endpoint] = queue
        throw failure.error
    }

    private func notReady(_ endpoint: Endpoint) throws {
        guard let remaining = productNotReady[endpoint] else { return }
        if remaining != .max { productNotReady[endpoint] = remaining > 1 ? remaining - 1 : nil }
        throw PlaidError.productNotReady
    }
}
