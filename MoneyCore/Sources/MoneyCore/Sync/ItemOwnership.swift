import Foundation

/// Whose a bank or an imported statement is on this device, decided in one place, and so what may be done to it here.
public enum ItemOwnership: Equatable, Sendable {
    /// The demo's made-up banks and statements, in a store of their own.
    case demo
    /// A statement imported on this device.
    case imported
    /// A bank linked on this device: its Plaid sign-in is in this device's Keychain.
    case linkedHere
    /// The other device's: a statement sync brought, or a bank with no sign-in here (the iPhone's, on the Mac).
    case othersCopy(bank: Bool)

    /// `received`: sync holds the item as the other device's. `signedInHere`: this device's Keychain holds the bank's
    /// Plaid sign-in, which alone makes a bank this device's (one restored with a recovery key included).
    public init(itemID: String, demo: Bool, received: Bool, signedInHere: Bool) {
        if demo {
            self = .demo
        } else if Item.isImported(itemID) {
            self = received ? .othersCopy(bank: false) : .imported
        } else {
            self = signedInHere ? .linkedHere : .othersCopy(bank: true)
        }
    }

    /// This device reaches Plaid: never in a demo, and on the Mac only while sync is off (with it on, the iPhone links,
    /// fixes, refreshes and removes the banks). Linking a bank needs it.
    public static func plaidHere(demo: Bool, isMac: Bool, mode: DeviceSyncMode) -> Bool {
        !demo && (!isMac || DeviceSyncPolicy.macMayUsePlaid(mode: mode))
    }

    public var isOthersCopy: Bool {
        if case .othersCopy = self { true } else { false }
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
        case .demo, .imported, .othersCopy(bank: false): .here
        case .linkedHere: plaidHere ? .atPlaid : .onIPhone
        case .othersCopy(bank: true): plaidHere ? .here : .onIPhone
        }
    }
}
