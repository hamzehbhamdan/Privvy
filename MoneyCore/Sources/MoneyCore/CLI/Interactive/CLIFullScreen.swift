// The Full-screen look as a pure model, like htop: a bordered frame with a title row, a list of views on the left, the
// chosen view's table on the right, an Ask box and a key-hint line. Keys in, actions out, a frame to draw. Drawing,
// fetching the tables and talking to the app are the session's job: it sets `content`, `picker`, `activity`,
// `lockText` and `title`, and acts on the actions.
import Foundation

public struct CLIFullScreen: Equatable, Sendable {
    public static let views = ["Summary", "Accounts", "Transactions", "Spending", "Budget", "Bills",
                               "Net worth", "Cash flow", "Investments", "Ask", "Settings"]
    /// The session command that fetches each view; Ask and Settings have none.
    public static let viewOps: [String: String] = [
        "Summary": "/summary", "Accounts": "/accounts", "Transactions": "/tx", "Spending": "/spending",
        "Budget": "/budget", "Bills": "/bills", "Net worth": "/networth", "Cash flow": "/cashflow",
        "Investments": "/investments",
    ]

    public enum Focus: Equatable, Sendable { case list, pane, ask }
    public enum Action: Equatable, Sendable {
        case none, show(Int), refresh, submit(String), stop, interrupt, quit, saveSetting(key: String, value: String)
    }

    public var selected = 0
    public var focus = Focus.list
    /// The selected view's rendered lines.
    public var content: [String] = []
    public var scroll = 0
    public var editor = CLILineEditor()
    public var picker: CLISettingsPicker?
    public var activity = CLIActivity.ready
    /// "Finances", or "Finances · test profile".
    public var title = "Finances"
    /// For example "Unlocked until 3:14 AM".
    public var lockText = ""

    public static let minimumWidth = 80
    public static let minimumHeight = 20
    static let tooSmallMessage = "Make this window at least 80 × 20, or switch to Inline with /look."
    private static let listWidth = 15
    /// Title row, its rule, the closing rule, the Ask row, the bottom border, the hint row and the top border.
    private static let chrome = 7
    public static let askIndex = views.count - 2
    public static let settingsIndex = views.count - 1

    /// The view a table command shows in (`tx` → Transactions); nil for any other command.
    public static func view(forCommand name: String) -> Int? {
        views.firstIndex { viewOps[$0] == "/" + name }
    }

    /// The columns the right-hand pane has for content at a window `width` (the border, the list and the rule
    /// taken off), and its rows at a window `height`.
    public static func paneWidth(_ width: Int) -> Int { width - 3 - listWidth }
    public static func paneRows(_ height: Int) -> Int { height - chrome }

    public init() {}

    private var busy: Bool {
        switch activity {
        case .working, .touchID: true
        case .ready, .note: false
        }
    }

    private var onSettingsWithPicker: Bool { picker != nil && selected == Self.settingsIndex }

    // MARK: Keys

    public mutating func handle(_ key: CLIKey, height: Int) -> Action {
        if key == .ctrl("c") { return .interrupt }
        if key == .escape, busy { return .stop }
        if key == .enter, busy { return .none }
        switch focus {
        case .list: return handleList(key)
        case .pane: return handlePane(key, height: height)
        case .ask: return handleAsk(key)
        }
    }

    private mutating func handleList(_ key: CLIKey) -> Action {
        switch key {
        case .up, .down:
            let to = selected + (key == .up ? -1 : 1)
            guard Self.views.indices.contains(to) else { return .none }
            selected = to
            scroll = 0
            return .show(to)
        case .right, .enter:
            focus = .pane
        case .tab:
            focus = .ask
        case .char("q"):
            return .quit
        case .char("r"):
            return .refresh
        case .char, .paste:
            focus = .ask
            _ = editor.handle(key)
        default: break
        }
        return .none
    }

    private mutating func handlePane(_ key: CLIKey, height: Int) -> Action {
        if onSettingsWithPicker, var p = picker {
            let outcome = p.handle(key)
            picker = p
            switch outcome {
            case .save(let key, let value): return .saveSetting(key: key, value: value)
            case .close: focus = .list
            case .none, .moved: break
            }
            return .none
        }
        let page = max(1, height - Self.chrome)
        switch key {
        case .up: scrollBy(-1, page)
        case .down: scrollBy(1, page)
        case .pageUp, .char("b"): scrollBy(-page, page)
        case .pageDown, .char(" "): scrollBy(page, page)
        case .left, .escape: focus = .list
        default: break
        }
        return .none
    }

    private mutating func scrollBy(_ delta: Int, _ page: Int) {
        scroll = max(0, min(max(0, content.count - page), scroll + delta))
    }

    private mutating func handleAsk(_ key: CLIKey) -> Action {
        if key == .escape { focus = .list; return .none }
        guard case .submit(let line) = editor.handle(key) else { return .none }
        return line.allSatisfy(\.isWhitespace) ? .none : .submit(line)
    }

    // MARK: Frame

    public func frame(width: Int, height: Int, color: Bool) -> CLIFrame {
        frame(width: width, height: height, color: color, enforceMinimum: true)
    }

