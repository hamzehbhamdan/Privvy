import Testing
@testable import MoneyCore

@Suite("CLI session commands")
struct CLISessionCommandTests {
    private func table(_ words: [String]) throws -> CLISessionCommand {
        .run(try CLIArgumentParser.parse(words, testProfile: false))
    }

    @Test func emptyQuitAndQuestions() throws {
        #expect(try CLISessionCommands.parse("") == .empty)
        #expect(try CLISessionCommands.parse("   ") == .empty)
        #expect(try CLISessionCommands.parse("exit") == .quit)
        #expect(try CLISessionCommands.parse(" quit ") == .quit)
        #expect(try CLISessionCommands.parse("/quit") == .quit)
        #expect(try CLISessionCommands.parse("Quit") == .question("Quit"))
        #expect(try CLISessionCommands.parse("how much?") == .question("how much?"))
        #expect(try CLISessionCommands.parse("  how much? ") == .question("how much?"))
    }

    @Test func tableCommands() throws {
        #expect(try CLISessionCommands.parse("/tx -n 5 --category Groceries")
            == table(["tx", "-n", "5", "--category", "Groceries"]))
        #expect(try CLISessionCommands.parse("/budget --month 2026-11") == table(["budget", "--month", "2026-11"]))
        #expect(try CLISessionCommands.parse("/tx --merchant \"Corner Café\"")
            == table(["tx", "--merchant", "Corner Café"]))
        #expect(try CLISessionCommands.parse("/summary") == table(["summary"]))
    }

    @Test func refusedFlags() {
        for flag in ["--json", "--csv", "--save", "--test-profile", "--no-color", "-h", "--help", "--version"] {
            #expect(throws: CLIUsageError("`\(flag)` doesn't apply in a session.")) {
                try CLISessionCommands.parse("/tx \(flag) x")
            }
        }
        #expect(throws: CLIUsageError("`--look` doesn't apply in a session.")) {
            try CLISessionCommands.parse("/tx --look full")
        }
        #expect(throws: CLIUsageError("`--json` doesn't apply in a session.")) {
            try CLISessionCommands.parse("/status --json")
        }
    }

    @Test func onlyTableCommandsRun() throws {
        // `--version` would turn `/tx` into `finances version`: refused like the other one-shot options.
        #expect(throws: CLIUsageError("`--version` doesn't apply in a session.")) {
            try CLISessionCommands.parse("/tx --version")
        }
        #expect(throws: CLIUsageError("`--version` doesn't apply in a session.")) {
            try CLISessionCommands.parse("/summary --version")
        }
        for name in ["summary", "accounts", "tx", "spending", "budget", "bills", "networth", "cashflow", "investments"] {
            guard case .run(let invocation) = try CLISessionCommands.parse("/\(name)") else {
                Issue.record("/\(name) didn't run a table"); continue
            }
            #expect(invocation.command.name == name)
        }
    }

    @Test func sessionCommands() throws {
        #expect(try CLISessionCommands.parse("/settings") == .settings)
        #expect(try CLISessionCommands.parse("/status") == .status)
        #expect(try CLISessionCommands.parse("/unlock") == .unlock)
        #expect(try CLISessionCommands.parse("/lock") == .lock)
        #expect(try CLISessionCommands.parse("/new") == .newChat)
        #expect(try CLISessionCommands.parse("/look") == .look)
        #expect(try CLISessionCommands.parse("/help") == .help(nil))
        #expect(try CLISessionCommands.parse("/help tx") == .help("tx"))
    }

    /// `/help` takes a session command's name, with or without its `/`. Anything else (a one-shot topic, a one-shot
    /// command a session doesn't have) is a mistake, said as one, never a one-shot page.
    @Test func helpTopicsAreSessionCommands() throws {
        for entry in CLISessionCommands.menu {
            #expect(try CLISessionCommands.parse("/help \(entry.name)") == .help(entry.name))
            #expect(try CLISessionCommands.parse("/help /\(entry.name)") == .help(entry.name))
        }
        for topic in ["nope", "privacy", "json", "exit-codes", "ask", "chat", "install", "version"] {
            #expect(throws: CLIUsageError("Unknown command /\(topic). Type /help for the list.")) {
                try CLISessionCommands.parse("/help \(topic)")
            }
            #expect(throws: CLIUsageError("Unknown command /\(topic). Type /help for the list.")) {
                try CLISessionCommands.parse("/help /\(topic)")
            }
        }
    }

    @Test func argumentsWhereNoneAreTaken() {
        #expect(throws: CLIUsageError("`/lock` takes no arguments.")) { try CLISessionCommands.parse("/lock now") }
        #expect(throws: CLIUsageError("`/new` takes no arguments.")) { try CLISessionCommands.parse("/new x") }
        #expect(throws: CLIUsageError("`/help` takes one topic at most.")) { try CLISessionCommands.parse("/help a b") }
    }

    @Test func errors() {
        #expect(throws: CLIUsageError("Unknown command /nope. Type /help for the list.")) {
            try CLISessionCommands.parse("/nope")
        }
        #expect(throws: CLIUsageError("Unknown command /exit. Type /help for the list.")) {
            try CLISessionCommands.parse("/exit")
        }
        #expect(throws: CLIUsageError("Unknown command /. Type /help for the list.")) { try CLISessionCommands.parse("/") }
        #expect(throws: CLIUsageError("`-n` needs a whole number of 1 or more, not `x`.")) {
            try CLISessionCommands.parse("/tx -n x")
        }
        #expect(throws: CLIUsageError("A quote isn't closed.")) { try CLISessionCommands.parse("/tx --merchant \"a") }
    }

    @Test func menuAndMatches() {
        let names = CLISessionCommands.menu.map(\.name)
        #expect(names == ["summary", "accounts", "tx", "spending", "budget", "bills", "networth", "cashflow",
                          "investments", "settings", "status", "unlock", "lock", "new", "look", "help", "quit"])
        #expect(CLISessionCommands.menu.first?.summary == "Net worth, this month against budget, what's due soon")
        #expect(CLISessionCommands.menu.last == CLIMenuEntry(name: "quit", summary: "Leave."))
        #expect(CLISessionCommands.matches("/").map(\.name) == names)
        #expect(CLISessionCommands.matches("/s").map(\.name) == ["summary", "spending", "settings", "status"])
        #expect(CLISessionCommands.matches("/tx ").isEmpty)
        #expect(CLISessionCommands.matches("hi").isEmpty)
        #expect(CLISessionCommands.matches("/zzz").isEmpty)
    }
}
