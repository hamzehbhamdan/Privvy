import Foundation

/// The iCloud deletes this device still owes (Task 16, fix round 1), kept in `DeviceSyncState` so a failed delete is
/// never dropped: a group's recovery seals (`SyncRecovery` and `SyncRecoveryBanks`, which hold the bank logins sealed
/// to a recovery key), an engine's records from before the update (v1, readable by Apple without Advanced Data
/// Protection), and this device's own bundles when leaving iCloud couldn't delete them (final review, minor 1). Each is owed in the iCloud account it was owed in, and is tried, and confirmed, only there: another
/// account would answer "not there" for records it never held (Q2). Each stays until that account confirms its
/// delete (a record already gone there counts). Account identifiers are opaque: kept only here, in the state file,
/// never logged or shown.
public struct ICloudOwedDeletes: Codable, Equatable, Sendable {
    public struct Item: Codable, Hashable, Sendable, Comparable {
        public enum Kind: String, Codable, Sendable, Comparable {
            /// The group's two recovery seals; `id` is the group (32 lowercase hex characters).
            case recoverySeals
            /// An engine's records from before the update; `id` is the engine ID.
            case legacyRecords
            /// A device's own bundle (manifest and chunks) left in iCloud when it stopped using iCloud; `id` is the
            /// device (32 lowercase hex characters). Sealed to the group's sync key, so unreadable, but not to be left.
            case ownBundles

            public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        }

        public let kind: Kind
        public let id: String
        /// The account it's owed in, or nil if none was known when it was owed.
        public let account: String?

        public init(kind: Kind, id: String, account: String?) {
            self.kind = kind
            self.id = id
            self.account = account
        }

        public static func < (a: Item, b: Item) -> Bool {
            (a.kind, a.id, a.account ?? "") < (b.kind, b.id, b.account ?? "")
        }
    }

    public private(set) var items: Set<Item> = []
    /// The iCloud account this device last synced in (`usedAccount`): what a delete is owed in when no account is
    /// named for it.
    public private(set) var lastAccount: String?
    /// Tries in a row that left something owed in the account signed in (or found none signed in).
    public private(set) var failedTries = 0
    /// What the last try found owed in another account than the one signed in: retrying won't help, so the person is
    /// told at once, and what to do.
    public private(set) var elsewhere: Set<Item.Kind> = []
    /// The engines whose records from before the update were confirmed gone, each in the account it was confirmed in
    /// (fix round 2, N2). A device on the new format never writes them again, so they're never owed again there.
    public private(set) var legacyGone: Set<Item> = []

    /// After this many failed tries in a row, the person is told (`line`).
    public static let tellAfter = 3

    public init() {}

    public var isEmpty: Bool { items.isEmpty }
    /// The groups whose seals are owed, in any account.
    public var recoverySeals: Set<String> { Set(items.filter { $0.kind == .recoverySeals }.map(\.id)) }
    /// The engines whose records from before the update are owed, in any account.
    public var legacyEngines: Set<String> { Set(items.filter { $0.kind == .legacyRecords }.map(\.id)) }
    /// The devices whose own bundles are owed, in any account.
    public var ownBundleDevices: Set<String> { Set(items.filter { $0.kind == .ownBundles }.map(\.id)) }

    /// A delete is owed in `account`: the one it's in, named by the caller (the account switched from or signed out
    /// of), else the last one this device synced in, else (given by the caller) the one signed in. Records from before
    /// the update already confirmed gone in that account aren't owed again.
    public mutating func owe(_ kind: Item.Kind, _ id: String, in account: String?) {
        let item = Item(kind: kind, id: id, account: account)
        if kind == .legacyRecords, account != nil, legacyGone.contains(item) { return }
        items.insert(item)
    }

    /// This device syncs in `account` now.
    public mutating func usedAccount(_ account: String) { lastAccount = account }

    /// What to try with `account` signed in: what's owed in it, and what's owed in no known account. What's owed in
    /// another account is left, and noted (`elsewhere`).
    public mutating func toTry(in account: String) -> [Item] {
        elsewhere = Set(items.filter { $0.account != nil && $0.account != account }.map(\.kind))
        return items.filter { $0.account == nil || $0.account == account }.sorted()
    }

