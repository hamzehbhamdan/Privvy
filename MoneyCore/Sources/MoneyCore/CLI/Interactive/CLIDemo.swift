// The chooser's preview: a looping, scripted demo of each look with made-up numbers, drawn with the real
// `CLIInlineScreen` / `CLIFullScreen` frames and the real table renderer, so it looks exactly like the session. It is
// a pure function of (look, step); the chooser's runner steps through it, waiting `delay` after each screen. The
// script and its timing follow the approved mock (chooser-demo.html).
import Foundation

public enum CLIDemo {
    private static let width = 78
    private static let height = 19

    // MARK: The script

    /// The Inline demo's steps, by the first step of each phase. Step 0 waits; 1…32 type the question; 33…43 think
    /// (a spinner frame each); 44 shows the answer; 45…47 type `/b`; 48 shows the budget; 49…52 type `/se`; 53 opens
    /// the picker on "24 hours"; 54 moves it to "7 days"; 55 waits for Touch ID; 56 says it's saved.
    private enum Inline {
        static let typed = 1, thinking = 33, answer = 44, typingB = 45, budget = 48, typingSe = 49, picker = 53,
                   changed = 54, touchID = 55, saved = 56, count = 57
    }

    /// The Full-screen demo's steps: 0…4 move down Summary … Budget; 5 opens the Budget pane; 6 scrolls it one line
    /// (the table is 13 lines in a 12-row pane, so this shows the last one); 7 moves to the Ask box; 8…39 type the
    /// question; 40…50 think; 51 shows the answer; 52 goes back to the list; 53 opens Settings; 54 changes the
    /// value; 55 waits for Touch ID; 56 says it's saved.
    private enum Full {
        static let pane = 5, scrolled = 6, ask = 7, typed = 8, thinking = 40, answer = 51, list = 52, settings = 53,
                   changed = 54, touchID = 55, saved = 56, count = 57
    }

    public static func steps(_ look: CLILook) -> Int {
        switch look {
        case .inline: Inline.count
        case .full: Full.count
        }
    }

    /// How long to show step `step` before the next one, in the mock's milliseconds.
    public static func delay(_ look: CLILook, step: Int) -> Duration {
        .milliseconds(milliseconds(look, step: step))
    }

    private static func milliseconds(_ look: CLILook, step s: Int) -> Int {
        switch look {
        case .inline:
            switch s {
            case 0: return 1000
            case Inline.typed ..< Inline.thinking: return 45
            case Inline.thinking ..< Inline.answer: return 120
            case Inline.answer: return 1600
            case Inline.typingB, Inline.typingB + 1: return 350
            case Inline.typingB + 2: return 1000
            case Inline.budget: return 2300
            case Inline.typingSe ..< Inline.picker - 1: return 300
            case Inline.picker - 1: return 800
            case Inline.picker: return 1300
            case Inline.changed: return 1000
            case Inline.touchID: return 1700
            default: return 2800
            }
        case .full:
            switch s {
            case 0: return 1500
            case 1: return 1100
            case 2: return 1300
            case 3: return 1100
            case 4: return 1900
            case Full.pane, Full.scrolled: return 700
            case Full.ask: return 500
            case Full.typed ..< Full.thinking: return 45
            case Full.thinking ..< Full.answer: return 120
            case Full.answer: return 2200
            case Full.list: return 600
            case Full.settings: return 1300
            case Full.changed: return 1000
            case Full.touchID: return 1600
            default: return 2800
            }
        }
    }

    // MARK: Screens

    /// The screen at `step` (wrapped into range): 19 lines, each exactly 78 columns.
    public static func screen(_ look: CLILook, step: Int, color: Bool) -> [String] {
        let n = steps(look)
        let s = ((step % n) + n) % n
        switch look {
        case .inline: return inlineScreen(s, color: color)
        case .full: return fullScreen(s, color: color)
        }
    }

    private static func styled(_ spans: [CLISpan], color: Bool) -> String {
        CLILine(spans: spans).printed(color: color)
    }

