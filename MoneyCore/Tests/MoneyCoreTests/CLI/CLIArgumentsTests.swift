// The finances command line: every command and flag parses, and bad input says what is wrong.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI arguments")
struct CLIArgumentsTests {
    private func parse(_ argv: String...) throws -> CLIInvocation {
        try CLIArgumentParser.parse(argv)
    }

    private func usageMessage(_ argv: String...) -> String? {
        do { _ = try CLIArgumentParser.parse(argv); return nil } catch { return error.message }
    }

    @Test func noArgsIsSummary() throws {
        let inv = try CLIArgumentParser.parse([])
        #expect(inv.command == .summary)
        #expect(inv.args == CLIArgs())
        #expect(inv.output == .table)
        #expect(!inv.testProfile)
        #expect(inv.installTo == nil)
    }

    @Test func onlyGlobalFlagsStillSummary() throws {
        let inv = try parse("--json", "--test-profile")
        #expect(inv.command == .summary)
        #expect(inv.output == .json)
        #expect(inv.testProfile)
    }

    static let commands: [(argv: [String], command: CLICommand)] = [
        (["summary"], .summary), (["accounts"], .accounts), (["tx"], .tx), (["spending"], .spending),
        (["budget"], .budget), (["bills"], .bills), (["networth"], .networth), (["cashflow"], .cashflow),
        (["investments"], .investments), (["status"], .status), (["unlock"], .unlock), (["lock"], .lock),
        (["ask", "how much?"], .ask), (["chat"], .chat), (["settings"], .settings),
        (["settings", "set", "cli.unlock-for", "24h"], .settingsSet), (["install"], .install),
        (["help"], .help(topic: nil)), (["help", "tx"], .help(topic: "tx")),
        (["help", "privacy"], .help(topic: "privacy")), (["help", "exit-codes"], .help(topic: "exit-codes")),
        (["help", "json"], .help(topic: "json")), (["version"], .version),
    ]

    @Test(arguments: commands)
    func everyCommandParses(_ item: (argv: [String], command: CLICommand)) throws {
        #expect(try CLIArgumentParser.parse(item.argv).command == item.command)
    }

    @Test func globalFlagsAnywhere() throws {
        for argv in [["--json", "tx", "--test-profile"], ["tx", "--json", "--test-profile"],
                     ["--test-profile", "--json", "tx"], ["tx", "-n", "5", "--test-profile", "--json"]] {
            let inv = try CLIArgumentParser.parse(argv)
            #expect(inv.command == .tx)
            #expect(inv.output == .json)
            #expect(inv.testProfile)
        }
        #expect(try parse("--csv", "accounts").output == .csv)
    }

    @Test func helpFlagEverywhere() throws {
        #expect(try parse("-h").command == .help(topic: nil))
        #expect(try parse("--help").command == .help(topic: nil))
        for name in ["summary", "accounts", "tx", "spending", "budget", "bills", "networth", "cashflow",
                     "investments", "status", "unlock", "lock", "ask", "chat", "settings", "install"] {
            #expect(try parse(name, "-h").command == .help(topic: name))
            #expect(try parse(name, "--help").command == .help(topic: name))
            #expect(try parse("--json", name, "--bogus", "--help").command == .help(topic: name))
        }
        #expect(try parse("settings", "set", "-h").command == .help(topic: "settings"))
        #expect(try parse("help", "--help").command == .help(topic: "help"))
    }

    @Test func versionFlag() throws {
        #expect(try parse("--version").command == .version)
    }

    @Test func txFlags() throws {
        let inv = try parse("tx", "-n", "25", "--category", "Food & Drink", "--merchant", "Trader Joe's",
                            "--account", "Checking", "--min", "12.50", "--max", "$1,000", "--search", "coffee beans",
                            "--month", "2026-11", "--from", "2026-11-01", "--to", "2026-11-30")
        #expect(inv.args.limit == 25)
        #expect(inv.args.category == "Food & Drink")
        #expect(inv.args.merchant == "Trader Joe's")
        #expect(inv.args.account == "Checking")
        #expect(inv.args.minCents == 1250)
        #expect(inv.args.maxCents == 100_000)
        #expect(inv.args.search == "coffee beans")
        #expect(inv.args.month == "2026-11")
        #expect(inv.args.from == "2026-11-01")
        #expect(inv.args.to == "2026-11-30")
        #expect(inv.installTo == nil)
        #expect(inv.args.all == nil)
        #expect(try parse("tx", "--all").args.all == true)
        #expect(try parse("tx", "--min", "-5").args.minCents == -500)
    }

