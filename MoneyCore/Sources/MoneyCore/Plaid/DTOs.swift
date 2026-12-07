import Foundation

// Plaid wire types. JSON keys are snake_case; `PlaidCoding` converts to/from camelCase automatically,
// so properties are named exactly as the converter produces them (e.g. `accountId`, `isoCurrencyCode`).
// Dollar amounts are `Decimal` and become `Cents` only through `PlaidMoney`.

public enum PlaidCoding {
    public static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    public static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys]
        return e
    }
}

// MARK: - Link

public struct LinkTokenCreateRequest: Codable, Hashable, Sendable {
    public struct User: Codable, Hashable, Sendable {
        public var clientUserId: String
    }

    public struct TransactionsConfig: Codable, Hashable, Sendable {
        public var daysRequested: Int
    }

    public var clientName: String = "Money"
    public var language: String = "en"
    public var countryCodes: [String] = ["US"]
    public var user: User
    public var products: [String]?
    public var requiredIfSupportedProducts: [String]?
    public var optionalProducts: [String]?
    public var transactions: TransactionsConfig?
    /// Set for update mode (re-authentication). Products are omitted then.
    public var accessToken: String?
    public var redirectUri: String?

    /// New link: transactions required (Plaid needs at least one product in `products`), liabilities where
    /// supported, investments optional, 730 days of history. `transactionsOnly` drops the extras, for plans
    /// that don't include them.
    public static func newLink(clientUserID: String, redirectURI: String? = nil, transactionsOnly: Bool = false) -> LinkTokenCreateRequest {
        LinkTokenCreateRequest(user: User(clientUserId: clientUserID),
                               products: ["transactions"],
                               requiredIfSupportedProducts: transactionsOnly ? nil : ["liabilities"],
                               optionalProducts: transactionsOnly ? nil : ["investments"],
                               transactions: TransactionsConfig(daysRequested: 730),
                               redirectUri: redirectURI)
    }

    public static func update(clientUserID: String, accessToken: String, redirectURI: String? = nil) -> LinkTokenCreateRequest {
        LinkTokenCreateRequest(user: User(clientUserId: clientUserID), accessToken: accessToken, redirectUri: redirectURI)
    }
}

public struct LinkTokenCreateResponse: Codable, Hashable, Sendable {
    public var linkToken: String
    public var expiration: String?
    public var requestId: String?
}

public struct PublicTokenExchangeRequest: Codable, Hashable, Sendable {
    public var publicToken: String
}

public struct PublicTokenExchangeResponse: Codable, Hashable, Sendable {
    public var accessToken: String
    public var itemId: String
    public var requestId: String?
}

/// Body for every endpoint that only needs the access token.
public struct AccessTokenRequest: Codable, Hashable, Sendable {
    public var accessToken: String
}

// MARK: - Item

public struct PlaidItem: Codable, Hashable, Sendable {
    public var itemId: String
    public var institutionId: String?
    public var institutionName: String?
    public var error: PlaidErrorBody?
    public var availableProducts: [String]?
    public var billedProducts: [String]?
    public var consentExpirationTime: String?
}

public struct PlaidProductStatus: Codable, Hashable, Sendable {
    public var lastSuccessfulUpdate: String?
    public var lastFailedUpdate: String?
}

public struct PlaidItemStatusInfo: Codable, Hashable, Sendable {
    public var transactions: PlaidProductStatus?
    public var investments: PlaidProductStatus?
}

public struct ItemGetResponse: Codable, Hashable, Sendable {
    public var item: PlaidItem
    public var status: PlaidItemStatusInfo?
    public var requestId: String?
}

public struct ItemRemoveResponse: Codable, Hashable, Sendable {
    public var requestId: String?
}

// MARK: - Accounts

public struct PlaidBalances: Codable, Hashable, Sendable {
    public var available: Decimal?
    public var current: Decimal?
    public var limit: Decimal?
    public var isoCurrencyCode: String?
    public var unofficialCurrencyCode: String?
}

public struct PlaidAccount: Codable, Hashable, Sendable {
    public var accountId: String
    public var balances: PlaidBalances
    public var mask: String?
    public var name: String
    public var officialName: String?
    public var subtype: String?
    public var type: String
}

public struct AccountsGetResponse: Codable, Hashable, Sendable {
    public var accounts: [PlaidAccount]
    public var item: PlaidItem?
    public var requestId: String?
}

// MARK: - Institutions and sandbox

public struct InstitutionsGetByIdRequest: Codable, Hashable, Sendable {
    public var institutionId: String
    public var countryCodes: [String] = ["US"]
}

public struct PlaidInstitution: Codable, Hashable, Sendable {
    public var institutionId: String
    public var name: String
    public var products: [String]?
}

public struct InstitutionsGetByIdResponse: Codable, Hashable, Sendable {
    public var institution: PlaidInstitution
}

public struct SandboxPublicTokenCreateRequest: Codable, Hashable, Sendable {
    public struct Options: Codable, Hashable, Sendable {
        public struct Transactions: Codable, Hashable, Sendable {
            public var daysRequested: Int
        }
        public var transactions: Transactions?
    }

    public var institutionId: String
    public var initialProducts: [String]
    public var options: Options?
}

public struct SandboxPublicTokenCreateResponse: Codable, Hashable, Sendable {
    public var publicToken: String
}

public struct SandboxItemResetLoginResponse: Codable, Hashable, Sendable {
    public var resetLogin: Bool
}
