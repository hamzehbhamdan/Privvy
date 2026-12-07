import Foundation

/// Everything the app needs from Plaid. `LivePlaidAPI` talks to Plaid; `MockPlaidAPI` serves the demo dataset.
/// A broker-backed implementation could replace the live one without touching callers (SPEC 5.1).
public protocol PlaidAPI: Sendable {
    func createLinkToken(_ request: LinkTokenCreateRequest) async throws -> LinkTokenCreateResponse
    func exchangePublicToken(_ publicToken: String) async throws -> PublicTokenExchangeResponse

    func getItem(accessToken: String) async throws -> ItemGetResponse
    func removeItem(accessToken: String) async throws

    /// Cached balances.
    func getAccounts(accessToken: String) async throws -> AccountsGetResponse
    /// Live balances (pull to refresh).
    func getBalances(accessToken: String) async throws -> AccountsGetResponse

    func syncTransactions(accessToken: String, cursor: String?, count: Int) async throws -> TransactionsSyncResponse
    func getRecurring(accessToken: String) async throws -> RecurringGetResponse
    func getLiabilities(accessToken: String) async throws -> LiabilitiesGetResponse
    func getHoldings(accessToken: String) async throws -> HoldingsGetResponse
    func getInvestmentTransactions(accessToken: String, start: DayKey, end: DayKey,
                                   offset: Int, count: Int) async throws -> InvestmentTransactionsGetResponse

    func getInstitution(id: String) async throws -> PlaidInstitution

    func sandboxCreatePublicToken(institutionID: String, products: [String]) async throws -> String
    func sandboxResetLogin(accessToken: String) async throws
}

/// Direct Plaid client (SPEC D1: secret on device, Keychain). Only Plaid's two hosts are reachable.
public struct LivePlaidAPI: PlaidAPI {
    public static let allowedHosts: Set<String> = ["sandbox.plaid.com", "production.plaid.com"]
    public static let plaidVersion = "2020-09-14"

    private let credentials: PlaidCredentials
    private let transport: any HTTPTransport
    private let baseURL: URL
    private let timeout: TimeInterval

    /// `baseURL` defaults to the environment's host; it exists so tests can prove the allowlist holds.
    public init(credentials: PlaidCredentials, transport: any HTTPTransport = URLSessionTransport(),
                baseURL: URL? = nil, timeout: TimeInterval = 20) {
        self.credentials = credentials
        self.transport = transport
        self.baseURL = baseURL ?? credentials.environment.baseURL
        self.timeout = timeout
    }

    // MARK: Endpoints

    public func createLinkToken(_ request: LinkTokenCreateRequest) async throws -> LinkTokenCreateResponse {
        try await post("link/token/create", request)
    }

    public func exchangePublicToken(_ publicToken: String) async throws -> PublicTokenExchangeResponse {
        try await post("item/public_token/exchange", PublicTokenExchangeRequest(publicToken: publicToken))
    }

    public func getItem(accessToken: String) async throws -> ItemGetResponse {
        try await post("item/get", AccessTokenRequest(accessToken: accessToken))
    }

    public func removeItem(accessToken: String) async throws {
        let _: ItemRemoveResponse = try await post("item/remove", AccessTokenRequest(accessToken: accessToken))
    }

    public func getAccounts(accessToken: String) async throws -> AccountsGetResponse {
        try await post("accounts/get", AccessTokenRequest(accessToken: accessToken))
    }

    public func getBalances(accessToken: String) async throws -> AccountsGetResponse {
        try await post("accounts/balance/get", AccessTokenRequest(accessToken: accessToken))
    }

    public func syncTransactions(accessToken: String, cursor: String?, count: Int) async throws -> TransactionsSyncResponse {
        try await post("transactions/sync", TransactionsSyncRequest(accessToken: accessToken, cursor: cursor, count: min(max(count, 1), 500)))
    }

    public func getRecurring(accessToken: String) async throws -> RecurringGetResponse {
        try await post("transactions/recurring/get", AccessTokenRequest(accessToken: accessToken))
    }

    public func getLiabilities(accessToken: String) async throws -> LiabilitiesGetResponse {
        try await post("liabilities/get", AccessTokenRequest(accessToken: accessToken))
    }

    public func getHoldings(accessToken: String) async throws -> HoldingsGetResponse {
        try await post("investments/holdings/get", AccessTokenRequest(accessToken: accessToken))
    }

    public func getInvestmentTransactions(accessToken: String, start: DayKey, end: DayKey,
                                          offset: Int, count: Int) async throws -> InvestmentTransactionsGetResponse {
        let request = InvestmentTransactionsGetRequest(
            accessToken: accessToken, startDate: start.iso, endDate: end.iso,
            options: .init(offset: offset, count: count))
        return try await post("investments/transactions/get", request)
    }

    public func getInstitution(id: String) async throws -> PlaidInstitution {
        let response: InstitutionsGetByIdResponse = try await post("institutions/get_by_id", InstitutionsGetByIdRequest(institutionId: id))
        return response.institution
    }

    public func sandboxCreatePublicToken(institutionID: String, products: [String]) async throws -> String {
        let request = SandboxPublicTokenCreateRequest(
            institutionId: institutionID, initialProducts: products,
            options: .init(transactions: .init(daysRequested: 730)))
        let response: SandboxPublicTokenCreateResponse = try await post("sandbox/public_token/create", request)
        return response.publicToken
    }

    public func sandboxResetLogin(accessToken: String) async throws {
        let _: SandboxItemResetLoginResponse = try await post("sandbox/item/reset_login", AccessTokenRequest(accessToken: accessToken))
    }

    // MARK: Transport

    private func post<Request: Encodable, Response: Decodable>(_ path: String, _ request: Request) async throws -> Response {
        let httpRequest = try buildRequest(path: path, body: request)
        let response: HTTPResponse
        do {
            response = try await transport.send(httpRequest)
        } catch let error as PlaidError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw PlaidError.transport(Self.message(for: error))
        } catch {
            throw PlaidError.transport("The network request failed.")
        }

        guard (200..<300).contains(response.status) else { throw Self.error(from: response) }
        do {
            return try PlaidCoding.makeDecoder().decode(Response.self, from: response.data)
        } catch {
            throw PlaidError.invalidResponse
        }
    }

    private func buildRequest(path: String, body: some Encodable) throws -> HTTPRequest {
        guard baseURL.scheme == "https", let host = baseURL.host?.lowercased(), Self.allowedHosts.contains(host) else {
            throw PlaidError.hostNotAllowed(baseURL.host ?? "unknown")
        }
        // Plaid wants client_id and secret in the JSON body, next to the endpoint's own fields.
        let encoded = try PlaidCoding.makeEncoder().encode(body)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw PlaidError.invalidResponse
        }
        object["client_id"] = credentials.clientID
        object["secret"] = credentials.secret
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return HTTPRequest(
            url: baseURL.appendingPathComponent(path),
            headers: ["Content-Type": "application/json", "Plaid-Version": Self.plaidVersion],
            body: data, timeout: timeout)
    }

    private static func error(from response: HTTPResponse) -> PlaidError {
        if let body = try? PlaidCoding.makeDecoder().decode(PlaidErrorBody.self, from: response.data), body.errorCode != nil {
            return PlaidError(body: body, httpStatus: response.status)
        }
        if response.status == 429 { return .rateLimited }
        return .other(code: "HTTP_\(response.status)", message: "Plaid returned an unexpected response (HTTP \(response.status)).")
    }

    private static func message(for error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: "No internet connection."
        case .timedOut: "Plaid took too long to respond."
        default: "Couldn't reach Plaid."
        }
    }
}