    @Test func otherCommandFlags() throws {
        #expect(try parse("spending", "--by", "merchant", "--month", "2026-10").args.by == "merchant")
        #expect(try parse("budget", "--month", "2026-10").args.month == "2026-10")
        #expect(try parse("networth", "--history", "6m").args.history == "6m")
        #expect(try parse("investments", "--history", "all").args.history == "all")
        #expect(try parse("cashflow", "--months", "12").args.months == 12)
        #expect(try parse("accounts", "--all").args.all == true)
        let install = try parse("install", "--to", "/tmp/bin dir")
        #expect(install.installTo == "/tmp/bin dir")
        #expect(install.args == CLIArgs())
        #expect(install.args.to == nil)
    }

    @Test func askJoinsWords() throws {
        let a = try parse("ask", "how", "much", "did", "I", "spend")
        #expect(a.args.question == "how much did I spend")
        #expect(try parse("ask", "how much did I spend").args.question == "how much did I spend")
        let engine = try parse("ask", "food?", "--engine", "ollama")
        #expect(engine.args.question == "food?")
        #expect(engine.args.engine == "ollama")
        #expect(try parse("ask", "q").args.wantFiles == nil)
        #expect(try parse("ask", "--", "-5", "dollars").args.question == "-5 dollars")
    }

    /// `--save` is gone: answers carry no files. It is a usage error on ask and chat, with or without a folder, and
    /// only after a lone `--` is it a word of the question.
    @Test func saveIsRefusedOnAskAndChat() throws {
        let line = "Ask answers don't offer files any more, so --save was removed."
        for argv in [["ask", "--save", "/tmp/out", "food?"], ["ask", "food?", "--save", "/tmp/out"], ["ask", "--save"],
                     ["chat", "--save", "/tmp/x"], ["chat", "--save"], ["ask", "--save", "/tmp/out", "food?", "--engine", "ollama"]] {
            #expect(usageMessage(argv) == line, "\(argv)")
        }
        let asked = try parse("ask", "--", "--save")
        #expect(asked.args.question == "--save")
        #expect(asked.args.wantFiles == nil)
        #expect(try parse("ask", "how", "--", "--save", "x").args.question == "how --save x")
        // Not an ask or chat: it's an option that command doesn't have.
        #expect(usageMessage("tx", "--save", "/tmp")?.contains("Unknown option `--save` for `tx`") == true)
    }

    @Test func csvOnlyForListCommands() throws {
        for name in ["accounts", "tx", "spending", "cashflow"] {
            #expect(try parse(name, "--csv").output == .csv)
        }
        for name in ["summary", "budget", "bills", "networth", "investments", "status", "unlock", "lock",
                     "settings", "install"] {
            let message = usageMessage(name, "--csv")
            #expect(message?.contains("--csv") == true)
            #expect(message?.contains("accounts, tx, spending and cashflow") == true)
        }
        #expect(usageMessage("ask", "q", "--csv") != nil)
        #expect(usageMessage("--csv") != nil)
        #expect(usageMessage("--json", "--csv", "tx")?.contains("--json") == true)
    }

    @Test func unknownCommandSuggests() {
        #expect(usageMessage("acounts") == "Unknown command `acounts`. Did you mean `accounts`?")
        #expect(usageMessage("zzzzzzzz") == "Unknown command `zzzzzzzz`.")
        #expect(usageMessage("help", "acounts") == "Unknown help topic `acounts`. Did you mean `accounts`?")
    }

    @Test func unknownFlagNamesItAndSuggests() {
        #expect(usageMessage("tx", "--merchnt", "x") == "Unknown option `--merchnt` for `tx`. Did you mean `--merchant`?")
        #expect(usageMessage("tx", "--bogus")?.contains("`--bogus`") == true)
        #expect(usageMessage("tx", "--by", "category")?.contains("`--by`") == true)
        #expect(usageMessage("tx", "extra")?.contains("`extra`") == true)
        #expect(usageMessage("tx", "-x")?.contains("`-x`") == true)
    }

    @Test func missingValueErrors() {
        for argv in [["tx", "-n"], ["tx", "--category"], ["tx", "--min"], ["spending", "--by"], ["cashflow", "--months"],
                     ["install", "--to"], ["ask", "--engine"], ["tx", "--category", "--json"]] {
            #expect(usageMessage(argv)?.contains("needs a value") == true, "\(argv)")
        }
    }

    private func usageMessage(_ argv: [String]) -> String? {
        do { _ = try CLIArgumentParser.parse(argv); return nil } catch { return error.message }
    }

