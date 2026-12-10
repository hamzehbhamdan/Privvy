// The text `finances help` prints: an overview, one page per command, and pages on privacy, exit codes and JSON.
import Foundation

public enum CLIHelp {
    /// The tool's version, in one place; `finances version` prints it.
    public static let version = "1.0"

    public static var versionLine: String { "finances \(version)\n" }

    /// Help for one command, or the overview for nil.
    public static func text(for command: CLICommand?) -> String {
        guard let command else { return overview }
        if case .help = command { return pages["help"]! }
        return text(topic: command.name)
    }

    /// Help for a topic: a command name, `privacy`, `exit-codes` or `json`. Anything else gets the overview.
    public static func text(topic: String?) -> String {
        guard let topic, let page = pages[topic] else { return overview }
        return page
    }

    static let overview = """
    finances \(version): ask the Finances app on this Mac about your money.

    Usage: finances [command] [options]
    With no command, finances shows the summary.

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
      --test-profile  Talk to the test copy of Finances and its synthetic data
      -h, --help      Show help for the command
      --version       Show the version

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
    Days are yyyy-MM-dd; times are ISO 8601.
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
    """

    private static let pages: [String: String] = {
        var pages: [String: String] = [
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

            Net worth now, split into checking, savings, cash, investments and what you owe.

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
            """,
            "lock": """
            Usage: finances lock

            Locks the command line at once.
            """,
            "ask": """
            Usage: finances ask [options] QUESTION...

            Asks a question in plain words. Words after the options make up the question, so quotes are optional.
            Figures come from your data; anything that is a guess is labelled as one.

            Options:
              --engine apple|ollama   Which model words the answer
              --save DIR              Also save the exports the answer offers into DIR (plain files, not encrypted)
            """,
            "chat": """
            Usage: finances chat [options]

            Ask one question after another. An empty line or `exit` ends it.

            Options:
              --engine apple|ollama   Which model words the answers
              --save DIR              Also save the exports the answers offer into DIR (plain files, not encrypted)
            """,
            "settings": """
            Usage: finances settings
                   finances settings set KEY VALUE

            Shows the command-line settings, or changes one. A change needs Touch ID each time.
            The app decides which keys and values are accepted.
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
        for key in pages.keys {
            if !["privacy", "exit-codes", "json"].contains(key) {
                pages[key] = (pages[key]! + "\n\nOptions for every command: --json, --test-profile, -h/--help. See `finances help`.")
            }
        }
        return pages
    }()
}
