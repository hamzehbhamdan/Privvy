// Turns the words typed after `finances` into one CLIInvocation, or a usage error that names what is wrong.
import Foundation

public enum CLICommand: Equatable, Sendable {
    case summary, accounts, tx, spending, budget, bills, networth, cashflow, investments, status
    case unlock, lock, ask, chat, settings, settingsSet, install
    case help(topic: String?)
    case version

    /// The word typed for it; `settings set` is shown under `settings`.
    public var name: String {
        switch self {
        case .summary: "summary"
        case .accounts: "accounts"
        case .tx: "tx"
        case .spending: "spending"
        case .budget: "budget"
        case .bills: "bills"
        case .networth: "networth"
        case .cashflow: "cashflow"
        case .investments: "investments"
        case .status: "status"
        case .unlock: "unlock"
        case .lock: "lock"
        case .ask: "ask"
        case .chat: "chat"
        case .settings, .settingsSet: "settings"
        case .install: "install"
        case .help: "help"
        case .version: "version"
        }
    }

    /// Every command typed as a word, in the order help lists them.
    static let named: [(name: String, command: CLICommand)] = [
        ("summary", .summary), ("accounts", .accounts), ("tx", .tx), ("spending", .spending), ("budget", .budget),
        ("bills", .bills), ("networth", .networth), ("cashflow", .cashflow), ("investments", .investments),
        ("status", .status), ("unlock", .unlock), ("lock", .lock), ("ask", .ask), ("chat", .chat),
        ("settings", .settings), ("install", .install), ("help", .help(topic: nil)), ("version", .version),
    ]
}

public enum CLIOutput: Equatable, Sendable {
    case table, json, csv
}

public struct CLIInvocation: Equatable, Sendable {
    public var command: CLICommand
    public var args: CLIArgs
    public var output: CLIOutput
    public var testProfile: Bool
    /// The folder given to `--save`. It stays with the tool and never goes to the app.
    public var saveDir: String?
    public var installTo: String?
    /// `--no-color`: tables in plain text even on a colour terminal.
    public var noColor: Bool
    /// `--look inline|full`: the look to open the session in, this time only.
    public var look: CLILook?
    /// Whether nothing but session-level options were given: no command, and neither `--json` nor `--csv`.
    /// This is where a terminal opens the interactive session.
    public var isBare: Bool

    public init(command: CLICommand, args: CLIArgs = CLIArgs(), output: CLIOutput = .table, testProfile: Bool = false,
                saveDir: String? = nil, installTo: String? = nil, noColor: Bool = false, look: CLILook? = nil,
                isBare: Bool = false) {
        self.command = command; self.args = args; self.output = output; self.testProfile = testProfile
        self.saveDir = saveDir; self.installTo = installTo; self.noColor = noColor; self.look = look
        self.isBare = isBare
    }
}

public struct CLIUsageError: Error, Equatable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

public enum CLIArgumentParser {
    /// The commands whose answers can be printed as CSV.
    static let csvCommands = ["accounts", "tx", "spending", "cashflow"]
    static let historyValues = ["1m", "3m", "6m", "1y", "all"]

    private enum Kind { case flag, value }

    private static let globalFlags: [String: Kind] = ["--json": .flag, "--csv": .flag, "--test-profile": .flag,
                                                      "--no-color": .flag, "--look": .value]

    /// The options each command takes, besides the global ones.
    private static func options(for name: String) -> [String: Kind] {
        switch name {
        case "tx":
            return ["-n": .value, "--all": .flag, "--category": .value, "--merchant": .value, "--account": .value,
                    "--min": .value, "--max": .value, "--search": .value, "--month": .value, "--from": .value,
                    "--to": .value]
        case "spending": return ["--by": .value, "--month": .value]
        case "budget": return ["--month": .value]
        case "networth", "investments": return ["--history": .value]
        case "cashflow": return ["--months": .value]
        case "accounts": return ["--all": .flag]
        case "ask", "chat": return ["--engine": .value, "--save": .value]
        case "install": return ["--to": .value]
        default: return [:]
        }
    }

    /// `argv` is what follows the program name.
    /// Whether `--json` was given, read from the words before any `--`: for printing a usage error the way the rest of
    /// the output would have been, when the words didn't parse.
    public static func wantsJSON(_ argv: [String]) -> Bool {
        (argv.firstIndex(of: "--").map { Array(argv[..<$0]) } ?? argv).contains("--json")
    }

