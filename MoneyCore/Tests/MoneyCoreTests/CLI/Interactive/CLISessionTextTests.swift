import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI session text")
struct CLISessionTextTests {
    private let locale = Locale(identifier: "en_US")
    private let zone = TimeZone(identifier: "America/Chicago")!
    /// 2026-12-09, noon in Chicago.
    private let now = ISO8601DateFormatter().date(from: "2026-12-09T18:00:00Z")!

    private func summary(free: Int64? = 78_760, plan: Int64? = 200_000,
                         upcoming: [CLIUpcoming] = [CLIUpcoming(day: "2026-12-14", title: "Rent", amountCents: 150_000,
                                                                kind: "bill")]) -> CLISummary {
        CLISummary(demo: false, asOf: "2026-12-09", netWorthCents: 2_358_012, monthSpentCents: 121_240,
                   budgetPlanCents: plan, freeToSpendCents: free, budgetStatus: "onTrack", upcoming: upcoming,
                   lastSyncWithIPhone: nil)
    }
    private let budget = CLIBudget(demo: false, month: "2026-12", planCents: 200_000, spentCents: 121_240,
                                   billsDueCents: 0, freeToSpendCents: 78_760, safePerDayCents: 3_580,
                                   status: "onTrack", daysLeft: 22, lines: [])

    private func line(_ s: CLISummary, _ b: CLIBudget?, color: Bool = false) -> String {
        CLISessionText.summary(s, budget: b, locale: locale, timeZone: zone, now: now, color: color)
    }