    /// Whether a try's answer confirms `item` with `account` signed in. In the account it's owed in, a confirmed delete
    /// does (a record already gone counts). Owed in no known account, only records found here and deleted do: "not
    /// found" never does. In another account, nothing does.
    public static func confirms(_ item: Item, in account: String, found: Bool) -> Bool {
        if let owedIn = item.account { return owedIn == account }
        return found
    }

    /// The same, with the account read again once the delete was done (final review, I2): one that changed while it
    /// ran (a switch runs the rest of the delete in the new account), or can't be told now, confirms nothing.
    public static func confirms(_ item: Item, in account: String, found: Bool, accountAfter: String?) -> Bool {
        guard accountAfter == account else { return false }
        return confirms(item, in: account, found: found)
    }

    /// `item`'s delete is confirmed with `account` signed in (`confirms`): it's no longer owed. Records from before the
    /// update are remembered as gone in that account.
    public mutating func confirmed(_ item: Item, in account: String) {
        items.remove(item)
        if item.kind == .legacyRecords { legacyGone.insert(Item(kind: .legacyRecords, id: item.id, account: account)) }
        failedTries = 0
        if items.isEmpty { elsewhere = [] }
    }

    /// The group's recovery key is on again in `account`: the seals owed there (or in no known account) are no longer
    /// to go, as new ones replace them under the same names. Seals owed in another account still go.
    public mutating func withdraw(sealsOf group: String, in account: String) {
        items = items.filter {
            !($0.kind == .recoverySeals && $0.id == group && ($0.account == nil || $0.account == account))
        }
        if items.isEmpty {
            failedTries = 0
            elsewhere = []
        }
    }

    /// This device uploads its bundle in `account` again: its own bundles owed there (or in no known account) are no
    /// longer to go, as the new upload replaces them under the same names. Owed in another account, they still go.
    public mutating func withdraw(bundlesOf device: String, in account: String) {
        items = items.filter {
            !($0.kind == .ownBundles && $0.id == device && ($0.account == nil || $0.account == account))
        }
        if items.isEmpty {
            failedTries = 0
            elsewhere = []
        }
    }

    /// A try left something owed in the account signed in, or found none signed in.
    public mutating func tryFailed() { failedTries += 1 }

    /// The plain line for the person: at once for what waits in another account (with what to do), else after a few
    /// failed tries in a row. The recovery copy (bank logins) first.
    public var line: String? {
        guard !items.isEmpty else { return nil }
        if !elsewhere.isEmpty {
            return elsewhere.contains(.recoverySeals) ? DeviceSyncWording.oldRecoveryCopyInAnotherAccount
                : DeviceSyncWording.oldDataInAnotherAccount
        }
        guard failedTries >= Self.tellAfter else { return nil }
        return recoverySeals.isEmpty ? DeviceSyncWording.oldDataLeftInICloud : DeviceSyncWording.oldRecoveryCopyLeftInICloud
    }

    private enum CodingKeys: String, CodingKey {
        case items, lastAccount, failedTries, elsewhere, legacyGone
    }

    /// One element of a list, read on its own: one that doesn't read (a kind from a newer version) is skipped.
    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// Read leniently, field by field: a value that doesn't read is left empty, and never fails the state file.
    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        let read: [Lenient<Item>]? = (try? c?.decodeIfPresent([Lenient<Item>].self, forKey: .items)) ?? nil
        items = Set((read ?? []).compactMap(\.value))
        lastAccount = (try? c?.decodeIfPresent(String.self, forKey: .lastAccount)) ?? nil
        failedTries = ((try? c?.decodeIfPresent(Int.self, forKey: .failedTries)) ?? nil) ?? 0
        let kinds: [Lenient<Item.Kind>]? = (try? c?.decodeIfPresent([Lenient<Item.Kind>].self, forKey: .elsewhere)) ?? nil
        elsewhere = Set((kinds ?? []).compactMap(\.value))
        let gone: [Lenient<Item>]? = (try? c?.decodeIfPresent([Lenient<Item>].self, forKey: .legacyGone)) ?? nil
        legacyGone = Set((gone ?? []).compactMap(\.value))
    }
}
