import Foundation
import Synchronization
import Testing
@testable import MoneyCore

private final class FakeTransport: HTTPTransport {
    private let requests = Mutex<[HTTPRequest]>([])
    private let responder: @Sendable (HTTPRequest) throws -> HTTPResponse

    init(_ responder: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) { self.responder = responder }

    var sent: [HTTPRequest] { requests.withLock { $0 } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0.append(request) }
        return try responder(request)
    }
}

@Suite("Plaid errors and live client")
struct PlaidClientTests {
    private let credentials = PlaidCredentials(clientID: "client-xyz", secret: "secret-abc", environment: .sandbox)

    private func body(_ code: String, message: String = "m") -> PlaidErrorBody {
        PlaidErrorBody(errorType: "T", errorCode: code, errorMessage: message, displayMessage: nil, requestId: "r")
    }

    @Test func errorBodyDecodes() throws {
        let json = """
        {"error_type": "ITEM_ERROR", "error_code": "ITEM_LOGIN_REQUIRED", "error_message": "login details changed",
         "display_message": "Sign in again", "request_id": "req1"}
        """
        let decoded = try PlaidCoding.makeDecoder().decode(PlaidErrorBody.self, from: Data(json.utf8))
        #expect(decoded.errorCode == "ITEM_LOGIN_REQUIRED" && decoded.requestId == "req1" && decoded.displayMessage == "Sign in again")
    }

    @Test func codesMapToTypedErrors() {
        #expect(PlaidError(body: body("ITEM_LOGIN_REQUIRED")) == .itemLoginRequired)
        #expect(PlaidError(body: body("PENDING_EXPIRATION")) == .pendingExpiration(code: "PENDING_EXPIRATION"))
        #expect(PlaidError(body: body("PENDING_DISCONNECT")) == .pendingExpiration(code: "PENDING_DISCONNECT"))
        #expect(PlaidError(body: body("PRODUCT_NOT_READY")) == .productNotReady)
        #expect(PlaidError(body: body("RATE_LIMIT_EXCEEDED")) == .rateLimited)
        #expect(PlaidError(body: body("TRANSACTIONS_LIMIT")) != .rateLimited)
        #expect(PlaidError(body: body("TRANSACTIONS_SYNC_LIMIT_RATE_LIMIT")) == .rateLimited)
        #expect(PlaidError(body: body("ACCOUNTS_BALANCE_GET_LIMIT_RATE_LIMIT")) == .rateLimited)
        #expect(PlaidError(body: body("WHATEVER"), httpStatus: 429) == .rateLimited)
        for code in ["INSTITUTION_DOWN", "INSTITUTION_NOT_RESPONDING", "INSTITUTION_NO_LONGER_SUPPORTED"] {
            #expect(PlaidError(body: body(code)) == .institutionUnavailable(code: code))
        }
        #expect(PlaidError(body: body("TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION")) == .mutationDuringPagination)
        #expect(PlaidError(body: body("INVALID_ACCESS_TOKEN")) == .invalidAccessToken)
        for code in ["NO_INVESTMENT_ACCOUNTS", "PRODUCTS_NOT_SUPPORTED", "ADDITIONAL_CONSENT_REQUIRED"] {
            #expect(PlaidError(body: body(code)) == .productUnavailable(code: code))
        }
        #expect(PlaidError(body: body("SOMETHING_ELSE", message: "boom")) == .other(code: "SOMETHING_ELSE", message: "boom"))
    }

    @Test func userMessagesNeverContainTokens() {
        let leaky = body("ODD", message: "bad token access-sandbox-12345678-abcd-ef01-2345-6789abcdef01 for item")
        let error = PlaidError(body: leaky)
        #expect(!error.userMessage.contains("access-sandbox"))
        #expect(error.userMessage.contains("[redacted]"))
        let secretLike = PlaidError.redact("secret 0123456789abcdef0123456789abcdef used")
        #expect(!secretLike.contains("0123456789abcdef0123456789abcdef"))
    }