    /// The first `n` Characters.
    private static func typed(_ text: String, _ n: Int) -> String { String(text.prefix(n)) }

    private static func table(_ payload: CLIPayload, color: Bool, width: Int? = nil) -> [String] {
        let text = CLIFormat.render(payload, as: .table, locale: Script.locale, color: color, now: Script.now,
                                    timeZone: Script.timeZone, width: width)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private static func status(_ activity: CLIActivity) -> String {
        CLIStatusLine.text(Script.status, running: true, activity: activity, now: Script.statusNow,
                           timeZone: Script.timeZone, locale: Script.locale)
            .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ")
    }

    private static func fixed(_ lines: [String]) -> [String] {
        (0 ..< height).map { CLIScreenText.pad(CLIScreenText.clip($0 < lines.count ? lines[$0] : "", to: width), to: width) }
    }

    // MARK: Inline

    private static func inlineScreen(_ s: Int, color: Bool) -> [String] {
        func echo(_ text: String) -> String {
            styled([CLISpan("› ", .bold), CLISpan(text)], color: color)
        }
        var scroll = [
            styled([CLISpan("✻ ", .bold), CLISpan("Finances", .bold), CLISpan("  made-up numbers", .dim)], color: color),
            styled([CLISpan("  Net worth "), CLISpan(Script.whole(Script.summary.netWorthCents), .bold),
                    CLISpan(" · Free to spend "), CLISpan(Script.whole(Script.summary.freeToSpendCents ?? 0), .bold),
                    CLISpan(" · \(Script.whole(Script.budget.safePerDayCents))/day · \(Script.nextBill)")],
                   color: color),
            "",
        ]
        if s >= Inline.thinking { scroll.append(echo(Script.question)) }
        if s >= Inline.answer { scroll += table(.answer(Script.answer), color: color) + [""] }
        if s >= Inline.budget { scroll += [echo("/budget")] + table(.budget(Script.budget), color: color) + [""] }
        if s >= Inline.saved {
            scroll += [echo("/settings"), styled([CLISpan("Saved: CLI unlock lasts 7 days.", .good)], color: color), ""]
        }

        var screen = CLIInlineScreen()
        var activity = CLIActivity.ready
        switch s {
        case 1 ..< Inline.thinking: screen.editor.set(typed(Script.question, s))
        case Inline.thinking ..< Inline.answer: activity = .working(spin: s - Inline.thinking)
        case Inline.typingB ..< Inline.budget: screen.editor.set(typed("/b", s - Inline.typingB + 1))
        case Inline.typingSe ..< Inline.picker: screen.editor.set(typed("/se", min(3, s - Inline.typingSe + 1)))
        case Inline.picker ... Inline.touchID:
            var picker = CLISettingsPicker(Script.settings, row: .unlockFor)
            if s >= Inline.changed { _ = picker.handle(.right) }
            screen.picker = picker
            if s == Inline.touchID { activity = .note("Touch ID: touch the sensor on your Mac to save") }
        default: break
        }
        screen.activity = activity
        screen.status = status(activity)

        // Older scrollback scrolls off the top, as in a terminal; a short screen leaves its bottom blank.
        let all = scroll + screen.frame(width: width, color: color).lines
        return fixed(Array(all.suffix(height)))
    }

    // MARK: Full screen

    private static func fullScreen(_ s: Int, color: Bool) -> [String] {
        var screen = CLIFullScreen()
        screen.title = "Finances · made-up numbers"
        screen.lockText = status(.ready).components(separatedBy: " · ").first ?? ""
        var activity = CLIActivity.ready
        switch s {
        case 0 ..< Full.pane: screen.selected = s
        case Full.pane ..< Full.ask:
            screen.selected = 4
            screen.focus = .pane
            screen.scroll = s - Full.pane
        case Full.ask ..< Full.thinking:
            screen.selected = 4
            screen.scroll = 1
            screen.focus = .ask
            screen.editor.set(typed(Script.question, s - Full.ask))
        case Full.thinking ..< Full.answer:
            screen.selected = 9
            screen.focus = .ask
            activity = .working(spin: s - Full.thinking)
        case Full.answer:
            screen.selected = 9
            screen.focus = .ask
        case Full.list: screen.selected = 9
        default:
            screen.selected = 10
            var picker = CLISettingsPicker(Script.settings, row: .unlockFor)
            if s >= Full.changed { _ = picker.handle(.right); screen.focus = .pane }
            screen.picker = picker
            if s == Full.touchID { activity = .note("Touch ID: touch the sensor on your Mac to save") }
            if s == Full.saved { activity = .note("Saved: CLI unlock lasts 7 days.") }
        }
        screen.activity = activity
        screen.content = fullContent(screen.selected, s, color: color)
        return screen.frame(width: width, height: height, color: color, enforceMinimum: false).lines
    }

    /// The right-hand pane's lines for the selected view (Settings draws its own picker).
    /// Each line has one space in front (the session puts one after the border) and tables are fitted to the rest.
    private static func fullContent(_ view: Int, _ s: Int, color: Bool) -> [String] {
        let room = paneWidth - 1
        let lines: [String]
        switch view {
        case 0: lines = table(.summary(Script.summary), color: color, width: room)
        case 1: lines = table(.accounts(Script.accounts), color: color, width: room)
        case 2: lines = table(.transactions(Script.transactions), color: color, width: room)
        case 3: lines = table(.spending(Script.spending), color: color, width: room)
        case 4: lines = table(.budget(Script.budget), color: color, width: room)
        case 9:
            let ask = styled([CLISpan("› ", .bold), CLISpan(Script.question)], color: color)
            lines = s >= Full.answer ? [ask, ""] + table(.answer(Script.answer), color: color) : [ask]
        default: lines = []
        }
        return lines.map { " " + $0 }
    }

    /// The right-hand pane of a 78-column Full screen: the width less the border, the list and the rule.
    private static let paneWidth = 78 - 3 - 15

    // MARK: The made-up data (everything the demo shows comes from here)

    enum Script {
        static let locale = Locale(identifier: "en_US")
        static let timeZone = TimeZone(identifier: "America/Chicago")!
        /// The fixed clock for every table: 2026-12-09T18:00:00Z.
        static let now = Date(timeIntervalSince1970: 1_796_839_200)
        /// The status line's clock: early on Dec 10 Chicago time, so "Unlocked until 3:14 AM" is later the same day.
        static let statusNow = Date(timeIntervalSince1970: 1_796_889_600)
        static let question = "how much did I spend last month?"

        /// Dollars rounded to whole ones: "$23,580".
        static func whole(_ cents: Int64) -> String {
            let f = NumberFormatter()
            f.locale = locale; f.numberStyle = .decimal; f.maximumFractionDigits = 0
            return "$" + (f.string(from: NSNumber(value: (cents + 50) / 100)) ?? "")
        }
        /// "Rent due Dec 14", from the first bill coming up.
        static var nextBill: String {
            guard let bill = summary.upcoming.first(where: { $0.kind == "bill" }) else { return "" }
            return "\(bill.title) due \(CLIWords(locale: locale, timeZone: timeZone, now: now).day(bill.day))"
        }

        static let status = CLIStatus(profile: "real", demo: false, cliLocked: false,
                                      unlockedUntil: "2026-12-10T09:14:00Z", access: "read", unlockFor: "24h",
                                      lockAfter: "5m", saveQuestions: false, syncMode: "icloud",
                                      lastSyncWithIPhone: nil, engine: "apple")
        static let settings = CLISettings(access: "read", unlockFor: "24h", lockAfter: "5m", saveQuestions: false)

        static let answer = CLIAnswer(
            demo: false, question: question, answer: "You spent $1,284.62 in November, across 37 purchases.",
            answeredBy: "apple",
            sources: [CLISource(title: "All spending", detail: "Nov 1–30 · 37 purchases", value: "$1,284.62")],
            followUps: [], exports: [], files: [], note: nil)

        static let summary = CLISummary(
            demo: false, asOf: "2026-12-09", netWorthCents: 2_358_012, monthSpentCents: 121_240,
            budgetPlanCents: 200_000, freeToSpendCents: 78_760, budgetStatus: "onTrack",
            upcoming: [CLIUpcoming(day: "2026-12-14", title: "Rent", amountCents: 150_000, kind: "bill"),
                       CLIUpcoming(day: "2026-12-15", title: "Paycheck", amountCents: 210_000, kind: "income")],
            lastSyncWithIPhone: nil)

        private static func account(_ id: String, _ name: String, _ kind: String, _ mask: String,
                                    _ cents: Int64) -> CLIAccount {
            CLIAccount(id: id, name: name, institution: "Local Bank", kind: kind, subtype: nil, mask: mask,
                       balanceCents: cents, availableCents: nil, limitCents: nil, currency: "USD",
                       includeInNetWorth: true, hidden: false, balanceAsOf: nil)
        }
        static let accounts = CLIAccounts(
            demo: false,
            accounts: [account("a1", "Checking", "depository", "1234", 341_255),
                       account("a2", "Savings", "depository", "5678", 2_100_000),
                       account("a3", "Travel Card", "credit", "9012", -83_243)],
            assetsCents: 2_441_255, debtsCents: 83_243, netWorthCents: 2_358_012)

        private static func tx(_ id: String, _ day: String, _ merchant: String, _ category: String,
                               _ cents: Int64) -> CLITransaction {
            CLITransaction(id: id, day: day, account: "Checking", accountID: "a1", merchant: merchant, name: merchant,
                           amountCents: cents, category: category, categoryID: category, pending: false, note: nil)
        }
        static let transactions = CLITransactions(
            demo: false, from: "2026-12-01", to: "2026-12-09", count: 5, matched: 41, truncated: true,
            spendingCents: 121_240, incomeCents: 210_000,
            transactions: [tx("t1", "2026-12-09", "Corner Café", "Drinks & dining", -475),
                           tx("t2", "2026-12-08", "Green Grocer", "Groceries", -6_420),
                           tx("t3", "2026-12-07", "Paycheck", "Income", 210_000),
                           tx("t4", "2026-12-06", "Bookshop", "Shopping", -1_899),
                           tx("t5", "2026-12-05", "City Power", "Household", -8_810)])

        private static func row(_ name: String, _ cents: Int64, _ previous: Int64) -> CLISpendingRow {
            CLISpendingRow(key: name, name: name, cents: cents, previousCents: previous, changeCents: cents - previous)
        }
        static let spending = CLISpending(
            demo: false, month: "2026-12", by: "category", totalCents: 121_240, previousTotalCents: 128_462,
            rows: [row("Groceries", 21_340, 19_810), row("Drinks & dining", 6_420, 8_015),
                   row("Shopping", 9_210, 4_500), row("Household", 28_810, 27_640),
                   row("Everything else", 55_460, 68_497)])

        static let budget = CLIBudget(
            demo: false, month: "2026-12", planCents: 200_000, spentCents: 121_240, billsDueCents: 0,
            freeToSpendCents: 78_760, safePerDayCents: 3_580, status: "onTrack", daysLeft: 22,
            lines: [
                CLIBudgetLine(category: "Groceries", targetCents: 30_000, spentCents: 21_340, leftCents: 8_660,
                              projectedCents: 28_000, status: "onTrack", roomPerDayCents: 390),
                CLIBudgetLine(category: "Drinks & dining", targetCents: 8_000, spentCents: 6_420, leftCents: 1_580,
                              projectedCents: 8_400, status: "close", roomPerDayCents: 70),
                CLIBudgetLine(category: "Shopping", targetCents: 6_000, spentCents: 9_210, leftCents: -3_210,
                              projectedCents: 13_000, status: "overPace", roomPerDayCents: 0),
            ])
    }
}
