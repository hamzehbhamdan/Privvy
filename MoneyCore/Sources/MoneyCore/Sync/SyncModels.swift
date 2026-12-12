import Foundation

public enum SyncMode: String, Sendable {
    /// Foreground: everything, looping `/transactions/sync` until `has_more == false`.
    case full
    /// Background (SPEC 12): `/item/get`, `/accounts/get`, one `/transactions/sync` page, snapshots.
    case light
    /// Re-downloads every item's full history: transactions from a nil cursor (replacing what is stored),
    /// liabilities regardless of the 24-hour limit, holdings, recurring, and the full investment window.
    case rebuild
}

public enum ItemSyncResult: Sendable, Equatable {
    case success
    /// The bank needs the user to sign in again (Link update mode).
    case loginRequired
    /// History or a product is still being prepared. Retry at `retryAfter`.
    case notReady(retryAfter: Date)
    /// Safe to show. Contains no tokens.
    case failed(message: String)
}

public struct ItemSyncOutcome: Sendable, Equatable {
    public var itemID: String
    public var institutionName: String
    public var result: ItemSyncResult
    public var newTransactions: Int

    public init(itemID: String, institutionName: String, result: ItemSyncResult, newTransactions: Int) {
        self.itemID = itemID
        self.institutionName = institutionName
        self.result = result
        self.newTransactions = newTransactions
    }
}

public struct SyncReport: Sendable, Equatable {
    public var mode: SyncMode
    public var startedAt: Date
    public var finishedAt: Date
    public var outcomes: [ItemSyncOutcome]
    /// True when the deadline cut the run short. Items never reached have no outcome.
    public var stoppedForDeadline: Bool
    /// Set when the item list itself could not be read.
    public var storeError: String?

    public var newTransactions: Int { outcomes.reduce(0) { $0 + $1.newTransactions } }
    public var allSucceeded: Bool {
        storeError == nil && !stoppedForDeadline && outcomes.allSatisfy { $0.result == .success }
    }
}

/// Retry schedule for "history not ready" and "product not ready": 1, 2, 5, 10 minutes (SPEC 5.1).
public struct BackoffPolicy: Sendable, Equatable {
    public var delays: [TimeInterval]

    public init(delays: [TimeInterval] = [60, 120, 300, 600]) {
        self.delays = delays.isEmpty ? [60] : delays
    }

    /// Seconds to wait after the given number of consecutive not-ready results (1 = first). Caps at the last delay.
    public func nextRetry(after attempt: Int) -> TimeInterval {
        delays[min(max(attempt, 1), delays.count) - 1]
    }

    public func retryDate(from now: Date, attempt: Int) -> Date {
        now.addingTimeInterval(nextRetry(after: attempt))
    }
}

public enum SyncError: Error, Sendable, Equatable, LocalizedError {
    /// An item for this institution already exists. Never create duplicates: Trial slots are permanent.
    case duplicateInstitution(String)
    case missingAccessToken(itemID: String)
    case itemNotFound(String)
    /// A sync of the bank holds its claim (`SyncStore.beginItemSync`); `background` when it's the background refresh.
    case alreadySyncing(background: Bool)

    public var errorDescription: String? {
        switch self {
        case .duplicateInstitution(let name):
            "\(name) is already connected. Use the existing connection instead of adding it again."
        case .missingAccessToken:
            "This connection's access token is missing. Reconnect the account."
        case .itemNotFound:
            "That connection no longer exists."
        case .alreadySyncing(let background):
            background ? "Already syncing in the background. Try again in a moment." : "Already syncing. Try again in a moment."
        }
    }
}
