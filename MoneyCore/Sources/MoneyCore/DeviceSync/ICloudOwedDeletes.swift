import Foundation

/// The iCloud deletes this device still owes (Task 16, fix round 1), kept in `DeviceSyncState` so a failed delete is
/// never dropped: a group's recovery seals (`SyncRecovery` and `SyncRecoveryBanks`, which hold the bank logins sealed
/// to a recovery key), and an engine's records from before the update (v1, readable by Apple without Advanced Data
/// Protection). Each stays until the server confirms its delete (a record already gone counts), and they're tried again
/// on later launches and cycles, after this device left iCloud too. They belong to the iCloud account they were owed
/// in: another account is never asked (it would answer "not there" for records it never held), and while that account
/// isn't signed in they wait, and the person is told.
public struct ICloudOwedDeletes: Codable, Equatable, Sendable {
    /// Groups (32 lowercase hex characters) whose recovery seals must go.
    public private(set) var recoverySeals: Set<String> = []
    /// Engine IDs whose records from before the update must go.
    public private(set) var legacyEngines: Set<String> = []
    /// The iCloud account (its user record name in this app's container) the deletes are owed in, once known. Never
    /// logged or shown.
    public private(set) var account: String?
    /// Tries in a row that left something owed.
    public private(set) var failedTries = 0

    /// After this many failed tries in a row, the person is told (`line`).
    public static let tellAfter = 3

    public init() {}

    public var isEmpty: Bool { recoverySeals.isEmpty && legacyEngines.isEmpty }

    public mutating func owe(sealsOf group: String) { recoverySeals.insert(group) }

    public mutating func owe(legacyOf engine: String) { legacyEngines.insert(engine) }

    /// The server confirmed these deletes (or the records were already gone).
    public mutating func deleted(sealsOf group: String) {
        recoverySeals.remove(group)
        settledSome()
    }

    public mutating func deleted(legacyOf engine: String) {
        legacyEngines.remove(engine)
        settledSome()
    }

    /// The group's recovery key is on again: its seals are no longer to go (new ones replace them).
    public mutating func withdraw(sealsOf group: String) {
        recoverySeals.remove(group)
        if isEmpty { settledSome() }
    }

    /// A try left something owed: iCloud couldn't be reached, a delete wasn't confirmed, or the account they're owed
    /// in isn't the one signed in.
    public mutating func tryFailed() { failedTries += 1 }

    /// They're owed in `account`, if no account was named yet (an account switch: the one switched from).
    public mutating func owed(in account: String) {
        if self.account == nil, !isEmpty { self.account = account }
    }

    /// Whether to try in `account` (the one signed in now): the one they're owed in, or any while that's not known yet,
    /// which then becomes theirs.
    public mutating func mayTry(in account: String) -> Bool {
        if self.account == nil, !isEmpty { self.account = account }
        return self.account == account
    }

    /// The plain line for the person, once a few tries in a row left something owed: the recovery copy (bank logins)
    /// first.
    public var line: String? {
        guard !isEmpty, failedTries >= Self.tellAfter else { return nil }
        return recoverySeals.isEmpty ? DeviceSyncWording.oldDataLeftInICloud : DeviceSyncWording.oldRecoveryCopyLeftInICloud
    }

    private mutating func settledSome() {
        failedTries = 0
        if isEmpty { account = nil }
    }

    private enum CodingKeys: String, CodingKey {
        case recoverySeals, legacyEngines, account, failedTries
    }

    /// Read leniently, field by field: a value that doesn't read is left empty, and never fails the state file.
    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        recoverySeals = (try? c?.decodeIfPresent(Set<String>.self, forKey: .recoverySeals)) ?? []
        legacyEngines = (try? c?.decodeIfPresent(Set<String>.self, forKey: .legacyEngines)) ?? []
        account = try? c?.decodeIfPresent(String.self, forKey: .account)
        failedTries = (try? c?.decodeIfPresent(Int.self, forKey: .failedTries)) ?? 0
    }
}