    /// `argv` is what follows the program name. `testProfile`: whether this build of the tool has `--test-profile`.
    /// Only a development build does, as only a Debug app has the test profile; anywhere else the flag is a usage error.
    public static func parse(_ argv: [String], testProfile allowsTestProfile: Bool = true) throws(CLIUsageError)
        -> CLIInvocation {
        // Words after a lone `--` are plain words, even if they start with a dash.
        let scanned = argv.firstIndex(of: "--").map { Array(argv[..<$0]) } ?? argv
        if !allowsTestProfile, scanned.contains("--test-profile") {
            throw CLIUsageError("`--test-profile` works only in a development build of finances.")
        }
        let wantsHelp = scanned.contains("-h") || scanned.contains("--help")
        let wantsVersion = scanned.contains("--version")

        // The word after `--look` is its value, not a command.
        func firstWord(_ words: [String]) -> String? {
            var skip = false
            for word in words {
                if skip { skip = false; continue }
                if word == "--look" { skip = true; continue }
                if !word.hasPrefix("-") { return word }
            }
            return nil
        }
        var commandName: String?
        if let first = firstWord(scanned) { commandName = first }
        else if let first = firstWord(argv) { commandName = first }

        var command: CLICommand?
        if let commandName {
            guard let found = CLICommand.named.first(where: { $0.name == commandName }) else {
                throw CLIUsageError(unknown: "command", commandName, candidates: CLICommand.named.map(\.name))
            }
            command = found.command
        }
        if wantsHelp {
            return CLIInvocation(command: .help(topic: command?.name), testProfile: scanned.contains("--test-profile"))
        }
        if wantsVersion { return CLIInvocation(command: .version) }

        let name = command?.name ?? "summary"
        let allowed = options(for: name).merging(globalFlags) { a, _ in a }
        var seen = Set<String>()
        var flags = Set<String>()
        var values: [String: String] = [:]
        var positionals: [String] = []
        var sawCommand = false

        var i = 0
        var literal = false
        while i < argv.count {
            let token = argv[i]
            i += 1
            if !literal, token == "--" { literal = true; continue }
            if !literal, token.hasPrefix("-"), token.count > 1 {
                guard let kind = allowed[token] else {
                    let list = Array(allowed.keys).sorted()
                    var message = commandName == nil ? "Unknown option `\(token)`." : "Unknown option `\(token)` for `\(name)`."
                    if let near = closest(token, in: list) { message += " Did you mean `\(near)`?" }
                    throw CLIUsageError(message)
                }
                guard seen.insert(token).inserted else { throw CLIUsageError("`\(token)` was given twice.") }
                switch kind {
                case .flag: flags.insert(token)
                case .value:
                    guard i < argv.count, !argv[i].hasPrefix("--") else {
                        throw CLIUsageError("`\(token)` needs a value.")
                    }
                    values[token] = argv[i]
                    i += 1
                }
            } else if !literal, !sawCommand, token == commandName {
                sawCommand = true
            } else {
                positionals.append(token)
            }
        }

        if flags.contains("--json"), flags.contains("--csv") {
            throw CLIUsageError("Choose `--json` or `--csv`, not both.")
        }
        if flags.contains("--csv"), !csvCommands.contains(name) {
            throw CLIUsageError("`--csv` works only with accounts, tx, spending and cashflow.")
        }
        let output: CLIOutput = flags.contains("--json") ? .json : flags.contains("--csv") ? .csv : .table

        var look: CLILook?
        if let v = values["--look"] {
            guard let chosen = CLILook(rawValue: v) else { throw CLIUsageError("`--look` takes inline or full.") }
            guard command == nil else { throw CLIUsageError("`--look` only applies to finances on its own.") }
            look = chosen
        }

        var inv = CLIInvocation(command: command ?? .summary, output: output, testProfile: flags.contains("--test-profile"),
                                noColor: flags.contains("--no-color"), look: look,
                                isBare: command == nil && output == .table)
        var args = CLIArgs()
        try fill(&args, name: name, flags: flags, values: values)

        switch command ?? .summary {
        case .ask:
            let question = positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else {
                throw CLIUsageError("`ask` needs a question, like: finances ask \"how much did I spend on food?\"")
            }
            args.question = question
        case .settings:
            if let word = positionals.first {
                guard word == "set" else {
                    throw CLIUsageError(unknown: "settings command", word, candidates: ["set"])
                }
                guard positionals.count == 3 else {
                    throw CLIUsageError("`settings set` needs exactly KEY VALUE, like: finances settings set cli.save-questions on")
                }
                inv.command = .settingsSet
                args.key = positionals[1]
                args.value = positionals[2]
            }
        case .help:
            guard positionals.count <= 1 else { throw CLIUsageError("`help` takes one topic at most.") }
            if let topic = positionals.first {
                guard helpTopics.contains(topic) else {
                    throw CLIUsageError(unknown: "help topic", topic, candidates: helpTopics)
                }
                inv.command = .help(topic: topic)
            }
        default:
            if let extra = positionals.first {
                throw CLIUsageError("Unexpected argument `\(extra)` for `\(name)`.")
            }
        }

        inv.args = args
        inv.saveDir = values["--save"]
        inv.installTo = name == "install" ? values["--to"] : nil
        return inv
    }

