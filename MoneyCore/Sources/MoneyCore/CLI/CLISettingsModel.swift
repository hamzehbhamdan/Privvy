// The settings that govern the `finances` command-line tool and the Mac window's lock, how they're stored, and the
// changes `finances settings set` may ask for.
import Foundation

/// The base level of command-line access. The CLI can lower it but never raise it; only the Mac's Settings can.
public enum CLIAccessLevel: String, Sendable, Equatable, CaseIterable {
    case off, read
    /// Room for a later round; not selectable yet.
    case readWrite = "read-write"

    /// The levels Settings offers this round.
    public static let selectable: [CLIAccessLevel] = [.off, .read]

    /// The name Settings shows.
    public var title: String {
        switch self {
        case .off: "Off"
        case .read: "Read only"
        case .readWrite: "Read and write"
        }
    }

    /// Higher means more access.
    var rank: Int {
        switch self {
        case .off: 0
        case .read: 1
        case .readWrite: 2
        }
    }
}

/// How long one Touch ID keeps the CLI unlocked, or `off`: no Touch ID for reads at all.
public enum CLIUnlockDuration: String, Sendable, Equatable, CaseIterable {
    case m5 = "5m", h1 = "1h", h8 = "8h", h24 = "24h", d7 = "7d", d14 = "14d"
    /// Reads need no Touch ID. Changing a setting still does.
    case off

    public static let `default`: CLIUnlockDuration = .h24

    /// The name Settings shows: "Off", or how long ("24 hours").
    public var title: String {
        switch self {
        case .d14: "14 days"
        case .off: "Off"
        default: label
        }
    }

    /// Nil for `.off`, which has no window.
    public var seconds: Int64? {
        switch self {
        case .m5: 300
        case .h1: 3_600
        case .h8: 28_800
        case .h24: 86_400
        case .d7: 604_800
        case .d14: 1_209_600
        case .off: nil
        }
    }

    public var label: String {
        switch self {
        case .m5: "5 minutes"
        case .h1: "1 hour"
        case .h8: "8 hours"
        case .h24: "24 hours"
        case .d7: "7 days"
        case .d14: "14 days"
        case .off: "off"
        }
    }
}

/// How long the Mac window waits, once Finances is in the background, before it locks.
public enum AppLockAfter: String, Sendable, Equatable, CaseIterable {
    case m1 = "1m", m5 = "5m", m15 = "15m", m30 = "30m", h1 = "1h"

    public static let `default`: AppLockAfter = .m5

    public var seconds: Int {
        switch self {
        case .m1: 60
        case .m5: 300
        case .m15: 900
        case .m30: 1_800
        case .h1: 3_600
        }
    }

    public var label: String {
        switch self {
        case .m1: "1 minute"
        case .m5: "5 minutes"
        case .m15: "15 minutes"
        case .m30: "30 minutes"
        case .h1: "1 hour"
        }
    }
}

public struct CLISettingsModel: Sendable, Equatable {
    public var access: CLIAccessLevel
    public var unlockFor: CLIUnlockDuration
    public var lockAfter: AppLockAfter
    public var saveQuestions: Bool

    /// The defaults: access off, a 24-hour unlock, lock after 5 minutes away, CLI questions not saved.
    public init(access: CLIAccessLevel = .off, unlockFor: CLIUnlockDuration = .default,
                lockAfter: AppLockAfter = .default, saveQuestions: Bool = false) {
        self.access = access; self.unlockFor = unlockFor; self.lockAfter = lockAfter; self.saveQuestions = saveQuestions
    }

    /// Fails closed:
    /// - a missing item, unreadable data, or anything but a JSON object loads as all defaults
    /// - a missing or bad field loads as that field's default
    /// - an access level Settings can't select (`read-write` this round) loads as off
    public static func load(from store: any CLISettingsStore) -> CLISettingsModel {
        decode((try? store.read()) ?? nil)
    }

    /// The settings in `data` (nil: no item), by the rules of `load(from:)`.
    static func decode(_ data: Data?) -> CLISettingsModel {
        let fallback = CLISettingsModel()
        guard let data, let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            return fallback
        }
        let access = stored.access.flatMap(CLIAccessLevel.init(rawValue:)) ?? fallback.access
        // "each" (a Touch ID for every command) is gone; 5 minutes is the closest strict choice, never the default.
        let unlock = stored.unlockFor.flatMap { $0 == "each" ? CLIUnlockDuration.m5 : CLIUnlockDuration(rawValue: $0) }
            ?? fallback.unlockFor
        return CLISettingsModel(
            access: CLIAccessLevel.selectable.contains(access) ? access : .off,
            unlockFor: unlock,
            lockAfter: stored.lockAfter.flatMap(AppLockAfter.init(rawValue:)) ?? fallback.lockAfter,
            saveQuestions: stored.saveQuestions ?? fallback.saveQuestions)
    }

    /// Compact JSON with sorted keys, for example
    /// `{"cli.access":"read","cli.saveQuestions":false,"cli.unlockFor":"24h","lock.after":"5m"}`.
    public func save(to store: any CLISettingsStore) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try store.write(try encoder.encode(Stored(self)))
    }

    /// The stored form: the four raw values. Each field decodes on its own, so one bad field doesn't spoil the rest,
    /// and a value of the wrong JSON type (such as `1` for the Bool) counts as bad.
    private struct Stored: Codable {
        var access: String?
        var unlockFor: String?
        var lockAfter: String?
        var saveQuestions: Bool?

        enum CodingKeys: String, CodingKey {
            case access = "cli.access", unlockFor = "cli.unlockFor", lockAfter = "lock.after"
            case saveQuestions = "cli.saveQuestions"
        }

        init(_ model: CLISettingsModel) {
            access = model.access.rawValue
            unlockFor = model.unlockFor.rawValue
            lockAfter = model.lockAfter.rawValue
            saveQuestions = model.saveQuestions
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            access = try? c.decode(String.self, forKey: .access)
            unlockFor = try? c.decode(String.self, forKey: .unlockFor)
            lockAfter = try? c.decode(String.self, forKey: .lockAfter)
            saveQuestions = try? c.decode(Bool.self, forKey: .saveQuestions)
        }
    }
}

