import CryptoKit
import Foundation

/// Keys for the fields that sync between devices, and the canonical values they hold.
public enum EditKeys {
    public static func txnCategory(_ id: String) -> String { "txn/\(id)/category" }
    public static func txnNote(_ id: String) -> String { "txn/\(id)/note" }
    public static func accountInNetWorth(_ id: String) -> String { "account/\(id)/inNetWorth" }
    public static func accountHidden(_ id: String) -> String { "account/\(id)/hidden" }
    public static func category(_ id: String) -> String { "category/\(id)" }
    public static func rule(_ id: UUID) -> String { "rule/\(id.uuidString)" }
    public static func merchant(_ normalizedMerchant: String) -> String { "merchant/\(normalizedMerchant)" }
    public static func budget(_ month: String) -> String { "budget/\(month)" }
    public static func asset(_ id: UUID) -> String { "asset/\(id.uuidString)" }
    public static func snapshot(accountID: String, dayRaw: Int) -> String { "snapshot/\(accountID)/\(dayRaw)" }

    /// The shared settings that travel. Matched exactly: "setting/compare.monthsBackX" stays on its device.
    public static let sharedSettingKeys: Set<String> = [
        "setting/investments.backfillPrices", "setting/investments.compareSP500", "setting/compare.monthsBack",
    ]

    /// Folders whose every key travels (dismissed suggestions, place lists, import formats). Matched as prefixes, so
    /// each ends in "/".
    public static let extraFolders = ["dismissed/", "placelist/", "importformat/"]

    static let stampKeyPrefixes = ["txn/", "account/", "category/", "rule/", "merchant/", "budget/", "asset/", "snapshot/"]

    /// True for keys in the synced key space: the stamped field families and the allowed extras. Nothing else travels.
    public static func isSyncable(_ key: String) -> Bool {
        stampKeyPrefixes.contains { key.hasPrefix($0) } || isAllowedExtra(key)
    }

    /// True for an extras key that may travel: one of the shared settings exactly, or anything in an allowed folder.
    /// A lookalike such as "setting/compare.monthsBackX" stays on its device.
    public static func isAllowedExtra(_ key: String) -> Bool {
        sharedSettingKeys.contains(key) || extraFolders.contains { key.hasPrefix($0) }
    }

    /// Every synced field currently in the payload, as canonical JSON (sorted keys, dates as seconds since 1970).
    /// A field still at its default is left out, so "never edited" and "cleared" look the same.
    public static func extract(_ payload: BackupPayload) -> [String: Data] {
        var out: [String: Data] = [:]
        let importedItems = Set(payload.items.filter(\.isImported).map(\.id))
        let importedAccounts = Set(payload.accounts.filter { importedItems.contains($0.itemID) }.map(\.id))

        for t in payload.transactions {
            if let c = t.userCategoryID, !c.rawValue.isEmpty { set(&out, txnCategory(t.id), canonical(c.rawValue)) }
            if let n = t.note, !n.isEmpty { set(&out, txnNote(t.id), canonical(n)) }
        }
        for a in payload.accounts {
            if !a.includeInNetWorth { set(&out, accountInNetWorth(a.id), canonical(false)) }
            if a.isHidden { set(&out, accountHidden(a.id), canonical(true)) }
        }
        for c in payload.categories { set(&out, category(c.id.rawValue), canonical(c)) }
        for r in payload.rules { set(&out, rule(r.id), canonical(r)) }
        for m in payload.merchantMap where m.source == .user { set(&out, merchant(m.normalizedMerchant), canonical(m)) }
        for b in payload.budgets { set(&out, budget(b.month.description), canonical(BudgetValue(b))) }
        for a in payload.manualAssets { set(&out, asset(a.id), canonical(a)) }
        for s in payload.snapshots {
            if isEditSnapshot(s, importedAccountIDs: importedAccounts) { set(&out, snapshot(accountID: s.accountID, dayRaw: s.day.raw), canonical(s)) }
        }
        return out
    }

    /// True for a balance snapshot the person made: a manual asset's value (the store keeps them on the asset's
    /// "manual:<id>" account, as `.live` readings), or a statement balance on an account that wasn't imported. Every
    /// other snapshot is a bank row.
    public static func isEditSnapshot(_ s: BalanceSnapshot, importedAccountIDs: Set<String>) -> Bool {
        isManualAssetValue(s) || s.source == .assets || (s.source == .statement && !importedAccountIDs.contains(s.accountID))
    }

    /// A value of a manual asset: a snapshot of its account, `ManualAsset.snapshotAccountID`.
    static func isManualAssetValue(_ s: BalanceSnapshot) -> Bool { s.accountID.hasPrefix(manualAssetPrefix) }