    @Test func header() {
        #expect(CLISessionText.header(tag: nil, color: false) == "✻ Finances")
        #expect(CLISessionText.header(tag: "test profile", color: false) == "✻ Finances  test profile")
        #expect(CLISessionText.header(tag: "test profile", color: true)
            == "\u{1B}[1m✻ \u{1B}[0m\u{1B}[1mFinances\u{1B}[0m\u{1B}[2m  test profile\u{1B}[0m")
    }

    @Test func summaryLine() {
        #expect(line(summary(), budget) == "  Net worth $23,580 · Free to spend $788 · $36/day · Rent due Dec 14")
        // Bold figures in colour, and nothing else styled.
        #expect(line(summary(), budget, color: true)
            == "  Net worth \u{1B}[1m$23,580\u{1B}[0m · Free to spend \u{1B}[1m$788\u{1B}[0m · $36/day · Rent due Dec 14")
    }

    @Test func summaryWithoutABudgetPlan() {
        #expect(line(summary(free: nil, plan: nil), nil) == "  Net worth $23,580 · Rent due Dec 14")
        // A plan but no budget answer: free to spend without the per-day figure.
        #expect(line(summary(), nil) == "  Net worth $23,580 · Free to spend $788 · Rent due Dec 14")
    }

    @Test func summaryDueItems() {
        #expect(line(summary(upcoming: []), budget).hasSuffix(" · Nothing due"))
        // Income isn't due; a card payment is.
        let income = CLIUpcoming(day: "2026-12-10", title: "Paycheck", amountCents: 210_000, kind: "income")
        #expect(line(summary(upcoming: [income]), budget).hasSuffix(" · Nothing due"))
        let card = CLIUpcoming(day: "2026-12-12", title: "Travel Card", amountCents: 8_000, kind: "cardPayment")
        #expect(line(summary(upcoming: [income, card]), budget).hasSuffix(" · Travel Card due Dec 12"))
    }

    @Test func summaryNegativeFreeToSpend() {
        #expect(line(summary(free: -12_049), nil).contains("Free to spend -$120 ·"))
    }

    @Test func summaryNeverPrintsTheAppsControlCharacters() {
        let bad = CLIUpcoming(day: "2026-12-14", title: "Rent\u{1B}[2J\u{9B}31m", amountCents: 1, kind: "bill")
        for color in [false, true] {
            let text = line(summary(upcoming: [bad]), budget, color: color)
            #expect(!text.contains("\u{1B}[2J") && !text.unicodeScalars.contains("\u{9B}"))
        }
    }

    @Test func exactSessionStrings() {
        #expect(CLISessionText.restartedNote == "Finances restarted, so this is a new conversation.")
        #expect(CLISessionText.lostNote == "The connection to Finances was lost, so this is a new conversation.")
        #expect(CLISessionText.alreadyLocked == "Finances isn't running, so it's already locked.")
        #expect(CLISessionText.note(CLISessionText.lostNote, color: true)
            == "\u{1B}[2mThe connection to Finances was lost, so this is a new conversation.\u{1B}[0m")
    }

    @Test func tooLongAndPickerSavingStrings() {
        #expect(CLISessionText.questionTooLong == "That question is too long.")
        #expect(CLISessionText.commandTooLong == "That command is too long.")
        #expect(CLISessionText.pickerSaving == "Touch ID: touch the sensor on your Mac to save")
    }

    @Test func fullScreenHelpListsItsOwnKeys() {
        let text = CLISessionText.help(color: false, look: .full)
        for entry in CLISessionCommands.menu { #expect(text.contains("/" + entry.name + " ")) }
        for key in ["PgUp PgDn", "Esc", "Ctrl-C"] { #expect(text.contains(key)) }
        // From the list `q` quits and `r` fetches again; any other key typed goes to Ask (CLIFullScreenTests,
        // `fromTheListEveryKeyButQAndRGoesToAsk`). In a view, letters other than b and Space do nothing.
        #expect(text.contains("\n  Tab        From the list, go to the Ask box; typing anything but q or r goes there too\n"))
        #expect(text.contains("\n  r          Fetch the view again, from the list\n"))
        #expect(text.contains("\n  q          Quit, from the list\n"))
        #expect(!text.contains("any letter or /"))
        #expect(!text.contains("any other letter"))
        #expect(!text.contains("Ctrl-D"))
        #expect(CLISessionText.help(color: false, look: .inline) == CLISessionText.help(color: false))
        #expect(text != CLISessionText.help(color: false))
    }

    @Test func plainIsOneSafeLineWithNoStyle() {
        // For the status line: what went wrong, as one line that can't drive the terminal.
        #expect(CLISessionText.plain("Finances was updated while open. Quit and reopen it.")
            == "Finances was updated while open. Quit and reopen it.")
        let shown = CLISessionText.plain("bad\u{1B}[2J\nnews\u{7}")
        #expect(!shown.contains("\u{1B}") && !shown.contains("\n") && !shown.contains("\u{7}"))
    }

    @Test func echoAndNotes() {
        #expect(CLISessionText.echo("/tx -n 3", color: false) == "› /tx -n 3")
        #expect(CLISessionText.echo("/tx -n 3", color: true) == "\u{1B}[1m› \u{1B}[0m/tx -n 3")
        // What was typed can't drive the terminal either.
        #expect(CLISessionText.echo("a\u{1B}[2Jb\u{202E}c", color: false) == "› a·[2Jb·c")
        #expect(CLISessionText.stopped(color: false) == "Stopped.")
        #expect(CLISessionText.stopped(color: true) == "\u{1B}[2mStopped.\u{1B}[0m")
        #expect(CLISessionText.note("New conversation.", color: false) == "New conversation.")
        #expect(CLISessionText.failure("No account is called `x`.", color: true)
            == "\u{1B}[31mNo account is called `x`.\u{1B}[0m")
        #expect(!CLISessionText.failure("bad\u{1B}[2J\nnews", color: false).contains("\u{1B}"))
        #expect(!CLISessionText.failure("bad\nnews", color: false).contains("\n"))
        #expect(CLISessionText.lookChosen(.full, color: false) == "✓ Full screen. Switch any time with /look.")
        #expect(CLISessionText.lookChosen(.inline, color: false)
            == "✓ Inline, like Claude Code. Switch any time with /look.")
    }

    @Test func savedSetting() {
        let s = CLISettings(access: "read", unlockFor: "7d", lockAfter: "15m", saveQuestions: true)
        #expect(CLISessionText.saved(key: "cli.unlock-for", in: s, color: false) == "Saved: CLI unlock lasts 7 days.")
        #expect(CLISessionText.saved(key: "app.lock-after", in: s, color: false)
            == "Saved: Lock Finances after 15 minutes.")
        #expect(CLISessionText.saved(key: "cli.save-questions", in: s, color: false) == "Saved: Save CLI questions On.")
        let off = CLISettings(access: "off", unlockFor: "7d", lockAfter: "15m", saveQuestions: true)
        #expect(CLISessionText.saved(key: "cli.access", in: off, color: false) == "Saved: Access Off.")
        #expect(CLISessionText.saved(key: "cli.unlock-for", in: s, color: true)
            == "\u{1B}[32mSaved: CLI unlock lasts 7 days.\u{1B}[0m")
        #expect(CLISessionText.saved(key: "nope", in: s, color: false) == "Saved.")
    }

    @Test func helpListsEveryCommandAndTheKeys() {
        let text = CLISessionText.help(color: false)
        for entry in CLISessionCommands.menu {
            #expect(text.contains("/" + entry.name + " ") && text.contains(entry.summary))
        }
        for key in ["Enter", "Esc", "Tab", "Ctrl-C", "Ctrl-D", "↑ ↓"] { #expect(text.contains(key)) }
        #expect(text.contains("/help <command>"))
        #expect(!text.contains("\u{1B}"))
        #expect(CLISessionText.help(color: true).contains("\u{1B}[1m"))
    }

    private func page(_ topic: String, _ look: CLILook = .inline) -> String {
        CLISessionText.help(topic: topic, color: false, look: look)
    }

    /// `/help <command>` is a page for the session, in both looks: the command as it's typed there, never a page or
    /// overview written for the one-shot tool, and no option a session refuses.
    @Test func everySessionCommandHasASessionPage() {
        let oneShot = ["Usage: finances", "finances [command]", "Options for every command", "See `finances help`",
                       "--json", "--csv", "--save", "--test-profile", "--no-color", "-h/--help", "-h, --help", "--version"]
        for look in CLILook.allCases {
            let overview = CLISessionText.help(color: false, look: look)
            for entry in CLISessionCommands.menu {
                let text = page(entry.name, look)
                #expect(text.hasPrefix("Usage: /\(entry.name)"), "\(entry.name) \(look)")
                for word in oneShot { #expect(!text.contains(word), "\(entry.name) \(look): \(word)") }
                #expect(text != overview)
                #expect(!text.contains("\u{1B}"))
                #expect(!text.hasSuffix("\n"))
            }
        }
    }

    @Test func tablePagesKeepTheirOptionsButNotCSV() {
        #expect(page("summary")
            == "Usage: /summary\n\nNet worth, this month's spending against budget, and what's due in the next 7 days.")
        #expect(page("bills")
            == "Usage: /bills\n\nRecurring bills and subscriptions, with the next expected day and typical amount.")
        let tx = page("tx")
        #expect(tx.hasPrefix("Usage: /tx [options]\n\nTransactions, newest first."))
        for option in ["-n N", "--all", "--category X", "--merchant X", "--search WORDS", "--month yyyy-MM",
                       "--from yyyy-MM-dd, --to yyyy-MM-dd"] {
            #expect(tx.contains("\n  " + option), "\(option)")
        }
        #expect(page("accounts") == "Usage: /accounts [options]\n\n"
            + "Accounts with balances. Account numbers show as the last 4 digits only.\n\nOptions:\n"
            + "  --all   Include hidden accounts")
        #expect(page("spending").contains("--by category|merchant") && page("cashflow").contains("--months N"))
        #expect(page("networth").contains("--history 1m|3m|6m|1y|all"))
        // The one-shot page's note on what `--json` holds goes: a session has no `--json`. What it shows stays.
        #expect(page("networth").hasPrefix("Usage: /networth [options]\n\n"
            + "Net worth now, grouped as on Home: checking, savings, investments, other assets and what you owe.\n\n"
            + "Options:"))
        #expect(CLIHelp.text(topic: "networth").contains("In --json, cashCents is other assets"))
        #expect(page("budget").hasPrefix("Usage: /budget [options]"))
    }

    @Test func pagesOfTheSessionsOwnCommands() {
        #expect(page("help").hasPrefix("Usage: /help [command]\n\n"))
        #expect(page("new").contains("new conversation"))
        // /look: what it switches to, that the choice is saved and the conversation carries over, and --look.
        for look in CLILook.allCases {
            let text = page("look", look)
            #expect(text.contains("Inline") && text.contains("Full screen") && text.contains("saved"))
            #expect(text.contains("conversation") && text.contains("--look inline") && text.contains("--look full"))
        }
        // /quit: the other ways out, as each look has them.
        #expect(page("quit", .inline).contains("Ctrl-D on an empty line") && page("quit", .inline).contains("Ctrl-C twice"))
        #expect(page("quit", .full).contains("`q` from the list"))
        #expect(!page("quit", .full).contains("Ctrl-D"))
        // /settings: the picker's keys, Touch ID for every change, and every unlock length, Off included.
        for look in CLILook.allCases {
            let text = page("settings", look)
            for key in ["↑ ↓", "← →", "Enter", "Esc", "Touch ID"] { #expect(text.contains(key), "\(key)") }
            for length in CLIUnlockDuration.allCases { #expect(text.contains(length.title), "\(length)") }
            for after in AppLockAfter.allCases { #expect(text.contains(after.label), "\(after)") }
            #expect(text.contains("Only Finances › Settings turns Access on."))
        }
        #expect(page("settings", .inline).contains("picker"))
        #expect(page("settings", .full).contains("Settings view"))
        // /unlock and /lock say what happens when CLI unlock lasts is Off.
        #expect(page("unlock").contains("Off"))
        #expect(page("lock").contains("Off"))
    }

    @Test func helpWithNoTopicOrAnUnknownOneIsTheOverview() {
        for look in CLILook.allCases {
            let overview = CLISessionText.help(color: false, look: look)
            #expect(CLISessionText.help(topic: nil, color: false, look: look) == overview)
            #expect(CLISessionText.help(topic: "privacy", color: false, look: look) == overview)
        }
        #expect(CLISessionText.help(topic: nil, color: true, look: .inline).contains("\u{1B}[1m"))
    }

    // MARK: Answers

    private let prose = CLIPayload.answer(CLIAnswer(
        demo: false, question: "Where did my groceries go?",
        answer: "You spent $1,234.56 at Whole Foods Market in November, $210.00 more than in October. That merchant "
            + "is your biggest grocery spend this year, ahead of Trader Joe's.\n- Whole Foods Market: $1,234.56\n"
            + "- Trader Joe's: $456.78 across eleven separate visits",
        answeredBy: "ollama:gemma4:26b",
        sources: [CLISource(title: "Spending", detail: "November by merchant, groceries only", value: "$1,234.56")],
        followUps: ["How does that compare with the same month last year?"], exports: [], files: [],
        note: "October's figure leaves out one pending purchase that hasn't settled yet."))

    private func words(_ lines: [String]) -> [String] {
        lines.joined(separator: " ").split(whereSeparator: { $0 == " " }).map(String.init)
    }

    /// Inline at 40 columns: the answer wraps at 39, breaking only at spaces (no "merchan" / "t is"), and every word
    /// is still there, in order. With colour too: the codes take no room.
    @Test func anAnswerWrapsAtSpacesToTheWindow() {
        for color in [false, true] {
            let whole = CLIFormat.render(prose, as: .table, locale: locale, color: color, now: now, timeZone: zone)
            let lines = CLISessionText.answer(prose, columns: 39, color: color, locale: locale, now: now,
                                              timeZone: zone)
            for line in lines { #expect(CLIScreenText.width(line) <= 39, "\(line)") }
            let plain = { (s: String) in s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "",
                                                                 options: .regularExpression) }
            #expect(words(lines.map(plain)) == words(plain(whole).split(separator: "\n").map(String.init)))
            // More lines than the answer has, blank ones included (without the empty one after its last break).
            #expect(lines.count > whole.split(separator: "\n", omittingEmptySubsequences: false).count - 1)
        }
    }

    /// A table is never wrapped into broken rows: it's fitted to the width, as Full screen fits its views.
    @Test func aTableIsFittedNotWrapped() {
        let payload = CLIPayload.transactions(CLITransactions(
            demo: false, from: "2026-12-01", to: "2026-12-09", count: 1, matched: 1, truncated: false,
            spendingCents: 1_234_567, incomeCents: 0, transactions: [
                CLITransaction(id: "t", day: "2026-12-08", account: "Everyday Checking", accountID: "a",
                               merchant: "Comcast Cable Communications Northern Illinois Area Payments",
                               name: "COMCAST", amountCents: -1_234_567, category: "Utilities", categoryID: "c",
                               pending: false, note: nil),
            ]))
        let lines = CLISessionText.answer(payload, columns: 39, color: false, locale: locale, now: now, timeZone: zone)
        let fitted = CLIFormat.render(payload, as: .table, locale: locale, now: now, timeZone: zone, width: 39)
        #expect(lines.joined(separator: "\n") + "\n" == fitted)
        #expect(lines[0].hasPrefix("Date") && lines[1].hasSuffix("-$12,345.67"))
    }
}
