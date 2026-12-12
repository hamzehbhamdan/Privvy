// Decides what a line typed in the session means: a question for Ask, a table command, or a `/` session command.
import Foundation

public struct CLIMenuEntry: Equatable, Sendable {
    public let name: String
    public let summary: String

    public init(name: String, summary: String) {
        self.name = name; self.summary = summary
    }
}

public enum CLISessionCommand: Equatable, Sendable {
    case empty, question(String), run(CLIInvocation), help(String?)
    case settings, status, unlock, lock, newChat, look, quit
}

public enum CLISessionCommands {
    /// Every `/` command, in the order the menu lists them.
    public static let menu: [CLIMenuEntry] = [
        CLIMenuEntry(name: "summary", summary: "Net worth, this month against budget, what's due soon"),
        CLIMenuEntry(name: "accounts", summary: "Accounts and balances"),
        CLIMenuEntry(name: "tx", summary: "Transactions, newest first"),
        CLIMenuEntry(name: "spending", summary: "Spending by category or merchant"),
        CLIMenuEntry(name: "budget", summary: "Each budget line: spent, left, and pace"),
        CLIMenuEntry(name: "bills", summary: "Recurring bills and subscriptions"),
        CLIMenuEntry(name: "networth", summary: "Net worth now, and over time"),
        CLIMenuEntry(name: "cashflow", summary: "Income, spending and net by month"),
        CLIMenuEntry(name: "investments", summary: "Holdings and returns"),
        CLIMenuEntry(name: "settings", summary: "See settings, or change one (Touch ID)"),
        CLIMenuEntry(name: "status", summary: "Lock state, sync and settings"),
        CLIMenuEntry(name: "unlock", summary: "Unlock the command line with Touch ID"),
        CLIMenuEntry(name: "lock", summary: "Lock the command line now"),
        CLIMenuEntry(name: "new", summary: "Start a new conversation"),
        CLIMenuEntry(name: "look", summary: "Switch between Inline and Full screen"),
        CLIMenuEntry(name: "help", summary: "Commands and keys"),
        CLIMenuEntry(name: "quit", summary: "Leave."),
    ]

    /// The entries whose name starts with what follows the `/`, while the line is still that one word.
    public static func matches(_ typed: String) -> [CLIMenuEntry] {
        guard typed.hasPrefix("/"), !typed.contains(where: \.isWhitespace) else { return [] }
        let prefix = String(typed.dropFirst())
        return menu.filter { $0.name.hasPrefix(prefix) }
    }

    /// Options a session never takes: they belong to one-shot runs.
    private static let refused: Set<String> = ["--json", "--csv", "--save", "--test-profile", "--no-color", "-h",
                                               "--help", "--look", "--version"]
    /// The table commands run through the one-shot parser.
    private static let tableCommands: Set<String> = ["summary", "accounts", "tx", "spending", "budget", "bills",
                                                     "networth", "cashflow", "investments"]
    private static let noArguments: [String: CLISessionCommand] = [
        "status": .status, "unlock": .unlock, "lock": .lock, "look": .look, "new": .newChat, "settings": .settings,
        "quit": .quit,
    ]

    public static func parse(_ line: String) throws(CLIUsageError) -> CLISessionCommand {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if trimmed == "exit" || trimmed == "quit" { return .quit }
        guard trimmed.hasPrefix("/") else { return .question(trimmed) }

        let words = try CLIShellWords.split(String(trimmed.dropFirst()))
        guard let name = words.first else { throw unknown("") }
        let rest = Array(words.dropFirst())
        if let flag = rest.first(where: { refused.contains($0) }) {
            throw CLIUsageError("`\(flag)` doesn't apply in a session.")
        }
        if name == "help" {
            guard rest.count <= 1 else { throw CLIUsageError("`/help` takes one topic at most.") }
            guard let word = rest.first else { return .help(nil) }
            // A session command, with or without its `/`; the one-shot topics (`privacy`, `json`) aren't here.
            let topic = String(word.drop { $0 == "/" })
            guard menu.contains(where: { $0.name == topic }) else { throw unknown(topic) }
            return .help(topic)
        }
        if let command = noArguments[name] {
            guard rest.isEmpty else { throw CLIUsageError("`/\(name)` takes no arguments.") }
            return command
        }
        guard tableCommands.contains(name) else { throw unknown(name) }
        let invocation = try CLIArgumentParser.parse([name] + rest, testProfile: false)
        // Only the table itself runs here: an option that turns it into another command (as `--version` would) is
        // refused above, and anything else that slips through is refused here.
        guard invocation.command.name == name else { throw CLIUsageError("`/\(name)` can't run that way in a session.") }
        return .run(invocation)
    }

    private static func unknown(_ name: String) -> CLIUsageError {
        CLIUsageError("Unknown command /\(name). Type /help for the list.")
    }
}