    @Test func badValuesNameTheFlag() {
        #expect(usageMessage("tx", "-n", "0")?.contains("-n") == true)
        #expect(usageMessage("tx", "-n", "abc")?.contains("`abc`") == true)
        #expect(usageMessage("tx", "-n", "-3") != nil)
        #expect(usageMessage("tx", "--min", "lots")?.contains("--min") == true)
        #expect(usageMessage("tx", "--month", "2026-1")?.contains("yyyy-MM") == true)
        #expect(usageMessage("tx", "--from", "11/01/2026")?.contains("yyyy-MM-dd") == true)
        #expect(usageMessage("tx", "--to", "2026-11")?.contains("yyyy-MM-dd") == true)
        #expect(usageMessage("cashflow", "--months", "0")?.contains("--months") == true)
        #expect(usageMessage("cashflow", "--months", "241")?.contains("--months") == true)
        #expect(usageMessage("spending", "--by", "account")?.contains("category or merchant") == true)
        #expect(usageMessage("networth", "--history", "12m")?.contains("1m, 3m, 6m, 1y or all") == true)
        #expect(usageMessage("tx", "-n", "5", "-n", "6")?.contains("twice") == true)
        #expect(usageMessage("tx", "--json", "--json")?.contains("twice") == true)
    }

    @Test func askNeedsQuestion() {
        #expect(usageMessage("ask")?.contains("question") == true)
        #expect(usageMessage("ask", "  ", "")?.contains("question") == true)
        #expect(usageMessage("ask", "--engine", "apple")?.contains("question") == true)
    }

    @Test func settingsSetNeedsKeyAndValue() throws {
        #expect(usageMessage("settings", "set")?.contains("KEY VALUE") == true)
        #expect(usageMessage("settings", "set", "cli.access")?.contains("KEY VALUE") == true)
        #expect(usageMessage("settings", "set", "a", "b", "c")?.contains("KEY VALUE") == true)
        #expect(usageMessage("settings", "get")?.contains("`get`") == true)
        let inv = try parse("settings", "set", "app.lock-after", "15m")
        #expect(inv.command == .settingsSet)
        #expect(inv.args.key == "app.lock-after")
        #expect(inv.args.value == "15m")
    }

    @Test func engineValuesChecked() throws {
        #expect(try parse("ask", "q", "--engine", "apple").args.engine == "apple")
        #expect(try parse("chat", "--engine", "ollama").args.engine == "ollama")
        #expect(usageMessage("ask", "q", "--engine", "gpt")?.contains("apple or ollama") == true)
        #expect(usageMessage("tx", "--engine", "apple") != nil)
    }

    @Test func helpTopicsAreChecked() {
        #expect(usageMessage("help", "tx", "extra") != nil)
    }

