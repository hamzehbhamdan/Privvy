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
        for key in ["PgUp PgDn", "Tab", "Esc", "Ctrl-C", "q", "r "] { #expect(text.contains(key)) }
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
}
