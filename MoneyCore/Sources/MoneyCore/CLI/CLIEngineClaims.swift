// Which command-line connections hold the person's Ollama model, so it is let go exactly once: after the last
// connection that used it has both closed and finished every ask still running. Pure bookkeeping on one actor; the
// caller does the releasing.
import Foundation

public struct CLIEngineClaims<ID: Hashable & Sendable>: Sendable {
    private var inFlight: [ID: Int] = [:]
    private var closedIDs: Set<ID> = []
    private var users: Set<ID> = []

    public init() {}

    /// An ask is about to start. False when the connection has already closed: the ask must not start.
    public mutating func began(_ id: ID) -> Bool {
        guard !closedIDs.contains(id) else { return false }
        inFlight[id, default: 0] += 1
        return true
    }

    /// The ask that is starting uses the person's model.
    public mutating func usedEngine(_ id: ID) { users.insert(id) }

    /// An ask ended (its engine task, not the client's wait for it). True if the model is to be released now.
    public mutating func finished(_ id: ID) -> Bool {
        let left = max((inFlight[id] ?? 0) - 1, 0)
        inFlight[id] = left == 0 ? nil : left
        return left == 0 && closedIDs.contains(id) && drop(id)
    }

    /// The connection closed. True if the model is to be released now; otherwise that waits for its last ask.
    public mutating func closed(_ id: ID) -> Bool {
        closedIDs.insert(id)
        return inFlight[id] == nil && drop(id)
    }

    private mutating func drop(_ id: ID) -> Bool {
        users.remove(id) != nil && users.isEmpty
    }
}