    @Test func helpTextCoversEveryTopic() {
        let overview = CLIHelp.text(for: nil)
        for (name, command) in CLICommand.named {
            #expect(overview.contains(name), "\(name)")
            #expect(!CLIHelp.text(for: command).isEmpty)
            #expect(CLIHelp.text(topic: name).contains("finances"), "\(name)")
        }
        #expect(CLIHelp.text(topic: "privacy").contains("Terminal scrollback and your shell history"))
        #expect(CLIHelp.text(topic: "privacy").contains("any program or AI agent running as you"))
        for code in 0...7 { #expect(CLIHelp.text(topic: "exit-codes").contains("  \(code)  ")) }
        let json = CLIHelp.text(topic: "json")
        #expect(json.contains("\"schema\":1") && json.contains("\"type\"") && json.contains("Cents"))
        #expect(json.contains("missing"))
        #expect(json.contains("In transactions, amountCents is negative for money out and positive for money in."))
        #expect(json.contains("count") && json.contains("matched"))
        #expect(CLIHelp.text(for: .settingsSet) == CLIHelp.text(for: .settings))
        #expect(CLIHelp.text(topic: "tx").contains("--min"))
        #expect(CLIHelp.versionLine == "finances \(CLIHelp.version)\n")
    }

    /// The chat help says what really ends a chat, and how to ask about words that start with a dash.
    @Test func chatHelpSaysHowItEnds() {
        let chat = CLIHelp.text(topic: "chat")
        #expect(chat.contains("`exit`, `quit` or the end of input ends it; empty lines are skipped."))
        #expect(!chat.contains("An empty line"))
        #expect(chat.contains("no `--` is needed"))
        #expect(CLIHelp.text(topic: "ask").contains("finances ask -- "))
    }

    /// Bare `finances` at a terminal opens the session (with `/help` for its commands and keys); in a pipe or a
    /// script it shows the summary. `--look` is the session's own option, not one for every command.
    @Test func overviewDescribesTheSession() {
        let overview = CLIHelp.text(topic: nil)
        #expect(overview.contains("\nWith no command at a terminal, finances opens a session: ask questions, open the tables with\n"
            + "/ commands and change settings. Type /help in it for its commands and keys.\n"
            + "With no command in a pipe or a script, finances shows the summary.\n"))
        #expect(!overview.contains("With no command, finances shows the summary."))
        #expect(overview.contains("\nOptions for the session:\n  --look inline|full  "))
        let everyCommand = overview.components(separatedBy: "Options for every command:")[1]
            .components(separatedBy: "\n\n")[0]
        #expect(!everyCommand.contains("--look"))
    }

    /// The unlock lengths and Off, where help talks about unlocking.
    @Test func helpKnowsTheUnlockLengthsAndOff() {
        let settings = CLIHelp.text(topic: "settings")
        #expect(settings.contains("With cli.unlock-for off, reading and asking need no Touch ID; a change still does."))
        #expect(CLIHelp.text(topic: "unlock").contains("With it Off, there's nothing to unlock."))
        #expect(CLIHelp.text(topic: "lock").contains("With CLI unlock lasts Off"))
        let privacy = CLIHelp.text(topic: "privacy")
        #expect(privacy.contains("With `cli.unlock-for` off"))
        #expect(privacy.contains("kept in memory only"))
    }

    /// A development build of the tool has `--test-profile`; any other build refuses it as a usage error and leaves it
    /// out of help.
    @Test func testProfileOnlyWhereItExists() throws {
        #expect(try CLIArgumentParser.parse(["tx", "--test-profile"], testProfile: true).testProfile)
        for argv in [["tx", "--test-profile"], ["--test-profile"], ["--json", "--test-profile", "status"],
                     ["--test-profile", "-h"], ["help", "--test-profile"]] {
            do {
                _ = try CLIArgumentParser.parse(argv, testProfile: false)
                Issue.record("\(argv) should be refused")
            } catch {
                #expect(error.message.contains("--test-profile"), "\(argv)")
            }
        }
        #expect(try !CLIArgumentParser.parse(["tx"], testProfile: false).testProfile)
        // After `--` it's just a word.
        #expect(try CLIArgumentParser.parse(["ask", "--", "what", "is", "--test-profile"], testProfile: false).args.question
            == "what is --test-profile")

        let topics = [nil] + CLIArgumentParser.helpTopics
        for topic in topics {
            #expect(!CLIHelp.text(topic: topic, testProfile: false).contains("test-profile"), "\(topic ?? "overview")")
        }
        #expect(CLIHelp.text(topic: nil, testProfile: true).contains("--test-profile"))
        #expect(CLIHelp.text(topic: "tx", testProfile: true).contains("--test-profile"))
        #expect(CLIHelp.text(topic: "tx", testProfile: false).contains("Options for every command: --json, --no-color, -h/--help."))
    }

    /// A usage error still honours `--json`: it's read from the words before any `--`, even when the rest didn't parse.
    @Test func usageErrorsKnowAboutJSON() {
        #expect(CLIArgumentParser.wantsJSON(["tx", "--bogus", "--json"]))
        #expect(CLIArgumentParser.wantsJSON(["--json", "frobnicate"]))
        #expect(!CLIArgumentParser.wantsJSON(["tx", "--bogus"]))
        #expect(!CLIArgumentParser.wantsJSON(["ask", "--", "--json"]))
        #expect(!CLIArgumentParser.wantsJSON(["--csv", "tx"]))
    }

    /// `--no-color` goes with any command, before or after it, like the other global flags.
    @Test func noColorFlag() throws {
        #expect(try parse("tx", "--no-color").noColor)
        #expect(try parse("--no-color", "budget").noColor)
        #expect(try parse("--no-color").noColor)
        #expect(try !parse("tx").noColor)
    }

    @Test func bareAndLook() throws {
        #expect(try CLIArgumentParser.parse([]).isBare)
        let full = try CLIArgumentParser.parse(["--look", "full"])
        #expect(full.isBare)
        #expect(full.look == .full)
        #expect(try CLIArgumentParser.parse(["--look", "inline"]).look == .inline)
        #expect(try CLIArgumentParser.parse(["--test-profile", "--no-color"]).isBare)
        #expect(try CLIArgumentParser.parse([]).look == nil)
        #expect(try !CLIArgumentParser.parse(["summary"]).isBare)
        #expect(try !CLIArgumentParser.parse(["--json"]).isBare)
        // `--csv` alone is a usage error (the summary has no CSV), so it never reaches isBare.
        #expect(try !CLIArgumentParser.parse(["accounts", "--csv"]).isBare)
    }

    @Test func lookErrors() {
        #expect(throws: CLIUsageError("`--look` takes inline or full.")) { try CLIArgumentParser.parse(["--look", "wide"]) }
        #expect(throws: CLIUsageError("`--look` only applies to finances on its own.")) {
            try CLIArgumentParser.parse(["summary", "--look", "full"])
        }
        #expect(throws: CLIUsageError("`--look` needs a value.")) { try CLIArgumentParser.parse(["--look"]) }
    }
}
