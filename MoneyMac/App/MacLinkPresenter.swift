/// Plaid's LinkKit runs on iPhone only. On the Mac, linking a bank is turned off until we decide how the Mac gets
/// bank data without spending more Plaid Trial slots (each Mac link would be a second Item for the same bank).
@MainActor
enum LinkPresenter {
    static func open(linkToken: String) async -> LinkOutcome {
        .failed("Linking a bank isn't available on the Mac yet. Import a statement, or restore a backup from your iPhone.")
    }
}