    /// Every help topic: each command, and the three extra pages.
    static var helpTopics: [String] { CLICommand.named.map(\.name) + ["privacy", "exit-codes", "json"] }

    private static func fill(_ args: inout CLIArgs, name: String, flags: Set<String>,
                             values: [String: String]) throws(CLIUsageError) {
        if flags.contains("--all") { args.all = true }
        if let v = values["-n"] {
            guard let n = Int(v), n >= 1 else {
                throw CLIUsageError("`-n` needs a whole number of 1 or more, not `\(v)`.")
            }
            args.limit = n
        }
        args.category = values["--category"]
        args.merchant = values["--merchant"]
        args.account = values["--account"]
        args.search = values["--search"]
        args.minCents = try dollars(values["--min"], flag: "--min")
        args.maxCents = try dollars(values["--max"], flag: "--max")
        if let v = values["--month"] {
            guard isDay(v, month: true) else {
                throw CLIUsageError("`--month` needs a month as yyyy-MM, like 2026-11, not `\(v)`.")
            }
            args.month = v
        }
        // `--to` is also `install --to DIR`, so days are read only for `tx`.
        for flag in name == "tx" ? ["--from", "--to"] : [] {
            guard let v = values[flag] else { continue }
            guard isDay(v, month: false) else {
                throw CLIUsageError("`\(flag)` needs a day as yyyy-MM-dd, like 2026-11-30, not `\(v)`.")
            }
            if flag == "--from" { args.from = v } else { args.to = v }
        }
        if let v = values["--by"] {
            guard ["category", "merchant"].contains(v) else {
                throw CLIUsageError("`--by` must be category or merchant, not `\(v)`.")
            }
            args.by = v
        }
        if let v = values["--history"] {
            guard historyValues.contains(v) else {
                throw CLIUsageError("`--history` must be one of 1m, 3m, 6m, 1y or all, not `\(v)`.")
            }
            args.history = v
        }
        if let v = values["--months"] {
            guard let n = Int(v), (1...240).contains(n) else {
                throw CLIUsageError("`--months` needs a whole number from 1 to 240, not `\(v)`.")
            }
            args.months = n
        }
        if let v = values["--engine"] {
            guard ["apple", "ollama"].contains(v) else {
                throw CLIUsageError("`--engine` must be apple or ollama, not `\(v)`.")
            }
            args.engine = v
        }
        // `--save DIR` asks the app for the export files; the folder itself stays here.
        if values["--save"] != nil { args.wantFiles = true }
    }

    private static func dollars(_ text: String?, flag: String) throws(CLIUsageError) -> Int64? {
        guard let text else { return nil }
        guard let cents = MoneyFormat.parse(text) else {
            throw CLIUsageError("`\(flag)` needs an amount in dollars, like 12.50, not `\(text)`.")
        }
        return cents
    }

    /// Shape only: `yyyy-MM` or `yyyy-MM-dd`. The app checks that the day exists.
    private static func isDay(_ text: String, month: Bool) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        let sizes = month ? [4, 2] : [4, 2, 2]
        guard parts.count == sizes.count else { return false }
        return zip(parts, sizes).allSatisfy { $0.count == $1 && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    // MARK: Suggestions

    /// The candidate nearest to `word`, when it is within two edits (and not a wholesale rewrite).
    static func closest(_ word: String, in candidates: [String]) -> String? {
        var best: (String, Int)?
        for candidate in candidates {
            let d = editDistance(Array(word), Array(candidate))
            if d <= 2, d < candidate.count, best == nil || d < best!.1 { best = (candidate, d) }
        }
        return best?.0
    }

    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let saved = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = saved
            }
        }
        return row[b.count]
    }
}

private extension CLIUsageError {
    init(unknown what: String, _ word: String, candidates: [String]) {
        var message = "Unknown \(what) `\(word)`."
        if let near = CLIArgumentParser.closest(word, in: candidates) { message += " Did you mean `\(near)`?" }
        self.init(message)
    }
}
