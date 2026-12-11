// What the `finances` command-line tool may ask the Mac app, and the shape of the answer. See CLIPayloads for the data.
import Foundation

public enum CLIOp: String, Codable, Sendable, CaseIterable {
    case status, unlock, lock, summary, accounts, transactions, spending, budget, bills, networth, cashflow
    case investments, ask, settingsGet, settingsSet
    /// Stops the request running on this connection. The transport reads it itself, so it never reaches the handler
    /// and never gets an answer of its own: the stopped request answers `Cancelled.` in its place.
    case cancel

    /// Changes the app's own settings, so each one needs its own Touch ID, with no window after it.
    public var isElevated: Bool { self == .settingsSet }

    /// False for the ops that work while the CLI is locked (they are how it gets unlocked, or only report that), and
    /// for `cancel`, which only ever stops this connection's own request.
    public var needsUnlock: Bool {
        switch self {
        case .status, .unlock, .lock, .cancel: false
        default: true
        }
    }
}

/// Every field is optional: each op reads the ones it understands.
public struct CLIArgs: Codable, Sendable, Equatable {
    public var month: String?
    public var from: String?
    public var to: String?
    public var limit: Int?
    public var all: Bool?
    public var category: String?
    public var merchant: String?
    public var account: String?
    public var minCents: Int64?
    public var maxCents: Int64?
    public var search: String?
    public var by: String?
    public var months: Int?
    public var history: String?
    public var question: String?
    public var engine: String?
    public var newChat: Bool?
    /// Set by `--save`; the folder itself never leaves the CLI.
    public var wantFiles: Bool?
    public var key: String?
    public var value: String?

    public init(month: String? = nil, from: String? = nil, to: String? = nil, limit: Int? = nil, all: Bool? = nil,
                category: String? = nil, merchant: String? = nil, account: String? = nil, minCents: Int64? = nil,
                maxCents: Int64? = nil, search: String? = nil, by: String? = nil, months: Int? = nil,
                history: String? = nil, question: String? = nil, engine: String? = nil, newChat: Bool? = nil,
                wantFiles: Bool? = nil, key: String? = nil, value: String? = nil) {
        self.month = month; self.from = from; self.to = to; self.limit = limit; self.all = all
        self.category = category; self.merchant = merchant; self.account = account; self.minCents = minCents
        self.maxCents = maxCents; self.search = search; self.by = by; self.months = months; self.history = history
        self.question = question; self.engine = engine; self.newChat = newChat; self.wantFiles = wantFiles
        self.key = key; self.value = value
    }
}

public struct CLIRequest: Codable, Sendable, Equatable {
    public var v: Int
    public var op: CLIOp
    public var interactive: Bool
    public var args: CLIArgs

    public init(v: Int, op: CLIOp, interactive: Bool, args: CLIArgs) {
        self.v = v; self.op = op; self.interactive = interactive; self.args = args
    }
}

public enum CLIErrorKind: String, Codable, Sendable, Equatable {
    case usage, locked
    case notAllowed = "not-allowed"
    case unavailable
    case appUpdated = "app-updated"
    case busy, other

    /// The tool's exit status for this kind of failure.
    public var exitCode: Int32 {
        switch self {
        case .usage: 2
        case .locked: 3
        case .notAllowed: 4
        case .unavailable: 5
        case .appUpdated: 6
        case .busy: 7
        case .other: 1
        }
    }
}

public struct CLIError: Codable, Sendable, Equatable {
    public var kind: CLIErrorKind
    public var message: String

    public init(kind: CLIErrorKind, message: String) {
        self.kind = kind; self.message = message
    }
}

extension CLIError {
    /// The app's refusal for a command that needs the unlock while the CLI is locked, when no prompt may be shown.
    public static let lockedMessage = "Finances is locked. Run `finances unlock` and touch the sensor."
    /// The app's refusal when Lock, or a change that ended the unlock, came while it worked out an answer it had
    /// already let through. (Access turned Off meanwhile gets the access-off refusal instead.)
    public static let lockedWhileAnsweringMessage = "Finances was locked while answering."
    /// What a request stopped by the CLI's cancel frame answers (kind `other`).
    public static let cancelledMessage = "Cancelled."

