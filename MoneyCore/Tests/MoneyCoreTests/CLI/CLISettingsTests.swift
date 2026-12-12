// The CLI's settings: defaults, storage (fail closed), the `finances settings set` keys, the Touch ID reason, strictness.
import Foundation
import Synchronization
import Testing
@testable import MoneyCore

@Suite("CLI settings")
struct CLISettingsTests {
    static let keys: Set<String> = ["cli.access", "cli.unlockFor", "lock.after", "cli.saveQuestions"]

    static func store(holding json: String) throws -> InMemoryCLISettingsStore {
        let store = InMemoryCLISettingsStore()
        try store.write(Data(json.utf8))
        return store
    }

    @Test func defaults() {
        let expected = CLISettingsModel(access: .off, unlockFor: .h24, lockAfter: .m5, saveQuestions: false)
        #expect(CLISettingsModel() == expected)
        #expect(CLIUnlockDuration.default == .h24)
        #expect(AppLockAfter.default == .m5)
    }

    @Test func roundTripThroughStore() throws {
        let store = InMemoryCLISettingsStore()
        let model = CLISettingsModel(access: .read, unlockFor: .d7, lockAfter: .m15, saveQuestions: true)
        try model.save(to: store)
        #expect(CLISettingsModel.load(from: store) == model)

        let back = CLISettingsModel(access: .off, unlockFor: .off, lockAfter: .h1, saveQuestions: false)
        try back.save(to: store)
        #expect(CLISettingsModel.load(from: store) == back)
    }

    @Test func missingItemLoadsDefaults() {
        let store = InMemoryCLISettingsStore()
        #expect(try store.read() == nil)
        #expect(CLISettingsModel.load(from: store) == CLISettingsModel())
    }