    static let manualAssetPrefix = "manual:"

    private static func set(_ out: inout [String: Data], _ key: String, _ value: Data?) {
        if let value { out[key] = value }
    }

    /// The transactions and accounts present in the payload, as "txn/<id>" and "account/<id>".
    public static func parents(_ payload: BackupPayload) -> Set<String> {
        Set(payload.transactions.map { "txn/\($0.id)" } + payload.accounts.map { "account/\($0.id)" })
    }

    public static func hash(_ value: Data) -> String {
        SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined()
    }

    // Budget lines are keyed by CategoryID, which JSON would write as an unordered array; use string keys instead.
    // `DeviceSyncMerge.fingerprint` compares budgets in this form too.
    struct BudgetValue: Codable {
        var month: String
        var lines: [String: Int]
        var notes: [String: String]
        var savingsGoalCents: Int
        var createdBy: BudgetCreator
        init(_ b: BudgetPlan) {
            month = b.month.description
            lines = Dictionary(uniqueKeysWithValues: b.lines.map { ($0.key.rawValue, Int($0.value)) })
            notes = Dictionary(uniqueKeysWithValues: b.notes.map { ($0.key.rawValue, $0.value) })
            savingsGoalCents = Int(b.savingsGoalCents)
            createdBy = b.createdBy
        }

        var plan: BudgetPlan? {
            guard let m = MonthKey(string: month) else { return nil }
            return BudgetPlan(month: m, lines: Dictionary(uniqueKeysWithValues: lines.map { (CategoryID($0.key), Cents($0.value)) }),
                              notes: Dictionary(uniqueKeysWithValues: notes.map { (CategoryID($0.key), $0.value) }),
                              savingsGoalCents: Cents(savingsGoalCents), createdBy: createdBy)
        }
    }

    private static func canonical<T: Encodable>(_ value: T) -> Data? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? e.encode(value)
    }

    // MARK: Reading values back

    /// A field's value read back from the bytes `extract` wrote. Nil unless the value belongs to the key and the bytes
    /// are exactly what `extract` writes for it, so applying it and extracting again gives the same bytes (and hash).
    static func decodeValue(_ data: Data, for field: EditField) -> EditValue? {
        switch field {
        case .txnCategory, .txnNote:
            guard let s = read(String.self, data), !s.isEmpty else { return nil }
            return .text(s)
        case .accountInNetWorth:
            return read(Bool.self, data) == false ? .flag(false) : nil
        case .accountHidden:
            return read(Bool.self, data) == true ? .flag(true) : nil
        case .category(let id):
            guard let c = read(Category.self, data), c.id == id else { return nil }
            return .category(c)
        case .rule(let id):
            guard let r = read(Rule.self, data), r.id == id else { return nil }
            return .rule(r)
        case .merchant(let name):
            guard let m = read(MerchantMapping.self, data), m.normalizedMerchant == name, m.source == .user else { return nil }
            return .merchant(m)
        case .budget(let month):
            guard let v = read(BudgetValue.self, data), let plan = v.plan, plan.month == month,
                  canonical(BudgetValue(plan)) == data else { return nil }
            return .budget(plan)
        case .asset(let id):
            guard let a = read(ManualAsset.self, data), a.id == id else { return nil }
            return .asset(a)
        case .snapshot(let accountID, let dayRaw):
            guard let s = read(BalanceSnapshot.self, data), s.accountID == accountID, s.day.raw == dayRaw,
                  isManualAssetValue(s) || s.source == .assets || s.source == .statement else { return nil }
            return .snapshot(s)
        case .extra:
            return .raw(data)
        }
    }

    private static func read<T: Codable>(_ type: T.Type, _ data: Data) -> T? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let value = try? d.decode(T.self, from: data), canonical(value) == data else { return nil }
        return value
    }
}

/// What a synced key points at, parsed from the formats above. Nil for a key outside the synced key space or one
/// that isn't in its family's exact format (an unknown transaction field, a rule ID that isn't a UUID).
enum EditField: Hashable, Sendable {
    case txnCategory(String), txnNote(String)
    case accountInNetWorth(String), accountHidden(String)
    case category(CategoryID), rule(UUID), merchant(String), budget(MonthKey), asset(UUID)
    case snapshot(accountID: String, dayRaw: Int)
    case extra(String)

