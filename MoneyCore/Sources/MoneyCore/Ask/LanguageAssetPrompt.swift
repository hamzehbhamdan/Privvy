import Foundation

/// When Ask offers Apple's language file, and what it says about it. Typed Ask's meaning model and BERT read with the
/// OS's contextual embedding, which the OS downloads on its own schedule; until it's on the device those two parts
/// can't run and typed Ask runs on the other two with a higher bar. The app checks for the file (`LanguageAsset`) and
/// offers the download: a card in Ask's empty conversation, and a row in Settings' Ask card.
public enum LanguageAssetPrompt {
    /// Where the file stands on this device.
    public enum State: Sendable, Equatable {
        /// Not looked yet.
        case checking
        /// On the device.
        case ready
        /// Not on the device; Apple offers it.
        case missing
        case downloading
        /// The last download didn't finish.
        case failed
        /// The OS has no such file for this device or language.
        case notOffered
    }

    /// Ask's card shows while typing is on and the file is missing (or its download failed), until Not now. A download
    /// that's running always shows its progress.
    public static func showsCard(state: State, typingAvailable: Bool, dismissed: Bool) -> Bool {
        guard typingAvailable else { return false }
        switch state {
        case .downloading: return true
        case .missing, .failed: return !dismissed
        case .checking, .ready, .notOffered: return false
        }
    }

    /// Settings offers Download whenever the file is missing, Not now or not.
    public static func offersDownload(_ state: State) -> Bool {
        state == .missing || state == .failed
    }

    public static let cardTitle = "Better typed questions"

    public static func cardBody(device: String) -> String {
        "Apple's English language file helps Ask understand what you type. It isn't on this \(device) yet. The "
            + "download comes from Apple. Nothing you type is sent."
    }

    public static let download = "Download"
    public static let notNow = "Not now"
    public static let tryAgain = "Try again"

    /// One line for the state, in the card (while it runs or after a failure) and in Settings.
    public static func status(_ state: State, device: String) -> String {
        switch state {
        case .checking: return "Checking for Apple's language file…"
        case .ready: return "Apple's language file is on this \(device)."
        case .missing: return "Apple's language file: Not on this \(device) yet. Typed questions work without it, a little less often."
        case .downloading: return "Downloading Apple's language file…"
        case .failed: return "Apple's language file couldn't download. Try again later."
        case .notOffered: return "Apple doesn't offer its language file for this \(device). Typed questions work without it."
        }
    }

    /// A few words for a settings row with a label beside it (the Mac's).
    public static func shortStatus(_ state: State) -> String {
        switch state {
        case .checking: return "Checking…"
        case .ready: return "Downloaded"
        case .missing: return "Not downloaded"
        case .downloading: return "Downloading…"
        case .failed: return "Couldn't download"
        case .notOffered: return "Not offered for this Mac"
        }
    }
}
