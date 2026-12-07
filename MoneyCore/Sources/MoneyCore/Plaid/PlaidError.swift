import Foundation

/// Plaid's error body: `{error_type, error_code, error_message, display_message, request_id}`.
public struct PlaidErrorBody: Codable, Hashable, Sendable {
    public var errorType: String?
    public var errorCode: String?
    public var errorMessage: String?
    public var displayMessage: String?
    public var requestId: String?

    public init(errorType: String? = nil, errorCode: String? = nil, errorMessage: String? = nil,
                displayMessage: String? = nil, requestId: String? = nil) {
        self.errorType = errorType
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.displayMessage = displayMessage
        self.requestId = requestId
    }
}

/// Typed Plaid and transport failures. Messages never include tokens.
public enum PlaidError: Error, Sendable, Equatable, LocalizedError {
    case itemLoginRequired
    /// PENDING_EXPIRATION or PENDING_DISCONNECT: still works, but the user must re-authenticate soon.
    case pendingExpiration(code: String)
    case productNotReady
    case rateLimited
    case institutionUnavailable(code: String)
    case mutationDuringPagination
    case invalidAccessToken
    /// NO_INVESTMENT_ACCOUNTS, PRODUCTS_NOT_SUPPORTED, ADDITIONAL_CONSENT_REQUIRED and friends.
    case productUnavailable(code: String)
    case transport(String)
    case hostNotAllowed(String)
    case invalidResponse
    case other(code: String, message: String)

    static let productUnavailableCodes: Set<String> = [
        "NO_INVESTMENT_ACCOUNTS", "NO_LIABILITY_ACCOUNTS", "PRODUCTS_NOT_SUPPORTED", "ADDITIONAL_CONSENT_REQUIRED",
        "INVALID_PRODUCT", "PRODUCT_NOT_ENABLED", "PRODUCT_NOT_ALLOWED", "ACCESS_NOT_GRANTED", "NO_ACCOUNTS"
    ]

    public init(body: PlaidErrorBody, httpStatus: Int? = nil) {
        let code = (body.errorCode ?? "").uppercased()
        switch code {
        case "ITEM_LOGIN_REQUIRED": self = .itemLoginRequired
        case "PENDING_EXPIRATION", "PENDING_DISCONNECT": self = .pendingExpiration(code: code)
        case "PRODUCT_NOT_READY": self = .productNotReady
        case "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION": self = .mutationDuringPagination
        case "INVALID_ACCESS_TOKEN", "ITEM_NOT_FOUND": self = .invalidAccessToken
        case "INSTITUTION_DOWN", "INSTITUTION_NOT_RESPONDING", "INSTITUTION_NO_LONGER_SUPPORTED":
            self = .institutionUnavailable(code: code)
        default:
            if code.hasSuffix("_RATE_LIMIT") || code.hasSuffix("RATE_LIMIT_EXCEEDED") || httpStatus == 429 {
                self = .rateLimited
            } else if Self.productUnavailableCodes.contains(code) {
                self = .productUnavailable(code: code)
            } else {
                let message = body.displayMessage ?? body.errorMessage ?? "Unexpected response from Plaid."
                self = .other(code: code.isEmpty ? "UNKNOWN" : code, message: Self.redact(message))
            }
        }
    }

    /// Plaid error code (or a local code for transport problems).
    public var code: String {
        switch self {
        case .itemLoginRequired: "ITEM_LOGIN_REQUIRED"
        case .pendingExpiration(let c), .institutionUnavailable(let c), .productUnavailable(let c): c
        case .productNotReady: "PRODUCT_NOT_READY"
        case .rateLimited: "RATE_LIMIT_EXCEEDED"
        case .mutationDuringPagination: "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"
        case .invalidAccessToken: "INVALID_ACCESS_TOKEN"
        case .transport: "TRANSPORT"
        case .hostNotAllowed: "HOST_NOT_ALLOWED"
        case .invalidResponse: "INVALID_RESPONSE"
        case .other(let c, _): c
        }
    }

    /// Safe to show to the user.
    public var userMessage: String {
        switch self {
        case .itemLoginRequired: "This account needs you to sign in again."
        case .pendingExpiration: "This connection will expire soon. Sign in again to keep it working."
        case .productNotReady: "Plaid is still preparing this data. Try again in a few minutes."
        case .rateLimited: "Plaid is limiting requests right now. Try again in a few minutes."
        case .institutionUnavailable: "The bank isn't responding right now. Showing your last synced data."
        case .mutationDuringPagination: "Your data changed while syncing. Try again."
        case .invalidAccessToken: "Plaid no longer recognizes this connection. Reconnect the account."
        case .productUnavailable(let c): "This account doesn't support that data (\(c))."
        case .transport(let m): m
        case .hostNotAllowed: "Blocked a request to an unexpected server."
        case .invalidResponse: "Plaid sent a response the app couldn't read."
        case .other(_, let m): m
        }
    }

    public var errorDescription: String? { userMessage }

    /// How a failed `/transactions/sync` loop may be retried from the saved cursor.
    enum Restart: Sendable { case immediately, afterDelay, never }

    /// A change made mid-pagination is retried at once; network trouble, an unreadable reply and Plaid 5xx errors
    /// after a pause; everything else (a 4xx, bad request, unknown code) is permanent and fails fast.
    var restart: Restart {
        switch self {
        case .mutationDuringPagination: .immediately
        case .transport, .invalidResponse: .afterDelay
        case .other(let code, _):
            code.hasPrefix("HTTP_5") || code == "INTERNAL_SERVER_ERROR" || code == "PLANNED_MAINTENANCE" ? .afterDelay : .never
        default: .never
        }
    }

    /// Strip anything that looks like a token or secret from text.
    public static func redact(_ text: String) -> String {
        var out = text
        let patterns = [
            "(access|public|link|processor)-(sandbox|production|development)-[A-Za-z0-9\\-]+",
            "[0-9a-fA-F]{30,}"
        ]
        for p in patterns {
            if let regex = try? Regex(p) { out = out.replacing(regex, with: "[redacted]") }
        }
        return out
    }
}