    @Test func garbageLoadsDefaults() throws {
        let garbage = ["", "garbage", "null", "[]", "\"read\"", "42", "true", #"{"cli.access":"read""#,
                       #"[{"cli.access":"read"}]"#, "{}"]
        for text in garbage {
            #expect(CLISettingsModel.load(from: try Self.store(holding: text)) == CLISettingsModel(), "\(text)")
        }
        let store = InMemoryCLISettingsStore()
        try store.write(Data([0xFF, 0xFE, 0x7B, 0x00]))
        #expect(CLISettingsModel.load(from: store) == CLISettingsModel())
    }

    @Test func badFieldFallsBackPerField() throws {
        let good = CLISettingsModel(access: .read, unlockFor: .h1, lockAfter: .m15, saveQuestions: true)
        let fields: [String: String] = [
            "cli.access": #""read""#, "cli.unlockFor": #""1h""#, "lock.after": #""15m""#, "cli.saveQuestions": "true",
        ]
        func json(_ fields: [String: String]) -> String {
            "{" + fields.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",") + "}"
        }
        #expect(CLISettingsModel.load(from: try Self.store(holding: json(fields))) == good)

        let bad: [(key: String, values: [String], fallback: CLISettingsModel)] = [
            ("cli.access", [#""admin""#, #""READ""#, #""""#, "1", "true", "null", #"["read"]"#],
             CLISettingsModel(access: .off, unlockFor: .h1, lockAfter: .m15, saveQuestions: true)),
            ("cli.unlockFor", [#""forever""#, #""24H""#, #"" 1h""#, "86400", "null", #"{"h":1}"#],
             CLISettingsModel(access: .read, unlockFor: .h24, lockAfter: .m15, saveQuestions: true)),
            ("lock.after", [#""never""#, #""5 minutes""#, "42", "false"],
             CLISettingsModel(access: .read, unlockFor: .h1, lockAfter: .m5, saveQuestions: true)),
            // Only a JSON boolean counts: not 1, nor a string that reads as true.
            ("cli.saveQuestions", ["1", #""true""#, #""yes""#, #""on""#, "null"],
             CLISettingsModel(access: .read, unlockFor: .h1, lockAfter: .m15, saveQuestions: false)),
        ]
        for (key, values, fallback) in bad {
            for value in values {
                var stored = fields
                stored[key] = value
                #expect(CLISettingsModel.load(from: try Self.store(holding: json(stored))) == fallback, "\(key)=\(value)")
            }
            var missing = fields
            missing[key] = nil
            #expect(CLISettingsModel.load(from: try Self.store(holding: json(missing))) == fallback, "no \(key)")
        }

        // An unknown extra key changes nothing.
        var extra = fields
        extra["cli.admin"] = "true"
        #expect(CLISettingsModel.load(from: try Self.store(holding: json(extra))) == good)
    }

    @Test func storedReadWriteLoadsAsOff() throws {
        let json = #"{"cli.access":"read-write","cli.saveQuestions":true,"cli.unlockFor":"7d","lock.after":"30m"}"#
        #expect(CLISettingsModel.load(from: try Self.store(holding: json))
            == CLISettingsModel(access: .off, unlockFor: .d7, lockAfter: .m30, saveQuestions: true))

        let store = InMemoryCLISettingsStore()
        try CLISettingsModel(access: .readWrite, unlockFor: .h8).save(to: store)
        #expect(CLISettingsModel.load(from: store) == CLISettingsModel(access: .off, unlockFor: .h8))
        #expect(CLIAccessLevel.allCases.filter { !CLIAccessLevel.selectable.contains($0) } == [.readWrite])
    }

    @Test func wireFormatIsCompactJSONWithTheFourKeys() throws {
        let store = InMemoryCLISettingsStore()
        try CLISettingsModel(access: .read, unlockFor: .d7, lockAfter: .m15, saveQuestions: true).save(to: store)
        let data = try #require(try store.read())
        #expect(String(decoding: data, as: UTF8.self)
            == #"{"cli.access":"read","cli.saveQuestions":true,"cli.unlockFor":"7d","lock.after":"15m"}"#)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == Self.keys)

        try CLISettingsModel().save(to: store)
        #expect(String(decoding: try #require(try store.read()), as: UTF8.self)
            == #"{"cli.access":"off","cli.saveQuestions":false,"cli.unlockFor":"24h","lock.after":"5m"}"#)
    }

    /// Leaves its one small item in place afterwards: nothing is deleted.
    @Test(.enabled(if: KeychainVault.isUsable(), "The data-protection keychain needs an entitled process"))
    func keychainStoreRoundTrip() throws {
        let store = KeychainCLISettingsStore(service: "com.example.money.tests.cli-settings")
        let model = CLISettingsModel(access: .read, unlockFor: .h8, lockAfter: .m30, saveQuestions: true)
        try model.save(to: store)
        #expect(CLISettingsModel.load(from: store) == model)
        // A second save updates the same item.
        let back = CLISettingsModel(access: .off, unlockFor: .off, lockAfter: .m1, saveQuestions: false)
        try back.save(to: store)
        #expect(CLISettingsModel.load(from: store) == back)
    }

    /// Unsigned test runners can't use the data-protection keychain: a read finds nothing (or fails), so loading gives
    /// the defaults (access off), and saving throws, so the settings live in memory only.
    @Test(.enabled(if: !KeychainVault.isUsable(), "Only when the data-protection keychain isn't usable"))
    func keychainStoreFailsClosedWhenUnusable() {
        let store = KeychainCLISettingsStore(service: "com.example.money.tests.cli-settings")
        if case .success(let data) = Result(catching: { try store.read() }) { #expect(data == nil) }
        #expect(CLISettingsModel.load(from: store) == CLISettingsModel())
        #expect(CLISettingsPersistence(store: store).settings == CLISettingsModel())
        #expect(throws: (any Error).self) { try CLISettingsModel(access: .read).save(to: store) }
    }

    /// A store whose read fails with something other than "no item" (the Keychain locked or refusing, say), and which
    /// counts writes.
    final class UnreadableStore: CLISettingsStore {
        let writes = Mutex(0)
        func read() throws -> Data? { throw VaultError.keychain(-25308) }   // errSecInteractionNotAllowed
        func write(_ data: Data) throws { writes.withLock { $0 += 1 } }
    }

    /// Reads nothing, and every write fails.
    final class UnwritableStore: CLISettingsStore {
        func read() throws -> Data? { nil }
        func write(_ data: Data) throws { throw VaultError.keychain(-34018) }
    }

    /// After a read that failed, the defaults that loaded instead must never replace the stored values (which could
    /// silently lengthen the unlock or lock-after): changes hold in memory until Finances quits.
    @Test func aFailedReadIsNeverWrittenOver() throws {
        let store = UnreadableStore()
        #expect(CLISettingsModel.load(from: store) == CLISettingsModel())
        var kept = CLISettingsPersistence(store: store)
        #expect(kept.settings == CLISettingsModel())
        #expect(!kept.writesBack)
        try kept.set(CLISettingsModel(access: .read, unlockFor: .h1))
        try kept.set(CLISettingsModel(access: .off, unlockFor: .h1, lockAfter: .m1))
        #expect(kept.settings == CLISettingsModel(access: .off, unlockFor: .h1, lockAfter: .m1))
        #expect(store.writes.withLock { $0 } == 0)
    }

    /// No item yet, or one that reads but holds nothing usable: a change is written, as before.
    @Test func aMissingOrUnusableItemIsWritten() throws {
        let missing = InMemoryCLISettingsStore()
        var kept = CLISettingsPersistence(store: missing)
        #expect(kept.writesBack && kept.settings == CLISettingsModel())
        try kept.set(CLISettingsModel(access: .read))
        #expect(CLISettingsModel.load(from: missing) == CLISettingsModel(access: .read))

        let garbage = try Self.store(holding: "garbage")
        var replaced = CLISettingsPersistence(store: garbage)
        #expect(replaced.writesBack && replaced.settings == CLISettingsModel())
        try replaced.set(CLISettingsModel(access: .read, unlockFor: .h8))
        #expect(CLISettingsModel.load(from: garbage) == CLISettingsModel(access: .read, unlockFor: .h8))

        let model = CLISettingsModel(access: .read, unlockFor: .d7, lockAfter: .m15, saveQuestions: true)
        let stored = InMemoryCLISettingsStore()
        try model.save(to: stored)
        #expect(CLISettingsPersistence(store: stored).settings == model)
    }

    /// A write that fails still leaves the change in memory, and says so by throwing.
    @Test func aFailedWriteKeepsTheChangeInMemory() {
        var kept = CLISettingsPersistence(store: UnwritableStore())
        #expect(kept.writesBack)
        #expect(throws: VaultError.keychain(-34018)) { try kept.set(CLISettingsModel(access: .read)) }
        #expect(kept.settings == CLISettingsModel(access: .read))
    }

    @Test func rawValuesAndLabels() {
        #expect(CLIAccessLevel.allCases.map(\.rawValue) == ["off", "read", "read-write"])
        #expect(CLIAccessLevel.selectable == [.off, .read])
        #expect(CLIUnlockDuration.allCases.map(\.rawValue) == ["5m", "1h", "8h", "24h", "7d", "14d", "off"])
        #expect(CLIUnlockDuration.allCases.map(\.seconds) == [300, 3_600, 28_800, 86_400, 604_800, 1_209_600, nil])
        #expect(CLIUnlockDuration.allCases.map(\.label)
            == ["5 minutes", "1 hour", "8 hours", "24 hours", "7 days", "14 days", "off"])
        #expect(CLIUnlockDuration.allCases.map(\.title)
            == ["5 minutes", "1 hour", "8 hours", "24 hours", "7 days", "14 days", "Off"])
        #expect(AppLockAfter.allCases.map(\.rawValue) == ["1m", "5m", "15m", "30m", "1h"])
        #expect(AppLockAfter.allCases.map(\.seconds) == [60, 300, 900, 1_800, 3_600])
        #expect(AppLockAfter.allCases.map(\.label) == ["1 minute", "5 minutes", "15 minutes", "30 minutes", "1 hour"])
    }

    @Test func parseEveryKeyAndValue() throws {
        let unlock: [(String, CLIUnlockDuration)] = [("5m", .m5), ("1h", .h1), ("8h", .h8), ("24h", .h24),
                                                     ("7d", .d7), ("14d", .d14), ("off", .off)]
        for (value, duration) in unlock {
            #expect(try CLISettingChange.parse(key: "cli.unlock-for", value: value) == .unlockFor(duration))
        }
        let lock: [(String, AppLockAfter)] = [("1m", .m1), ("5m", .m5), ("15m", .m15), ("30m", .m30), ("1h", .h1)]
        for (value, after) in lock {
            #expect(try CLISettingChange.parse(key: "app.lock-after", value: value) == .lockAfter(after))
        }
        #expect(try CLISettingChange.parse(key: "cli.save-questions", value: "on") == .saveQuestions(true))
        #expect(try CLISettingChange.parse(key: "cli.save-questions", value: "off") == .saveQuestions(false))
        #expect(try CLISettingChange.parse(key: "cli.access", value: "off") == .access(.off))
    }

    @Test func accessReadCannotBeSetFromCLI() {
        #expect(throws: CLISettingParseError.cannotRaiseAccess) {
            try CLISettingChange.parse(key: "cli.access", value: "read")
        }
        #expect(throws: CLISettingParseError.cannotRaiseAccess) {
            try CLISettingChange.parse(key: "cli.access", value: "read-write")
        }
    }