    /// `enforceMinimum: false` draws at any size from 40 × 8 up: for the chooser's 78 × 19 demo, which is smaller than
    /// a real session may be.
    func frame(width: Int, height: Int, color: Bool, enforceMinimum: Bool) -> CLIFrame {
        guard enforceMinimum ? (width >= Self.minimumWidth && height >= Self.minimumHeight)
                : (width >= 40 && height >= 8) else {
            return CLIFrame(lines: [CLIScreenText.clip(Self.tooSmallMessage, to: width)])
        }
        func printed(_ spans: [CLISpan]) -> String { CLILine(spans: spans).printed(color: color) }
        func rule(_ n: Int) -> String { String(repeating: "─", count: n) }
        let rightWidth = Self.paneWidth(width)
        let rows = Self.paneRows(height)
        var lines: [String] = []

        lines.append("┌" + rule(width - 2) + "┐")

        // " │ title … lockText │": the lock text keeps its place on the right; the title gives way.
        let inner = width - 4
        let lockShown = String(lockText.map(CLIScreenText.drawable))
        let lockFit = CLIScreenText.clip(lockShown, to: inner)
        let lockWidth = CLIScreenText.width(lockFit)
        let titleShown = String(title.map(CLIScreenText.drawable))
        let titleRoom = max(0, inner - lockWidth - (lockWidth > 0 ? 1 : 0))
        var titleSpans = [CLISpan(titleShown)]
        if titleShown.hasPrefix("Finances") {
            titleSpans = [CLISpan("Finances", .bold), CLISpan(String(titleShown.dropFirst("Finances".count)))]
        }
        let titlePart = CLIScreenText.pad(printed(titleSpans), to: titleRoom)
        let gap = String(repeating: " ", count: inner - titleRoom - lockWidth)
        lines.append("│ " + titlePart + gap + printed([CLISpan(lockFit, .dim)]) + " │")

        lines.append("├" + rule(Self.listWidth) + "┬" + rule(rightWidth) + "┤")

        let pane = paneLines(rows: rows, width: rightWidth, color: color)
        for i in 0 ..< rows {
            var left = ""
            if i < Self.views.count {
                if i == selected {
                    left = printed([CLISpan("▸ " + Self.views[i], focus == .list ? .bold : .dim)])
                } else {
                    left = "  " + Self.views[i]
                }
            }
            lines.append("│" + CLIScreenText.pad(left, to: Self.listWidth) + "│"
                + CLIScreenText.pad(pane[i], to: rightWidth) + "│")
        }

        lines.append("├" + rule(Self.listWidth) + "┴" + rule(rightWidth) + "┤")

        // "│ › " takes four columns; one is kept free before the right border.
        let room = width - 6
        let chars = Array(editor.text).map(CLIScreenText.drawable)
        let start = max(0, editor.cursor - (room - 1))
        let shown = String(chars[start ..< min(chars.count, start + room)])
        let askSpans: [CLISpan]
        if shown.isEmpty, focus != .ask {
            askSpans = [CLISpan("Ask anything…", .dim)]
        } else {
            askSpans = [CLISpan(shown)]
        }
        let ask = "│ " + printed([CLISpan("›", .bold), CLISpan(" ")] + askSpans)
        lines.append(CLIScreenText.pad(ask, to: width - 1) + "│")
        let askRow = lines.count - 1

        lines.append("└" + rule(width - 2) + "┘")
        lines.append(CLIScreenText.pad(printed([CLISpan(hint, .dim)]), to: width))

        let typing = focus == .ask
        return CLIFrame(lines: lines, cursorRow: typing ? askRow : nil,
                        cursorColumn: typing ? 4 + editor.cursor - start : nil)
    }

    /// While busy or noting something, the hint row says so instead of how to use the keys.
    private var hint: String {
        if let text = CLIStatusLine.activityText(activity) { return "  " + text }
        switch focus {
        case .list: return "  ↑↓ move · Enter open · Tab to Ask · q quit"
        case .ask: return "  Enter asks · Esc goes back to the list"
        case .pane:
            return onSettingsWithPicker
                ? "  ↑↓ choose · ←→ change · Enter saves with Touch ID · Esc back"
                : "  ↑↓ PgUp PgDn scroll · ← back to the list"
        }
    }

    /// `rows` lines for the right side: the Settings picker when it's showing, else the content from `scroll`.
    private func paneLines(rows: Int, width: Int, color: Bool) -> [String] {
        var out: [String]
        if onSettingsWithPicker, let p = picker {
            out = [CLILine("Settings", .bold).printed(color: color), ""]
            let labelWidth = CLISettingsPicker.Row.allCases.map { p.label($0).count }.max() ?? 0
            for row in CLISettingsPicker.Row.allCases {
                let selected = row == p.row
                let label = p.label(row).padding(toLength: labelWidth, withPad: " ", startingAt: 0)
                let value = selected ? "‹ \(p.value(row)) ›" : p.value(row)
                out.append(CLILine((selected ? "❯ " : "  ") + label + "  " + value, selected ? .bold : nil)
                    .printed(color: color))
            }
        } else {
            // Clamped here too: the content can shrink (a refresh) while `scroll` still holds the old place.
            let from = max(0, min(scroll, content.count - rows))
            out = Array(content[from ..< min(content.count, from + rows)])
        }
        return (0 ..< rows).map { $0 < out.count ? out[$0] : "" }
    }
}
