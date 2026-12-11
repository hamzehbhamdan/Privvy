// The /settings picker's state machine. Pure: the session feeds it keys and draws `label`/`value`; on `.save` it sends
// `settings set` (which asks for Touch ID), then rebuilds the picker from fresh settings.
import Foundation

public struct CLISettingsPicker: Equatable, Sendable {
    public enum Row: Int, CaseIterable, Sendable {
        case access, unlockFor, lockAfter, saveQuestions

        /// The `settings set` key that changes this row.
        public var key: String { CLISettingsPicker.keys[rawValue] }
    }
    public enum Outcome: Equatable, Sendable { case none, moved, save(key: String, value: String), close }

    public private(set) var row: Row
    /// What each row held when the picker was built, as codes (indexed by `Row.rawValue`).
    private let built: [String]
    /// What each row shows now; differs from `built` only after ←/→.
    private var current: [String]

    public init(_ settings: CLISettings, row: Row = .access) {
        self.row = row
        let codes = [settings.access, settings.unlockFor, settings.lockAfter, settings.saveQuestions ? "on" : "off"]
        built = codes
        current = codes
    }

    public func label(_ row: Row) -> String {
        switch row {
        case .access: "Access"
        case .unlockFor: "CLI unlock lasts"
        case .lockAfter: "Lock Finances after"
        case .saveQuestions: "Save CLI questions"
        }
    }

    /// Codes, in order. Access only ever lowers: it never offers more than the Mac's Settings gave.
    public func choices(_ row: Row) -> [String] {
        switch row {
        case .access: built[Row.access.rawValue] == CLIAccessLevel.off.rawValue ? ["off"] : ["read", "off"]
        case .unlockFor: CLIUnlockDuration.allCases.map(\.rawValue)
        case .lockAfter: AppLockAfter.allCases.map(\.rawValue)
        case .saveQuestions: ["on", "off"]
        }
    }

    /// The selected value in words; a code this tool doesn't know is shown as it came.
    public func value(_ row: Row) -> String {
        let code = current[row.rawValue]
        let words = Self.words
        switch row {
        case .access: return words.access(code)
        case .unlockFor: return words.unlockFor(code)
        case .lockAfter: return words.lockAfter(code)
        case .saveQuestions: return code == "on" ? words.onOff(true) : code == "off" ? words.onOff(false) : code
        }
    }

    public mutating func handle(_ key: CLIKey) -> Outcome {
        switch key {
        case .up: return moveRow(-1)
        case .down: return moveRow(1)
        case .left: return moveValue(-1)
        case .right: return moveValue(1)
        case .escape: return .close
        case .enter:
            let i = row.rawValue
            guard current[i] != built[i] else { return .none }
            return .save(key: Self.keys[i], value: current[i])
        default: return .none
        }
    }

    private static let keys = ["cli.access", "cli.unlock-for", "app.lock-after", "cli.save-questions"]
    private static let words = CLIWords(locale: .current, timeZone: .current, now: Date())

    private mutating func moveRow(_ step: Int) -> Outcome {
        guard let next = Row(rawValue: row.rawValue + step) else { return .none }
        row = next
        return .moved
    }

    private mutating func moveValue(_ step: Int) -> Outcome {
        let options = choices(row)
        // A value that isn't one of the choices sits at the first one until the person moves.
        let at = options.firstIndex(of: current[row.rawValue]) ?? 0
        let to = at + step
        guard options.indices.contains(to), options[to] != current[row.rawValue] else { return .none }
        current[row.rawValue] = options[to]
        return .moved
    }
}