    @Test func requestsCarryCredentialsInBodyAndVersionHeader() async throws {
        let transport = FakeTransport { _ in
            HTTPResponse(status: 200, data: Data(#"{"item": {"item_id": "i1", "institution_id": "ins_1"}, "request_id": "r"}"#.utf8))
        }
        let api = LivePlaidAPI(credentials: credentials, transport: transport)
        let response = try await api.getItem(accessToken: "access-sandbox-tok")
        #expect(response.item.itemId == "i1")

        let sent = try #require(transport.sent.first)
        #expect(sent.url.absoluteString == "https://sandbox.plaid.com/item/get")
        #expect(sent.method == "POST")
        #expect(sent.headers["Plaid-Version"] == "2020-09-14")
        #expect(sent.headers["Content-Type"] == "application/json")
        #expect(sent.timeout == 20)
        let json = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(json["client_id"] as? String == "client-xyz")
        #expect(json["secret"] as? String == "secret-abc")
        #expect(json["access_token"] as? String == "access-sandbox-tok")
    }

    @Test func plaidErrorBodiesBecomeTypedErrors() async throws {
        let transport = FakeTransport { _ in
            HTTPResponse(status: 400, data: Data(#"{"error_type": "ITEM_ERROR", "error_code": "ITEM_LOGIN_REQUIRED", "error_message": "x", "request_id": "r"}"#.utf8))
        }
        let api = LivePlaidAPI(credentials: credentials, transport: transport)
        await #expect(throws: PlaidError.itemLoginRequired) { _ = try await api.getAccounts(accessToken: "t") }

        let limited = FakeTransport { _ in HTTPResponse(status: 429, data: Data("busy".utf8)) }
        let api2 = LivePlaidAPI(credentials: credentials, transport: limited)
        await #expect(throws: PlaidError.rateLimited) { _ = try await api2.getAccounts(accessToken: "t") }
    }

    @Test func transportFailuresAreSanitized() async {
        let transport = FakeTransport { _ in throw URLError(.notConnectedToInternet) }
        let api = LivePlaidAPI(credentials: credentials, transport: transport)
        await #expect(throws: PlaidError.transport("No internet connection.")) { _ = try await api.getItem(accessToken: "t") }
    }

    @Test func hostAllowlistBlocksOtherServers() async {
        let transport = FakeTransport { _ in HTTPResponse(status: 200, data: Data("{}".utf8)) }
        let evil = LivePlaidAPI(credentials: credentials, transport: transport, baseURL: URL(string: "https://evil.example.com")!)
        await #expect(throws: PlaidError.hostNotAllowed("evil.example.com")) { _ = try await evil.getItem(accessToken: "t") }
        let insecure = LivePlaidAPI(credentials: credentials, transport: transport, baseURL: URL(string: "http://sandbox.plaid.com")!)
        await #expect(throws: PlaidError.self) { _ = try await insecure.getItem(accessToken: "t") }
        #expect(transport.sent.isEmpty)
        #expect(LivePlaidAPI.allowedHosts == ["sandbox.plaid.com", "production.plaid.com"])
    }

    @Test func syncPageSizeIsCappedAt500() async throws {
        let transport = FakeTransport { _ in
            HTTPResponse(status: 200, data: Data(#"{"added": [], "modified": [], "removed": [], "next_cursor": "n", "has_more": false}"#.utf8))
        }
        let api = LivePlaidAPI(credentials: credentials, transport: transport)
        _ = try await api.syncTransactions(accessToken: "t", cursor: nil, count: 9000)
        let json = try #require(JSONSerialization.jsonObject(with: transport.sent[0].body) as? [String: Any])
        #expect(json["count"] as? Int == 500)
        #expect(json["cursor"] == nil)
    }

    @Test func factoryBuildsByMode() throws {
        let vault = InMemoryVault()
        #expect(try PlaidClientFactory.makeAPI(mode: .demo, vault: vault, demoToday: DayKey(2026, 3, 14)) is MockPlaidAPI)
        #expect(throws: PlaidClientError.missingCredentials(.production)) {
            _ = try PlaidClientFactory.makeAPI(mode: .production, vault: vault)
        }
        try vault.setPlaidCredentials(credentials)
        #expect(try PlaidClientFactory.makeAPI(mode: .sandbox, vault: vault) is LivePlaidAPI)
    }
}
