// The text `finances help` prints: an overview, one page per command, and pages on privacy, exit codes and JSON.
import Foundation

public enum CLIHelp {
    /// The tool's version, in one place; `finances version` prints it.
    public static let version = "1.0"

    public static var versionLine: String { "finances \(version)\n" }

    /// Help for one command, or the overview for nil. `testProfile`: whether this build of the tool has
    /// `--test-profile` (only a development build does); help leaves it out otherwise.
    public static func text(for command: CLICommand?, testProfile: Bool = true) -> String {
        guard let command else { return overview(testProfile: testProfile) }
        if case .help = command { return page("help", testProfile: testProfile)! }
        return text(topic: command.name, testProfile: testProfile)
    }

    /// Help for a topic: a command name, `privacy`, `exit-codes` or `json`. Anything else gets the overview.
    public static func text(topic: String?, testProfile: Bool = true) -> String {
        guard let topic, let page = page(topic, testProfile: testProfile) else { return overview(testProfile: testProfile) }
        return page
    }

    /// A command's page as written, without the options every command takes: the session shows it its own way.
    static func body(_ name: String) -> String? {
        pages[name]
    }

    /// A page; a command's page ends with the options every command takes.
    private static func page(_ name: String, testProfile: Bool) -> String? {
        guard let body = pages[name] else { return nil }
        if ["privacy", "exit-codes", "json"].contains(name) { return body }
        let global = testProfile ? "--json, --no-color, --test-profile, -h/--help" : "--json, --no-color, -h/--help"
        return body + "\n\nOptions for every command: \(global). See `finances help`."
    }

    static func overview(testProfile: Bool) -> String {
        testProfile ? overviewText : overviewText.replacingOccurrences(of: testProfileLine + "\n", with: "")
    }

    private static let testProfileLine = "  --test-profile  Talk to the test copy of Finances and its synthetic data"

    private static let overviewText = """
    finances \(version): ask the Finances app on this Mac about your money.

    Usage: finances [command] [options]
    With no command at a terminal, finances opens a session: ask questions, open the tables with
    / commands and change settings. Type /help in it for its commands and keys.
    With no command in a pipe or a script, finances shows the summary.

    Commands:
      summary      Net worth, this month against budget, what's due soon
      accounts     Accounts and balances
      tx           Transactions, newest first
      spending     Spending by category or merchant, against last month
      budget       Each budget line: spent, left, and pace
      bills        Recurring bills and subscriptions
      networth     Net worth now, and over time
      cashflow     Income, spending and net by month
      investments  Holdings and returns
      status       Lock state, sync state and settings at a glance
      unlock       Unlock the command line with Touch ID
      lock         Lock the command line again
      ask          Ask a question in plain words
      chat         Ask follow-up questions, one after another
      settings     Show settings, or change one with `settings set KEY VALUE`
      install      Put `finances` on your PATH
      help         Show this text, or help on one command or topic
      version      Show the version

    Options for every command:
      --json          Print JSON (one line; see `finances help json`)
      --csv           Print CSV (accounts, tx, spending and cashflow only)
      --no-color      Print tables without colour (so does setting NO_COLOR)
      --test-profile  Talk to the test copy of Finances and its synthetic data
      -h, --help      Show help for the command
      --version       Show the version

    Options for the session:
      --look inline|full  Open it Inline or Full screen this time, without saving (/look switches and saves)

    More help:
      finances help <command>
      finances help privacy      What stays on your Mac, and what doesn't
      finances help exit-codes   What the exit status means
      finances help json         The shape of --json output
    """

    static let exitCodes = """
    Exit codes

      0  OK
      1  Some other error
      2  Usage error: a command, option or value wasn't understood
      3  Locked: run `finances unlock` and touch the sensor
      4  Not allowed: command-line access is off, or a change needs Touch ID
      5  Finances is unavailable: not running, or not answering
      6  Finances was updated while open: quit and reopen it
      7  Busy: a Touch ID prompt is already showing on your Mac

    With --json, an error is printed to standard output as
    {"error":{"code":3,"kind":"locked","message":"..."},"schema":1}.
    Without --json, errors go to standard error.
    """

    static let json = """
    JSON output

    --json prints one object on one line, with its keys in sorted order, and a newline at the end.
    Every object carries "schema":1 and a "type" naming what it is (for example "transactions").
    Money is whole cents as an integer, in fields whose names end in Cents.
    In transactions, amountCents is negative for money out and positive for money in.
    In tx, "count" is the rows returned and "matched" is every match; the totals cover every match.
    Days are yyyy-MM-dd; times are ISO 8601.
    Values are codes, the same in every version: "onTrack", "icloud", "24h", "apple", "ollama:<model>".
    Tables show the same values in words ("On track", "iCloud", "24 hours", "Apple Intelligence"),
    with days and times on your Mac's clock, so read --json, not a table, from a program.
    A key that is missing means "no value". Fields without a value are left out, never written as null.
    Errors have the shape {"error":{"code":N,"kind":"...","message":"..."},"schema":1}.
    """