    init?(key: String) {
        if let id = Self.middle(of: key, after: "txn/", before: "/category") { self = .txnCategory(id) }
        else if let id = Self.middle(of: key, after: "txn/", before: "/note") { self = .txnNote(id) }
        else if let id = Self.middle(of: key, after: "account/", before: "/inNetWorth") { self = .accountInNetWorth(id) }
        else if let id = Self.middle(of: key, after: "account/", before: "/hidden") { self = .accountHidden(id) }
        else if let id = Self.middle(of: key, after: "category/") { self = .category(CategoryID(id)) }
        else if let s = Self.middle(of: key, after: "rule/"), let id = UUID(uuidString: s), id.uuidString == s { self = .rule(id) }
        else if let name = Self.middle(of: key, after: "merchant/") { self = .merchant(name) }
        else if let s = Self.middle(of: key, after: "budget/"), let m = MonthKey(string: s), m.description == s { self = .budget(m) }
        else if let s = Self.middle(of: key, after: "asset/"), let id = UUID(uuidString: s), id.uuidString == s { self = .asset(id) }
        else if let s = Self.middle(of: key, after: "snapshot/"), let slash = s.lastIndex(of: "/") {
            let accountID = String(s[..<slash]), dayText = String(s[s.index(after: slash)...])
            guard !accountID.isEmpty, let day = Int(dayText), String(day) == dayText else { return nil }
            self = .snapshot(accountID: accountID, dayRaw: day)
        }
        else if EditKeys.isAllowedExtra(key) { self = .extra(key) }
        else { return nil }
    }

    /// The non-empty text between a prefix and a suffix, or nil.
    private static func middle(of key: String, after prefix: String, before suffix: String = "") -> String? {
        guard key.hasPrefix(prefix), key.hasSuffix(suffix), key.count > prefix.count + suffix.count else { return nil }
        return String(key.dropFirst(prefix.count).dropLast(suffix.count))
    }
}

/// A field's value, decoded.
enum EditValue: Sendable {
    case text(String), flag(Bool)
    case category(Category), rule(Rule), merchant(MerchantMapping), budget(BudgetPlan), asset(ManualAsset), snapshot(BalanceSnapshot)
    case raw(Data)
}

/// The stamp for every synced field this device knows about, plus the latest stamp time it has seen anywhere.
public struct StampBook: Codable, Sendable {
    public var stamps: [String: SyncStamp]
    public var maxSeen: Date

    public static let tombstoneRetention: TimeInterval = 180 * 86_400

    public init(stamps: [String: SyncStamp] = [:], maxSeen: Date = SyncStamp.baselineDate) {
        self.stamps = stamps
        self.maxSeen = maxSeen
    }

    /// Compares the store's current values with the stamps and records this device's edits.
    public mutating func observe(_ current: [String: Data], parents: Set<String>, deviceID: String, now: Date, baseline: Bool) {
        let t = max(now, maxSeen.addingTimeInterval(0.001))
        var touched = false

        for (key, value) in current {
            let h = EditKeys.hash(value)
            if let s = stamps[key] {
                if s.deleted || s.valueHash != h {
                    stamps[key] = SyncStamp(editedAt: t, deviceID: deviceID, deleted: false, valueHash: h)
                    touched = true
                }
            } else if baseline {
                stamps[key] = SyncStamp(editedAt: SyncStamp.baselineDate, deviceID: deviceID, deleted: false, valueHash: h)
            } else {
                stamps[key] = SyncStamp(editedAt: t, deviceID: deviceID, deleted: false, valueHash: h)
                touched = true
            }
        }
        for (key, s) in stamps where !s.deleted && current[key] == nil {
            // A field of a transaction or account (a statement balance is one of its account's) that left the
            // payload is forgotten, never deleted: absence of the whole record must not clear the other device's
            // note, category or balance. (An asset's values are deleted with it, and their deletions travel.)
            if let parent = Self.parentKey(of: key), !parents.contains(parent) {
                stamps[key] = nil
                continue
            }
            stamps[key] = SyncStamp(editedAt: t, deviceID: deviceID, deleted: true, valueHash: "")
            touched = true
        }
        if touched { maxSeen = max(maxSeen, t) }
    }

    private static func parentKey(of key: String) -> String? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let middle = parts[1...(parts.count - 2)].joined(separator: "/")
        switch parts[0] {
        case "txn", "account": return parts[0] + "/" + middle
        case "snapshot": return middle.hasPrefix(EditKeys.manualAssetPrefix) ? nil : "account/" + middle
        default: return nil
        }
    }

    /// Takes a stamp received from the other device.
    public mutating func adopt(_ key: String, _ stamp: SyncStamp) {
        stamps[key] = stamp
        maxSeen = max(maxSeen, stamp.editedAt)
    }

    public mutating func prune(tombstonesBefore cutoff: Date) {
        stamps = stamps.filter { !($0.value.deleted && $0.value.editedAt < cutoff) }
    }
}
