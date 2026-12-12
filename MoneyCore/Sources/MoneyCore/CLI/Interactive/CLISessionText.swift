// What the session prints above its box, besides the app's own tables: its header, the opening summary line, the echo
// of what was typed, and its short notes. Text that came from the app, or was typed, is made safe here before any of
// the session's own style codes go around it.
import Foundation

public enum CLISessionText {
    /// Before the next question, when Finances went away (it closed the connection, or the reconnect found it newly
    /// started).
    public static let restartedNote = "Finances restarted, so this is a new conversation."
    /// Before the next question, when the connection broke any other way (no answer in time, an unreadable answer).
    public static let lostNote = "The connection to Finances was lost, so this is a new conversation."
    /// `/lock` with Finances not running, as the one-shot `finances lock` says it.
    public static let alreadyLocked = "Finances isn't running, so it's already locked."
    /// A question (or a command's options) longer than one request may carry: nothing was sent.
    public static let questionTooLong = "That question is too long."
    public static let commandTooLong = "That command is too long."
    /// While `settings set` waits for Touch ID.
    public static let pickerSaving = "Touch ID: touch the sensor on your Mac to save"

    /// Text as one plain line that can't drive the terminal, for the status line.
    public static func plain(_ text: String) -> String {
        CLITable.clean(text)
    }

    /// `✻ Finances`, with a dim tag after it (`test profile`, or the demo's `made-up numbers`).
    public static func header(tag: String?, color: Bool) -> String {
        var spans = [CLISpan("✻ ", .bold), CLISpan("Finances", .bold)]
        if let tag { spans.append(CLISpan("  " + tag, .dim)) }
        return CLILine(spans: spans).printed(color: color)
    }

    /// The opening's one line: `  Net worth $23,580 · Free to spend $788 · $36/day · Rent due Dec 14`. Free to spend
    /// needs a budget plan, and the per-day figure the budget's answer; the last part is the first item due that
    /// isn't income, or `Nothing due`.
    public static func summary(_ s: CLISummary, budget: CLIBudget?, locale: Locale, timeZone: TimeZone, now: Date,
                               color: Bool) -> String {
        func whole(_ cents: Int64) -> String { MoneyFormat.string(cents, showCents: false, locale: locale) }
        var spans = [CLISpan("  Net worth "), CLISpan(whole(s.netWorthCents), .bold)]
        if s.budgetPlanCents != nil, let free = s.freeToSpendCents {
            spans += [CLISpan(" · Free to spend "), CLISpan(whole(free), .bold)]
            if let budget { spans.append(CLISpan(" · \(whole(budget.safePerDayCents))/day")) }
        }
        let words = CLIWords(locale: locale, timeZone: timeZone, now: now)
        if let due = s.upcoming.first(where: { $0.kind != UpcomingItem.Kind.income.rawValue }) {
            spans.append(CLISpan(" · " + CLITable.clean(due.title) + " due " + words.day(due.day)))
        } else {
            spans.append(CLISpan(" · Nothing due"))
        }
        return CLILine(spans: spans).printed(color: color)
    }

    /// What was typed, after `› `. Each Character that could drive the terminal shows as `·`.
    public static func echo(_ typed: String, color: Bool) -> String {
        let shown = String(typed.map(CLIScreenText.drawable))
        return CLILine(spans: [CLISpan("› ", .bold), CLISpan(shown)]).printed(color: color)
    }

    public static func stopped(color: Bool) -> String { note("Stopped.", color: color) }

    /// A dim line of the session's own.
    public static func note(_ text: String, color: Bool) -> String {
        CLILine(CLITable.clean(text), .dim).printed(color: color)
    }

    /// A refusal or failure, on one line.
    public static func failure(_ message: String, color: Bool) -> String {
        CLILine(CLITable.clean(message), .bad).printed(color: color)
    }