    static let privacy = """
    Privacy

    finances asks the Finances app on this Mac. It reads nothing itself, and it connects to nothing but the app.
    Still, what it prints doesn't stay in the app:
      - Terminal scrollback and your shell history keep what's shown and what you typed, including questions.
      - Ask exports saved with --save are plain files. They aren't encrypted.
      - While the command line is unlocked, any program or AI agent running as you can use `finances`.
        Run `finances lock` when you're done, or let it lock itself.
        With `cli.unlock-for` off it never locks: while command-line access is on, anything you run can read
        your finances through `finances` without Touch ID.
      - In a session, the lines you typed (for ↑ and ↓) are kept in memory only, and gone when it ends.
        The look you chose is saved in a one-word file beside the socket.
    """

    private static let pages: [String: String] = {
        let pages: [String: String] = [
            "privacy": privacy, "exit-codes": exitCodes, "json": json,
            "summary": """
            Usage: finances [summary] [options]

            Net worth, this month's spending against budget, and what's due in the next 7 days.
            """,
            "accounts": """
            Usage: finances accounts [options]

            Accounts with balances. Account numbers show as the last 4 digits only.

            Options:
              --all   Include hidden accounts
              --csv   Print CSV
            """,
            "tx": """
            Usage: finances tx [options]

            Transactions, newest first. Totals cover every match, not just the rows shown.

            Options:
              -n N             Show up to N rows (a whole number, 1 or more)
              --all            Show every match
              --category X     Only this category
              --merchant X     Only this merchant
              --account X      Only this account
              --min AMOUNT     Only amounts of at least this many dollars
              --max AMOUNT     Only amounts of at most this many dollars
              --search WORDS   Only matches for these words
              --month yyyy-MM  Only this month
              --from yyyy-MM-dd, --to yyyy-MM-dd   Only this range of days
              --csv            Print CSV
            """,
            "spending": """
            Usage: finances spending [options]

            Totals by category or merchant, with the month before for comparison.

            Options:
              --by category|merchant   What to group by (default: category)
              --month yyyy-MM          Which month (default: this month)
              --csv                    Print CSV
            """,
            "budget": """
            Usage: finances budget [options]

            Each budget line: spent, left, and pace, with what's free to spend.

            Options:
              --month yyyy-MM   Which month (default: this month)
            """,
            "bills": """
            Usage: finances bills

            Recurring bills and subscriptions, with the next expected day and typical amount.
            """,
            "networth": """
            Usage: finances networth [options]

            Net worth now, grouped as on Home: checking, savings, investments, other assets and what you owe.
            In --json, cashCents is other assets (manual assets and accounts of kind other), checkingCents is bank
            accounts other than savings, and owedCents is cards and loans.

            Options:
              --history 1m|3m|6m|1y|all   Also show how it changed over that time
            """,
            "cashflow": """
            Usage: finances cashflow [options]

            Income, spending and net, by month.

            Options:
              --months N   How many months, 1 to 240
              --csv        Print CSV
            """,
            "investments": """
            Usage: finances investments [options]

            Holdings and returns from the data already in Finances. Nothing is fetched.

            Options:
              --history 1m|3m|6m|1y|all   Also show the return over that time
            """,
            "status": """
            Usage: finances status

            Whether the command line is locked, the settings in effect, and the last sync with your iPhone.
            """,
            "unlock": """
            Usage: finances unlock

            Unlocks the command line. Finances asks for Touch ID on this Mac.
            It stays unlocked for as long as CLI unlock lasts (`cli.unlock-for`) says.
            With it Off, there's nothing to unlock.
            """,
            "lock": """
            Usage: finances lock

            Locks the command line at once, and stops an answer being worked out.
            With CLI unlock lasts Off it stops that answer, but the command line stays open.
            """,
            "ask": """
            Usage: finances ask [options] QUESTION...

            Asks a question in plain words. Words after the options make up the question, so quotes are optional.
            If a word in the question starts with a dash, put `--` before the question:
              finances ask -- why is there a -40.00 refund?
            Figures come from your data; anything that is a guess is labelled as one.

            Options:
              --engine apple|ollama   Which model words the answer
              --save DIR              Also save the exports the answer offers into DIR (plain files, not encrypted)
            """,
            "chat": """
            Usage: finances chat [options]

            Ask one question after another, one per line. `exit`, `quit` or the end of input ends it; empty lines are skipped.
            Each line is the question as typed, dashes and all: no `--` is needed, as it can be with `finances ask`.
            After 10 minutes with no question, the next one starts a new chat, and finances says so.
            If a file can't be saved, the chat goes on, and finances exits 1 when it ends.

            Options:
              --engine apple|ollama   Which model words the answers
              --save DIR              Also save the exports the answers offer into DIR (plain files, not encrypted)
            """,
            "settings": """
            Usage: finances settings
                   finances settings set KEY VALUE

            Shows the command-line settings, or changes one. A change needs Touch ID each time.
            The app decides which keys and values are accepted:

              cli.unlock-for      \(CLIUnlockDuration.allCases.map(\.rawValue).joined(separator: ", "))
              app.lock-after      \(AppLockAfter.allCases.map(\.rawValue).joined(separator: ", "))
              cli.save-questions  on, off
              cli.access          off (only Finances › Settings can turn it on)

            With cli.unlock-for off, reading and asking need no Touch ID; a change still does.
            """,
            "install": """
            Usage: finances install [options]

            Links `finances` into a folder on your PATH.

            Options:
              --to DIR   Install into DIR (default: ~/.local/bin)
            """,
            "help": """
            Usage: finances help [topic]

            Topics: every command, and privacy, exit-codes and json.
            """,
            "version": """
            Usage: finances version

            Prints the version.
            """,
        ]
        return pages
    }()
}
