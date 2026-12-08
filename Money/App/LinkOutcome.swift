/// Result of one Plaid Link session.
enum LinkOutcome: Sendable {
    case success(publicToken: String, institutionID: String, institutionName: String)
    case exited(message: String?)
    case failed(String)
}