    @Test func badValueRejected() {
        #expect(throws: CLISettingParseError.unknownKey("cli.unlockFor")) {
            try CLISettingChange.parse(key: "cli.unlockFor", value: "1h")
        }
        #expect(throws: CLISettingParseError.unknownKey("")) { try CLISettingChange.parse(key: "", value: "on") }
        #expect(throws: CLISettingParseError.unknownKey("CLI.ACCESS")) {
            try CLISettingChange.parse(key: "CLI.ACCESS", value: "off")
        }
        let bad: [(String, String)] = [
            ("cli.unlock-for", "2h"), ("cli.unlock-for", "24H"), ("cli.unlock-for", " 1h"), ("cli.unlock-for", ""),
            ("cli.unlock-for", "86400"), ("app.lock-after", "never"), ("app.lock-after", "8h"),
            ("app.lock-after", "1m "), ("cli.save-questions", "true"), ("cli.save-questions", "ON"),
            ("cli.save-questions", "yes"), ("cli.access", "on"), ("cli.access", "Off"), ("cli.access", "readWrite"),
            ("cli.access", ""),
        ]
        for (key, value) in bad {
            #expect(throws: CLISettingParseError.badValue(key: key, value: value)) {
                try CLISettingChange.parse(key: key, value: value)
            }
        }
    }

    @Test func appliedChangesOnlyItsSetting() {
        let base = CLISettingsModel(access: .read, unlockFor: .h24, lockAfter: .m5, saveQuestions: false)
        #expect(CLISettingChange.unlockFor(.d7).applied(to: base)
            == CLISettingsModel(access: .read, unlockFor: .d7, lockAfter: .m5, saveQuestions: false))
        #expect(CLISettingChange.lockAfter(.m30).applied(to: base)
            == CLISettingsModel(access: .read, unlockFor: .h24, lockAfter: .m30, saveQuestions: false))
        #expect(CLISettingChange.saveQuestions(true).applied(to: base)
            == CLISettingsModel(access: .read, unlockFor: .h24, lockAfter: .m5, saveQuestions: true))
        #expect(CLISettingChange.access(.off).applied(to: base)
            == CLISettingsModel(access: .off, unlockFor: .h24, lockAfter: .m5, saveQuestions: false))
    }

    @Test func reasonText() throws {
        let s = CLISettingsModel(access: .read)
        #expect(try CLISettingChange.parse(key: "cli.unlock-for", value: "7d").reason(from: s)
            == "change how long the CLI stays unlocked to 7 days")
        #expect(CLISettingChange.unlockFor(.off).reason(from: s) == "turn off Touch ID for the command line")
        #expect(try CLISettingChange.parse(key: "cli.unlock-for", value: "off").reason(from: s)
            == "turn off Touch ID for the command line")
        #expect(CLISettingChange.unlockFor(.m5).reason(from: s)
            == "change how long the CLI stays unlocked to 5 minutes")
        #expect(CLISettingChange.lockAfter(.m15).reason(from: s)
            == "change how long Finances waits before locking to 15 minutes")
        #expect(CLISettingChange.lockAfter(.m1).reason(from: s)
            == "change how long Finances waits before locking to 1 minute")
        #expect(CLISettingChange.saveQuestions(true).reason(from: s) == "save CLI questions to Ask history")
        #expect(CLISettingChange.saveQuestions(false).reason(from: s) == "stop saving CLI questions to Ask history")
        #expect(CLISettingChange.access(.off).reason(from: s) == "turn off command-line access")
        #expect(CLISettingChange.access(.read).reason(from: CLISettingsModel())
            == "turn on read-only command-line access")
    }

    @Test func stricterDetection() {
        let s = CLISettingsModel(access: .read, unlockFor: .h8, lockAfter: .m15, saveQuestions: true)

        // A shorter unlock is stricter, Off is the loosest; a longer one isn't.
        #expect(!CLISettingChange.unlockFor(.off).isStricter(than: s))
        #expect(CLISettingChange.unlockFor(.m5).isStricter(than: s))
        #expect(CLISettingChange.unlockFor(.h1).isStricter(than: s))
        #expect(CLISettingChange.unlockFor(.h8).isStricter(than: s))
        #expect(!CLISettingChange.unlockFor(.h24).isStricter(than: s))
        #expect(!CLISettingChange.unlockFor(.d7).isStricter(than: s))
        #expect(CLISettingChange.unlockFor(.m5).isStricter(than: CLISettingsModel(unlockFor: .off)))
        #expect(CLISettingChange.unlockFor(.off).isStricter(than: CLISettingsModel(unlockFor: .off)))

        // A shorter lock-after is stricter.
        #expect(CLISettingChange.lockAfter(.m1).isStricter(than: s))
        #expect(CLISettingChange.lockAfter(.m5).isStricter(than: s))
        #expect(CLISettingChange.lockAfter(.m15).isStricter(than: s))
        #expect(!CLISettingChange.lockAfter(.m30).isStricter(than: s))
        #expect(!CLISettingChange.lockAfter(.h1).isStricter(than: s))

        // Saving off is stricter; turning it on isn't.
        #expect(CLISettingChange.saveQuestions(false).isStricter(than: s))
        #expect(CLISettingChange.saveQuestions(true).isStricter(than: s))
        #expect(!CLISettingChange.saveQuestions(true).isStricter(than: CLISettingsModel(saveQuestions: false)))
        #expect(CLISettingChange.saveQuestions(false).isStricter(than: CLISettingsModel(saveQuestions: false)))

        // A lower access level is stricter; raising it isn't.
        #expect(CLISettingChange.access(.off).isStricter(than: s))
        #expect(CLISettingChange.access(.read).isStricter(than: s))
        #expect(CLISettingChange.access(.off).isStricter(than: CLISettingsModel(access: .off)))
        #expect(!CLISettingChange.access(.read).isStricter(than: CLISettingsModel(access: .off)))
        #expect(!CLISettingChange.access(.readWrite).isStricter(than: s))
        #expect(!CLISettingChange.access(.readWrite).isStricter(than: CLISettingsModel(access: .off)))
        #expect(CLISettingChange.access(.read).isStricter(than: CLISettingsModel(access: .readWrite)))
    }

    @Test func unlockDurations() {
        #expect(CLIUnlockDuration.allCases == [.m5, .h1, .h8, .h24, .d7, .d14, .off])
        #expect(CLIUnlockDuration.d14.seconds == 1_209_600)
        #expect(CLIUnlockDuration.off.seconds == nil)
        #expect(CLIUnlockDuration.d14.title == "14 days")
        #expect(CLIUnlockDuration.off.title == "Off")
    }

    @Test func storedEachLoadsAsFiveMinutes() {
        #expect(CLISettingsModel.decode(Data(#"{"cli.unlockFor":"each"}"#.utf8)).unlockFor == .m5)
        // Other unknown values still fall back to the default.
        #expect(CLISettingsModel.decode(Data(#"{"cli.unlockFor":"2h"}"#.utf8)).unlockFor == .h24)
    }

    @Test func parsesNewCodes() throws {
        #expect(try CLISettingChange.parse(key: "cli.unlock-for", value: "14d") == .unlockFor(.d14))
        #expect(try CLISettingChange.parse(key: "cli.unlock-for", value: "off") == .unlockFor(.off))
        #expect(throws: CLISettingParseError.badValue(key: "cli.unlock-for", value: "each")) {
            try CLISettingChange.parse(key: "cli.unlock-for", value: "each")
        }
    }

    @Test func offIsLoosest() {
        let day = CLISettingsModel(access: .read, unlockFor: .h24)
        let off = CLISettingsModel(access: .read, unlockFor: .off)
        #expect(!CLISettingChange.unlockFor(.off).isStricter(than: day))
        #expect(CLISettingChange.unlockFor(.d14).isStricter(than: off))
        #expect(!CLISettingChange.unlockFor(.d14).isStricter(than: CLISettingsModel(access: .read, unlockFor: .d7)))
    }
}