    /// `Saved: CLI unlock lasts 7 days.`: the row changed by `key`, as the app's settings now have it.
    public static func saved(key: String, in settings: CLISettings, color: Bool) -> String {
        guard let row = CLISettingsPicker.Row.allCases.first(where: { $0.key == key }) else {
            return CLILine("Saved.", .good).printed(color: color)
        }
        let picker = CLISettingsPicker(settings, row: row)
        return CLILine("Saved: \(picker.label(row)) \(picker.value(row)).", .good).printed(color: color)
    }

    /// What Ask sent, as lines at most `columns` wide (Inline: one less than the window; Full screen: its pane). An
    /// answer is prose, so each of its lines is wrapped at spaces, as the terminal would otherwise break it mid-word.
    /// Anything else is a table: fitted to `columns` (see `CLITable.fit`) and never wrapped, so no row breaks in two.
    public static func answer(_ payload: CLIPayload, columns: Int, color: Bool, locale: Locale = .current,
                              now: Date = Date(), timeZone: TimeZone = .current) -> [String] {
        if case .answer = payload {
            return lines(CLIFormat.render(payload, as: .table, locale: locale, color: color, now: now,
                                          timeZone: timeZone)).flatMap { CLIScreenText.wrap($0, to: columns) }
        }
        return lines(CLIFormat.render(payload, as: .table, locale: locale, color: color, now: now, timeZone: timeZone,
                                      width: columns))
    }

    /// Text as lines, without the line break that ends it.
    private static func lines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// `✓ <look>. Switch any time with /look.`
    public static func lookChosen(_ look: CLILook, color: Bool) -> String {
        CLILine("✓ \(look.title). Switch any time with /look.").printed(color: color)
    }

    private static let inlineKeys: [(String, String)] = [
        ("Enter", "Send the line; anything that isn't a /command is a question"),
        ("Tab", "Fill in the highlighted command"),
        ("↑ ↓", "This session's earlier lines, or move in the menu"),
        ("← → ⌥← ⌥→", "Move by character or by word"),
        ("Home End ⌃A ⌃E", "Start or end of the line"),
        ("⌫ ⌃W ⌃U", "Delete a character, a word, or back to the start"),
        ("Esc", "Close the menu, or stop what's running"),
        ("Ctrl-C", "Clear the line; on an empty line, twice to quit"),
        ("Ctrl-D", "Quit, on an empty line"),
    ]

    private static let fullScreenKeys: [(String, String)] = [
        ("↑ ↓", "Move between views; in a view, scroll it"),
        ("Enter →", "Go into the view; ← or Esc comes back to the list"),
        ("PgUp PgDn", "Scroll the view a page (Space and b too)"),
        ("r", "Fetch the view again, from the list"),
        ("Tab", "From the list, go to the Ask box; typing anything but q or r goes there too"),
        ("Enter", "In the Ask box: ask, or run the /command"),
        ("Esc", "Leave the Ask box, or stop what's running"),
        ("Ctrl-C", "Clear the Ask box; on an empty one, twice to quit"),
        ("q", "Quit, from the list"),
    ]

    /// `/help`: every command, then the keys of `look`.
    public static func help(color: Bool, look: CLILook = .inline) -> String {
        var lines = [CLILine("Commands", .bold)]
        for entry in CLISessionCommands.menu {
            lines.append(CLILine("  " + ("/" + entry.name).padding(toLength: 14, withPad: " ", startingAt: 0)
                                 + entry.summary))
        }
        lines += [.blank, CLILine("Keys", .bold)]
        let keys = look == .inline ? inlineKeys : fullScreenKeys
        let keyWidth = keys.map(\.0.count).max() ?? 0
        for (key, does) in keys {
            lines.append(CLILine("  " + key.padding(toLength: keyWidth + 2, withPad: " ", startingAt: 0) + does))
        }
        lines += [.blank, CLILine("/help <command> says more about one command, for example /help tx.", .dim)]
        return lines.map { $0.printed(color: color) }.joined(separator: "\n")
    }
}
