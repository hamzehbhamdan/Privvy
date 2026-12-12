import Foundation

/// Whose a bank or an imported statement is on this device, decided in one place, and so what may be done to it here.
public enum ItemOwnership: Equatable, Sendable {
    /// The demo's made-up banks and statements, in a store of their own.
    case demo
    /// An imported statement, this device's or one sync brought: either is only ever removed here.
    case imported
    /// A bank linked on this device: its Plaid sign-in is in this device's Keychain.
    case linkedHere
    /// A bank with no Plaid sign-in in this device's Keychain: the other device's (the iPhone's, on the Mac), or one
    /// whose sign-in this device no longer has. Removing it never reaches Plaid, so a bank that lost its sign-in on the
    /// iPhone stays connected at Plaid after it's removed.
    case othersCopy

    /// `signedInHere`: this device's Keychain holds the bank's Plaid sign-in, which alone makes a bank this device's
    /// (one restored with a recovery key included). Asked only for a bank.
    public init(itemID: String, demo: Bool, signedInHere: () -> Bool) {
        if demo {
            self = .demo
        } else if Item.isImported(itemID) {
            self = .imported
        } else {
            self = signedInHere() ? .linkedHere : .othersCopy
        }
    }

    /// This device reaches Plaid: never in a demo, and on the Mac only while sync is off (with it on, the iPhone links,
    /// fixes, refreshes and removes the banks). Linking a bank needs it.
    public static func plaidHere(demo: Bool, isMac: Bool, mode: DeviceSyncMode) -> Bool {
        !demo && (!isMac || DeviceSyncPolicy.macMayUsePlaid(mode: mode))
    }

    /// Its Plaid sync runs on this device.
    public func mayRefresh(plaidHere: Bool) -> Bool {
        plaidHere && self == .linkedHere
    }

    public enum Removal: Equatable, Sendable {
        /// Disconnected at Plaid, which removes it from the store too.
        case atPlaid
        /// Removed from this device's store only.
        case here
        /// Not here: "Do this on your iPhone."
        case onIPhone
    }

    /// How "Remove institution" removes it.
    public func removal(plaidHere: Bool) -> Removal {
        switch self {
        case .demo, .imported: .here
        case .linkedHere: plaidHere ? .atPlaid : .onIPhone
        case .othersCopy: plaidHere ? .here : .onIPhone
        }
    }
}