/// The settings as Finances holds them: read once from their store, kept in memory, and written back on each change.
/// After a read that failed with anything but "no item", the defaults loaded instead, and writing them would replace
/// the stored values (and could silently lengthen the unlock or lock-after); so nothing is ever written back, and
/// changes hold in memory until Finances quits.
public struct CLISettingsPersistence: Sendable {
    public private(set) var settings: CLISettingsModel
    /// False after a read that failed: changes stay in memory only.
    public let writesBack: Bool
    private let store: any CLISettingsStore

    public init(store: any CLISettingsStore) {
        self.store = store
        do {
            settings = CLISettingsModel.decode(try store.read())
            writesBack = true
        } catch {
            settings = CLISettingsModel()
            writesBack = false
        }
    }

    /// Takes `new`, and writes it unless the read failed. Throws only when a write was tried and failed; the change
    /// holds in memory all the same.
    public mutating func set(_ new: CLISettingsModel) throws {
        settings = new
        guard writesBack else { return }
        try new.save(to: store)
    }
}

public enum CLISettingParseError: Error, Sendable, Equatable {
    case unknownKey(String)
    case badValue(key: String, value: String)
    /// The CLI may turn its own access off, never on.
    case cannotRaiseAccess
}

/// One settings change, from `finances settings set <key> <value>` or from the Mac's Settings.
public enum CLISettingChange: Sendable, Equatable {
    case unlockFor(CLIUnlockDuration)
    case lockAfter(AppLockAfter)
    case saveQuestions(Bool)
    case access(CLIAccessLevel)

    /// The CLI's keys and values, matched exactly (no case folding or trimming).
    public static func parse(key: String, value: String) throws(CLISettingParseError) -> CLISettingChange {
        let bad = CLISettingParseError.badValue(key: key, value: value)
        switch key {
        case "cli.unlock-for":
            guard let duration = CLIUnlockDuration(rawValue: value) else { throw bad }
            return .unlockFor(duration)
        case "app.lock-after":
            guard let after = AppLockAfter(rawValue: value) else { throw bad }
            return .lockAfter(after)
        case "cli.save-questions":
            switch value {
            case "on": return .saveQuestions(true)
            case "off": return .saveQuestions(false)
            default: throw bad
            }
        case "cli.access":
            switch CLIAccessLevel(rawValue: value) {
            case .off: return .access(.off)
            case .read, .readWrite: throw .cannotRaiseAccess
            case nil: throw bad
            }
        default:
            throw .unknownKey(key)
        }
    }

    public func applied(to settings: CLISettingsModel) -> CLISettingsModel {
        var out = settings
        switch self {
        case .unlockFor(let duration): out.unlockFor = duration
        case .lockAfter(let after): out.lockAfter = after
        case .saveQuestions(let save): out.saveQuestions = save
        case .access(let level): out.access = level
        }
        return out
    }

    /// Completes "Touch ID to …", naming the new value. The phrase depends only on the change; `settings` is the
    /// current state, taken so callers always pass what the change is made from.
    public func reason(from settings: CLISettingsModel) -> String {
        switch self {
        case .unlockFor(.off): "turn off Touch ID for the command line"
        case .unlockFor(let duration): "change how long the CLI stays unlocked to \(duration.label)"
        case .lockAfter(let after): "change how long Finances waits before locking to \(after.label)"
        case .saveQuestions(true): "save CLI questions to Ask history"
        case .saveQuestions(false): "stop saving CLI questions to Ask history"
        case .access(.off): "turn off command-line access"
        case .access(.read): "turn on read-only command-line access"
        case .access(.readWrite): "turn on read-and-write command-line access"
        }
    }

    /// True when the change loosens nothing: a shorter (or the same) unlock, with Off the loosest; a
    /// shorter (or the same) lock-after; saving off, or unchanged; a lower (or the same) access level.
    public func isStricter(than settings: CLISettingsModel) -> Bool {
        switch self {
        case .unlockFor(let duration): (duration.seconds ?? .max) <= (settings.unlockFor.seconds ?? .max)
        case .lockAfter(let after): after.seconds <= settings.lockAfter.seconds
        case .saveQuestions(let save): !save || settings.saveQuestions
        case .access(let level): level.rank <= settings.access.rank
        }
    }
}