    /// True only for the plain "locked" refusal: a tool with a person at the terminal may ask again, this time with a
    /// Touch ID prompt. A refused request used up nothing, so asking again costs nothing. A lock that came while the
    /// app was answering, or a Touch ID that wasn't confirmed, is final.
    public var mayAskForTouchID: Bool { kind == .locked && message == Self.lockedMessage }
}

public struct CLIResponse: Codable, Sendable, Equatable {
    public var v: Int
    public var op: CLIOp?
    public var data: CLIPayload?
    public var error: CLIError?

    public init(v: Int, op: CLIOp?, data: CLIPayload?, error: CLIError?) {
        self.v = v; self.op = op; self.data = data; self.error = error
    }
}

/// One case per kind of answer. On the wire it's `{"type":"summary", …the payload's own fields}`.
public enum CLIPayload: Sendable, Equatable {
    case status(CLIStatus)
    case summary(CLISummary)
    case accounts(CLIAccounts)
    case transactions(CLITransactions)
    case spending(CLISpending)
    case budget(CLIBudget)
    case bills(CLIBills)
    case networth(CLINetWorth)
    case cashflow(CLICashFlow)
    case investments(CLIInvestments)
    case answer(CLIAnswer)
    case settings(CLISettings)
    case unlocked(CLIUnlocked)
    case locked(CLILocked)
}

extension CLIPayload: Codable {
    private enum TypeKey: String, CodingKey { case type }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: TypeKey.self)
        switch self {
        case .status(let p): try container.encode("status", forKey: .type); try p.encode(to: encoder)
        case .summary(let p): try container.encode("summary", forKey: .type); try p.encode(to: encoder)
        case .accounts(let p): try container.encode("accounts", forKey: .type); try p.encode(to: encoder)
        case .transactions(let p): try container.encode("transactions", forKey: .type); try p.encode(to: encoder)
        case .spending(let p): try container.encode("spending", forKey: .type); try p.encode(to: encoder)
        case .budget(let p): try container.encode("budget", forKey: .type); try p.encode(to: encoder)
        case .bills(let p): try container.encode("bills", forKey: .type); try p.encode(to: encoder)
        case .networth(let p): try container.encode("networth", forKey: .type); try p.encode(to: encoder)
        case .cashflow(let p): try container.encode("cashflow", forKey: .type); try p.encode(to: encoder)
        case .investments(let p): try container.encode("investments", forKey: .type); try p.encode(to: encoder)
        case .answer(let p): try container.encode("answer", forKey: .type); try p.encode(to: encoder)
        case .settings(let p): try container.encode("settings", forKey: .type); try p.encode(to: encoder)
        case .unlocked(let p): try container.encode("unlocked", forKey: .type); try p.encode(to: encoder)
        case .locked(let p): try container.encode("locked", forKey: .type); try p.encode(to: encoder)
        }
    }

    public init(from decoder: any Decoder) throws {
        let type = try decoder.container(keyedBy: TypeKey.self).decode(String.self, forKey: .type)
        switch type {
        case "status": self = .status(try CLIStatus(from: decoder))
        case "summary": self = .summary(try CLISummary(from: decoder))
        case "accounts": self = .accounts(try CLIAccounts(from: decoder))
        case "transactions": self = .transactions(try CLITransactions(from: decoder))
        case "spending": self = .spending(try CLISpending(from: decoder))
        case "budget": self = .budget(try CLIBudget(from: decoder))
        case "bills": self = .bills(try CLIBills(from: decoder))
        case "networth": self = .networth(try CLINetWorth(from: decoder))
        case "cashflow": self = .cashflow(try CLICashFlow(from: decoder))
        case "investments": self = .investments(try CLIInvestments(from: decoder))
        case "answer": self = .answer(try CLIAnswer(from: decoder))
        case "settings": self = .settings(try CLISettings(from: decoder))
        case "unlocked": self = .unlocked(try CLIUnlocked(from: decoder))
        case "locked": self = .locked(try CLILocked(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: TypeKey.type, in: try decoder.container(keyedBy: TypeKey.self),
                                                   debugDescription: "unknown payload type")
        }
    }
}
