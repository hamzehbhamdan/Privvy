// The two looks of the interactive session, and the one-word file that remembers the chosen one.
import Foundation

public enum CLILook: String, CaseIterable, Sendable {
    case inline, full

    public var title: String {
        switch self {
        case .inline: "Inline, like Claude Code"
        case .full: "Full screen"
        }
    }
}

public enum CLILookPreference {
    public static let fileName = "look"

    /// The look saved in the file: `inline` or `full` (spaces and a final newline allowed), else nil.
    public static func read(from url: URL) -> CLILook? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return CLILook(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func write(_ look: CLILook, to url: URL) throws {
        try (look.rawValue + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
