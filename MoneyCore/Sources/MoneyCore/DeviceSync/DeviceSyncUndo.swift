import Foundation

/// The store as it was just before the first sync, so the person can take that sync back for a week.
public struct UndoCopy: Codable, Sendable {
    public var payload: BackupPayload
    public var extras: [String: Data]
    public var state: DeviceSyncState
    public var savedAt: Date
    /// The state an undo started from, saved before it turns sync off, so an undo that didn't finish can be tried
    /// again with the same idea of what's this device's own. Nil until an undo starts.
    public var stateBeforeUndo: DeviceSyncState?
    /// The copy this one is replacing while its merge isn't saved yet (a start-over's first sync replaces the one from
    /// before the earlier first sync), kept inside it so a stop before the merge is saved can put it back
    /// (`DeviceSyncApply.settleUndo`). Nil once the merge is saved, and always nil for a copy made with nothing to
    /// replace. An array only so that a copy can hold a copy.
    public var replaced: [UndoCopy]?
    /// Names this copy exactly (a date wouldn't survive being saved), so the state saved with its merge can say "this
    /// is the copy I made" (`DeviceSyncState.undoCopyID`). Nil in a copy from before it was kept.
    public var id: String?

    public init(payload: BackupPayload, extras: [String: Data], state: DeviceSyncState, savedAt: Date,
                stateBeforeUndo: DeviceSyncState? = nil, replaced: UndoCopy? = nil) {
        self.payload = payload
        self.extras = extras
        self.state = state
        self.savedAt = savedAt
        self.stateBeforeUndo = stateBeforeUndo
        self.replaced = replaced.map { [$0] }
        self.id = UUID().uuidString
    }
}

public enum DeviceSyncUndo {
    public static let keepFor: TimeInterval = 7 * 86_400

    public static func save(_ c: UndoCopy, to url: URL) throws {
        let json = try encoder().encode(c)
        let packed = try (json as NSData).compressed(using: .lzfse) as Data
        // The store's protection class, so a first sync that runs in the background can save it.
        try packed.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }

    public static func load(from url: URL) -> UndoCopy? {
        guard let packed = try? Data(contentsOf: url),
              let json = try? (packed as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? decoder().decode(UndoCopy.self, from: json)
    }

    /// True once the copy is more than 7 days old.
    public static func isExpired(_ c: UndoCopy, now: Date) -> Bool {
        now.timeIntervalSince(c.savedAt) > keepFor
    }

    public static func delete(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Writes what Undo first sync puts back (`restoredPayload`) with the store's checked write: worked out from an
    /// export and written only if nothing was saved since (a bank refresh landing meanwhile, whose rows would otherwise
    /// be overwritten). Refused, it's worked out again from a fresh export, up to `tries` times. False: saves kept
    /// landing and nothing was written; trying again later is safe.
    public static func restore(_ copy: UndoCopy, state: DeviceSyncState, tries: Int = 5,
                               export: @Sendable () async throws -> (BackupPayload, UInt64),
                               write: @Sendable (BackupPayload, UInt64) async throws -> Bool) async throws -> Bool {
        for _ in 0..<max(1, tries) {
            let (current, mark) = try await export()
            if try await write(restoredPayload(copy, current: current, state: state), mark) { return true }
        }
        return false
    }

    /// What Undo first sync writes: the copy, except that this device's own bank data is never taken back. Every bank
    /// or statement it owns now keeps its item exactly as it is (so its next refresh starts where the last one ended),
    /// its accounts and all their rows, rows that arrived since included; a bank it took away since stays away. On
    /// those rows only the edits go back to the copy: notes, categories, hidden and net-worth choices, statement
    /// balances typed in. A row the copy doesn't have keeps its own, as a bank linked since does. Everything else, what
    /// the other device sent or took away included, goes back to the copy. `state` is the state just before the undo.
    public static func restoredPayload(_ copy: UndoCopy, current: BackupPayload, state: DeviceSyncState) -> BackupPayload {
        let owned = Set(DeviceSyncBundle.owned(items: current.items, state: state).keys)
        let present = Set(current.items.map(\.id))
        let removedHere = Set(DeviceSyncBundle.owned(items: copy.payload.items, state: copy.state).keys)
            .subtracting(present)
            .filter { id in state.removals[id].map { $0.deviceID == state.deviceID } ?? true }
        let mine = owned.union(removedHere)
        var out = copy.payload
        guard !mine.isEmpty else { return out }

        let before = copy.payload
        let oldAccounts = Set(before.accounts.filter { mine.contains($0.itemID) }.map(\.id))
        let newAccounts = Set(current.accounts.filter { owned.contains($0.itemID) }.map(\.id))
        let imported = importedAccountIDs(before).union(importedAccountIDs(current))
        // A statement balance typed in is an edit: the copy's stays on an account both have, and today's goes.
        func copysEdit(_ s: BalanceSnapshot) -> Bool {
            oldAccounts.contains(s.accountID) && newAccounts.contains(s.accountID)
                && EditKeys.isEditSnapshot(s, importedAccountIDs: imported)
        }

        // Out with the copy's rows of these banks...
        out.items.removeAll { mine.contains($0.id) }
        out.accounts.removeAll { oldAccounts.contains($0.id) }
        out.transactions.removeAll { oldAccounts.contains($0.accountID) }
        out.snapshots.removeAll { oldAccounts.contains($0.accountID) && !copysEdit($0) }
        out.holdings.removeAll { oldAccounts.contains($0.accountID) }
        out.investmentTxns.removeAll { oldAccounts.contains($0.accountID) }
        out.liabilities.removeAll { oldAccounts.contains($0.accountID) }
        out.historyChecks.removeAll { oldAccounts.contains($0.accountID) }
        out.recurring.removeAll { mine.contains($0.itemID) }

        // ...and in with today's, carrying the copy's edits on the rows it has.
        let accountsBefore = Dictionary(before.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let transactionsBefore = Dictionary(before.transactions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        out.items += current.items.filter { owned.contains($0.id) }
        out.accounts += current.accounts.filter { newAccounts.contains($0.id) }.map { a in
            guard let old = accountsBefore[a.id] else { return a }
            var a = a
            a.includeInNetWorth = old.includeInNetWorth
            a.isHidden = old.isHidden
            return a
        }
        let transactions = current.transactions.filter { newAccounts.contains($0.accountID) }.map { t in
            guard let old = transactionsBefore[t.id] else { return t }
            var t = t
            t.note = old.note
            t.userCategoryID = old.userCategoryID
            return t
        }
        out.transactions += transactions
        out.snapshots += current.snapshots.filter { s in
            newAccounts.contains(s.accountID)
                && !(oldAccounts.contains(s.accountID) && EditKeys.isEditSnapshot(s, importedAccountIDs: imported))
        }
        let holdings = current.holdings.filter { newAccounts.contains($0.accountID) }
        let investmentTxns = current.investmentTxns.filter { newAccounts.contains($0.accountID) }
        out.holdings += holdings
        out.investmentTxns += investmentTxns
        out.liabilities += current.liabilities.filter { newAccounts.contains($0.accountID) }
        out.historyChecks += current.historyChecks.filter { newAccounts.contains($0.accountID) }
        out.recurring += current.recurring.filter { owned.contains($0.itemID) }

        // What the kept rows point at comes too: their securities and categories.
        var securities = Set(holdings.map(\.securityID))
        for t in investmentTxns { if let id = t.securityID { securities.insert(id) } }
        let haveSecurities = Set(out.securities.map(\.id))
        out.securities += current.securities.filter { securities.contains($0.id) && !haveSecurities.contains($0.id) }
        var categories = Set<CategoryID>()
        for t in transactions {
            if let c = t.categoryID { categories.insert(c) }
            if let c = t.userCategoryID { categories.insert(c) }
        }
        let haveCategories = Set(out.categories.map(\.id))
        out.categories += current.categories.filter { categories.contains($0.id) && !haveCategories.contains($0.id) }
        return out
    }

    private static func importedAccountIDs(_ p: BackupPayload) -> Set<String> {
        let items = Set(p.items.filter(\.isImported).map(\.id))
        return Set(p.accounts.filter { items.contains($0.itemID) }.map(\.id))
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}

/// How long the first sync's undo copy has been kept, by the time that really went by: within one boot by the count
/// the system keeps since it started (sleep included), which setting the clock doesn't move; across a restart by the
/// clock's gap, never less than nothing. So a clock set forward doesn't end the 7 days early, and one set back doesn't
/// keep the copy past them. (A clock set forward across a restart can still shorten them: nothing else is known then.)
public struct DeviceSyncUndoClock: Codable, Equatable, Sendable {
    /// The first sync this counts for.
    public private(set) var since: Date
    /// Seconds counted since then.
    public private(set) var age: TimeInterval
    /// The clock, the system's count and the boot when last counted.
    private var wall: Date
    private var uptime: TimeInterval
    private var boot: String

    /// Starts counting at `now`, from the clock's own time since `since` (none if the clock is behind it).
    public init(since: Date, now: Date, uptime: TimeInterval, boot: String) {
        self.since = since
        self.age = max(0, now.timeIntervalSince(since))
        self.wall = now
        self.uptime = uptime
        self.boot = boot
    }

    public var isExpired: Bool { age >= DeviceSyncUndo.keepFor }

    /// Counts the time since it last counted.
    public mutating func advance(now: Date, uptime newUptime: TimeInterval, boot newBoot: String) {
        let sameBoot = newBoot == boot && newUptime >= uptime
        age += sameBoot ? newUptime - uptime : max(0, now.timeIntervalSince(wall))
        wall = now
        uptime = newUptime
        boot = newBoot
    }

    /// The clock for the first sync at `since`: `saved` counted on if it's that one's, otherwise a new one.
    public static func current(_ saved: DeviceSyncUndoClock?, since: Date, now: Date, uptime: TimeInterval,
                               boot: String) -> DeviceSyncUndoClock {
        guard var clock = saved, clock.since == since else {
            return DeviceSyncUndoClock(since: since, now: now, uptime: uptime, boot: boot)
        }
        clock.advance(now: now, uptime: uptime, boot: boot)
        return clock
    }

    /// Seconds since the system started, sleep included; setting the clock doesn't change it.
    public static func systemUptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    /// Names this boot of the system, or "" where that can't be read (a drop in `systemUptime` still shows a restart).
    public static func systemBoot() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
