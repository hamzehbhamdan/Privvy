import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI full screen")
struct CLIFullScreenTests {
    private func w(_ s: String) -> Int { CLIScreenText.width(s) }
    private let tooSmall = "Make this window at least 80 × 20, or switch to Inline with /look."

    private func settingsPicker() -> CLISettingsPicker {
        CLISettingsPicker(CLISettings(access: "read", unlockFor: "24h", lockAfter: "5m", saveQuestions: true))
    }

    private func sample() -> CLIFullScreen {
        var s = CLIFullScreen()
        s.title = "Finances · test profile"
        s.lockText = "Unlocked until 3:14 AM"
        s.selected = 3
        s.content = (1 ... 40).map { "line \($0)" }
        return s
    }

    private func type(_ s: inout CLIFullScreen, _ text: String, height: Int = 30) {
        for c in text { _ = s.handle(.char(c), height: height) }
    }

    // MARK: Frame

    @Test(arguments: [(80, 20), (100, 30), (120, 40)])
    func everyLineIsExactlyTheWidth(size: (Int, Int)) {
        let (width, height) = size
        let s = sample()
        for color in [false, true] {
            let f = s.frame(width: width, height: height, color: color)
            #expect(f.lines.count == height)
            for line in f.lines { #expect(w(line) == width) }
            #expect(f.lines[0].contains("┌") && f.lines[0].contains("┐"))
            #expect(f.lines[2].contains("┬"))
            #expect(f.lines[height - 4].contains("┴"))
            #expect(f.lines[height - 2].contains("└") && f.lines[height - 2].contains("┘"))
        }
    }

    @Test func noEscapesWithoutColor() {
        let s = sample()
        #expect(!s.frame(width: 80, height: 20, color: false).lines.joined().contains("\u{1B}"))
        #expect(s.frame(width: 80, height: 20, color: true).lines.joined().contains("\u{1B}["))
    }

    @Test func leftColumnIs15WideAndMarksTheSelection() {
        let f = sample().frame(width: 100, height: 30, color: false)
        let views = CLIFullScreen.views
        #expect(f.lines[2] == "├" + String(repeating: "─", count: 15) + "┬" + String(repeating: "─", count: 82) + "┤")
        for (i, name) in views.enumerated() {
            let row = Array(f.lines[3 + i])
            #expect(row[0] == "│" && row[16] == "│")
            let left = String(row[1 ..< 16])
            #expect(left == (i == 3 ? "▸ " : "  ") + name.padding(toLength: 13, withPad: " ", startingAt: 0))
        }
        // Rows past the last view have an empty left column.
        let blank = Array(f.lines[3 + views.count])
        #expect(String(blank[1 ..< 16]) == String(repeating: " ", count: 15))
    }

    @Test func titleLeftLockTextRight() {
        let line = sample().frame(width: 100, height: 30, color: false).lines[1]
        #expect(line.hasPrefix("│ Finances · test profile"))
        #expect(line.hasSuffix("Unlocked until 3:14 AM │"))
        var plain = sample()
        plain.title = "Finances"
        #expect(plain.frame(width: 100, height: 30, color: false).lines[1].hasPrefix("│ Finances "))
    }

    @Test func titleIsBoldAndLockTextDimWithColor() {
        let line = sample().frame(width: 100, height: 30, color: true).lines[1]
        #expect(line.contains("\u{1B}[1mFinances\u{1B}[0m"))
        #expect(line.contains("\u{1B}[2mUnlocked until 3:14 AM\u{1B}[0m"))
    }

    @Test func askRowBottomBorderAndHintAreTheLastThreeLines() {
        let f = sample().frame(width: 100, height: 30, color: false)
        #expect(f.lines[27].hasPrefix("│ › Ask anything…"))
        #expect(f.lines[27].hasSuffix("│"))
        #expect(f.lines[28] == "└" + String(repeating: "─", count: 98) + "┘")
        #expect(f.lines[29] == "  ↑↓ move · Enter open · Tab to Ask · q quit".padding(toLength: 100, withPad: " ", startingAt: 0))
    }

    @Test func contentShowsFromScrollAndWideLinesAreCut() {
        var s = sample()
        s.content = ["short", String(repeating: "x", count: 200)] + (3 ... 40).map { "line \($0)" }
        let f0 = s.frame(width: 100, height: 30, color: false)
        let pane0 = Array(f0.lines[3])
        #expect(String(pane0[17 ..< 22]) == "short")
        let wide = f0.lines[4]
        #expect(wide.contains("…") && w(wide) == 100)
        #expect(Array(wide)[99] == "│" && Array(wide)[98] == "…")
    }

    @Test func scrolledRowsStartAtScrollIndex() {
        var s = sample()
        s.scroll = 4
        let f = s.frame(width: 100, height: 30, color: false)
        #expect(f.lines[3].contains("line 5"))
        #expect(f.lines[3 + 22].contains("line 27"))
    }

    @Test func rowsPastTheContentAreBlank() {
        var s = sample()
        s.content = ["only"]
        let f = s.frame(width: 100, height: 30, color: false)
        #expect(f.lines[4].hasSuffix(String(repeating: " ", count: 82) + "│"))
    }

    @Test(arguments: [(79, 30), (100, 19), (40, 10)])
    func tooSmallIsTheSingleMessage(size: (Int, Int)) {
        let f = sample().frame(width: size.0, height: size.1, color: true)
        #expect(f.lines.count == 1)
        #expect(f.lines[0] == CLIScreenText.clip(tooSmall, to: size.0))
        #expect(f.cursorRow == nil && f.cursorColumn == nil)
        #expect(!f.lines[0].contains("\u{1B}"))
    }

    @Test func tooSmallMessageIsExactWhenItFits() {
        #expect(sample().frame(width: 79, height: 30, color: false).lines == [tooSmall])
    }

    @Test func selectionIsHighlightedOnlyWhenTheListHasFocus() {
        var s = sample()
        let focused = s.frame(width: 100, height: 30, color: true).lines[6]
        #expect(focused.contains("\u{1B}[1m▸ Spending"))
        s.focus = .pane
        let dimmed = s.frame(width: 100, height: 30, color: true).lines[6]
        #expect(dimmed.contains("\u{1B}[2m▸ Spending"))
    }

    // MARK: Hints and activity

    @Test func hintRowPerFocus() {
        var s = sample()
        func hint() -> String {
            s.frame(width: 100, height: 30, color: false).lines[29].trimmingCharacters(in: .whitespaces)
        }
        #expect(hint() == "↑↓ move · Enter open · Tab to Ask · q quit")
        s.focus = .ask
        #expect(hint() == "Enter asks · Esc goes back to the list")
        s.focus = .pane
        #expect(hint() == "↑↓ PgUp PgDn scroll · ← back to the list")
        s.selected = 10
        s.picker = settingsPicker()
        #expect(hint() == "↑↓ choose · ←→ change · Enter saves with Touch ID · Esc back")
        s.focus = .list
        #expect(hint() == "↑↓ move · Enter open · Tab to Ask · q quit")
    }

    @Test func activityTextReplacesTheHints() {
        var s = sample()
        func hint() -> String {
            s.frame(width: 100, height: 30, color: false).lines[29].trimmingCharacters(in: .whitespaces)
        }
        s.activity = .working(spin: 0)
        #expect(hint() == "⠋ Thinking…  Esc stops it")
        s.activity = .touchID
        #expect(hint() == "Waiting for Touch ID on your Mac…  Esc stops it")
        s.activity = .note("Stopped.")
        #expect(hint() == "Stopped.")
        s.activity = .ready
        #expect(hint().hasPrefix("↑↓ move"))
    }

    @Test func settingsViewShowsThePicker() {
        var s = sample()
        s.selected = 10
        s.picker = settingsPicker()
        let text = s.frame(width: 100, height: 30, color: false).lines.joined(separator: "\n")
        #expect(text.contains("CLI unlock lasts"))
        #expect(text.contains("❯ Access"))
        let p = settingsPicker()
        let labelWidth = CLISettingsPicker.Row.allCases.map { p.label($0).count }.max() ?? 0
        let label = p.label(.access).padding(toLength: labelWidth, withPad: " ", startingAt: 0)
        #expect(text.contains("❯ \(label)  ‹ \(p.value(.access)) ›"))
    }

    // MARK: Ask row and cursor

    /// A Transactions pane with an emoji merchant, a CJK lock text and a CJK question, at 80 columns (and at 60, as
    /// the chooser's demo draws it): every line is exactly the width in columns, and the cursor is after the text.
    @Test(arguments: [80, 60])
    func wideCharactersKeepTheFrameAndTheCursor(width: Int) {
        var s = sample()
        s.lockText = "漢字 Unlocked until 3:14 AM"
        let payload = CLIPayload.transactions(CLITransactions(
            demo: false, from: "2026-12-01", to: "2026-12-09", count: 2, matched: 2, truncated: false,
            spendingCents: 1_750, incomeCents: 0, transactions: [
                CLITransaction(id: "a", day: "2026-12-08", account: "Checking", accountID: "a",
                               merchant: "Joe's Café ☕☕", name: "JOE", amountCents: -500, category: "Dining",
                               categoryID: "c", pending: false, note: nil),
                CLITransaction(id: "b", day: "2026-12-07", account: "Checking", accountID: "a",
                               merchant: "Plain", name: "PLAIN", amountCents: -1_250, category: "Dining",
                               categoryID: "c", pending: false, note: nil),
            ]))
        let room = CLIFullScreen.paneWidth(width) - 1
        s.content = CLIFormat.render(payload, as: .table, locale: Locale(identifier: "en_US"), width: room)
            .split(separator: "\n").map(String.init)
        s.focus = .ask
        let question = "漢字 coffee ☕?"
        type(&s, question)
        for color in [false, true] {
            let f = s.frame(width: width, height: 20, color: color, enforceMinimum: false)
            for line in f.lines { #expect(CLIInlineScreenTests.columns(line) == width, "\(line)") }
            #expect(f.cursorColumn == 4 + CLIInlineScreenTests.columns(question))
        }
        // In the pane, the amounts of both rows end in the same column.
        let rows = s.content.filter { $0.hasPrefix("Dec") }
        #expect(rows.count == 2 && Set(rows.map(CLIInlineScreenTests.columns)).count == 1)
    }

    @Test func cursorIsInsideTheAskRowWhenAskIsFocused() {
        var s = sample()
        #expect(s.frame(width: 100, height: 30, color: false).cursorRow == nil)
        s.focus = .ask
        type(&s, "hello")
        let f = s.frame(width: 100, height: 30, color: false)
        #expect(f.cursorRow == 27)
        #expect(f.cursorColumn == 4 + 5)
        #expect(f.lines[27].hasPrefix("│ › hello"))
        #expect(!f.lines[27].contains("Ask anything"))
    }

    @Test func aTenThousandCharacterLineKeepsTheFrameAndCursorInside() {
        var s = sample()
        s.focus = .ask
        _ = s.handle(.paste(String(repeating: "abcdefghij", count: 1000)), height: 30)
        for color in [false, true] {
            let f = s.frame(width: 80, height: 20, color: color)
            for line in f.lines { #expect(w(line) == 80) }
            #expect(f.cursorRow == 17)
            let col = f.cursorColumn ?? -1
            #expect(col > 3 && col < 79)
        }
        _ = s.handle(.home, height: 20)
        let f = s.frame(width: 80, height: 20, color: false)
        #expect(f.cursorColumn == 4)
        #expect(w(f.lines[17]) == 80)
    }

    @Test func controlCharactersInTheAskBoxAreDrawnAsDots() {
        var s = sample()
        s.focus = .ask
        _ = s.handle(.char("a"), height: 30)
        _ = s.handle(.char("\u{1B}"), height: 30)
        _ = s.handle(.char("\u{202E}"), height: 30)
        _ = s.handle(.char("b"), height: 30)
        let f = s.frame(width: 100, height: 30, color: true)
        #expect(f.lines[27].contains("a··b"))
        #expect(!f.lines.joined().contains("\u{202E}"))
        #expect(f.cursorColumn == 4 + 4)
    }

    // MARK: Keys: list

    @Test func listArrowsShowViewsAndClampAtTheEnds() {
        var s = CLIFullScreen()
        #expect(s.handle(.up, height: 30) == .none)
        #expect(s.selected == 0)
        #expect(s.handle(.down, height: 30) == .show(1))
        #expect(s.selected == 1)
        #expect(s.handle(.up, height: 30) == .show(0))
        s.selected = CLIFullScreen.views.count - 1
        #expect(s.handle(.down, height: 30) == .none)
        #expect(s.selected == CLIFullScreen.views.count - 1)
    }

    @Test func movingResetsTheScroll() {
        var s = sample()
        s.scroll = 9
        _ = s.handle(.down, height: 30)
        #expect(s.scroll == 0)
    }

    @Test func quitAndRefresh() {
        var s = sample()
        #expect(s.handle(.char("q"), height: 30) == .quit)
        #expect(s.handle(.char("r"), height: 30) == .refresh)
        #expect(s.focus == .list)
    }

    @Test func rightAndEnterOpenThePane() {
        var s = sample()
        #expect(s.handle(.right, height: 30) == .none)
        #expect(s.focus == .pane)
        s.focus = .list
        #expect(s.handle(.enter, height: 30) == .none)
        #expect(s.focus == .pane)
    }

    @Test func tabMovesToAsk() {
        var s = sample()
        #expect(s.handle(.tab, height: 30) == .none)
        #expect(s.focus == .ask)
    }

    @Test func otherPrintableKeysGoToAskTyped() {
        for ch in ["t", " ", "/"] as [Character] {
            var s = sample()
            #expect(s.handle(.char(ch), height: 30) == .none)
            #expect(s.focus == .ask)
            #expect(s.editor.text == String(ch))
        }
    }

    /// What `/help` says of the list: `q` quits, `r` fetches again, and every other key typed (any letter, digit,
    /// `/`, b, Space, a capital Q or R) goes to the Ask box, typed there.
    @Test func fromTheListEveryKeyButQAndRGoesToAsk() {
        for scalar in UInt8(0x20) ... UInt8(0x7E) {
            let ch = Character(UnicodeScalar(scalar))
            var s = sample()
            let action = s.handle(.char(ch), height: 30)
            switch ch {
            case "q": #expect(action == .quit && s.focus == .list)
            case "r": #expect(action == .refresh && s.focus == .list)
            default:
                #expect(action == .none, "\(ch)")
                #expect(s.focus == .ask && s.editor.text == String(ch), "\(ch)")
            }
        }
    }

    /// In a view only b and Space (and the arrows and pages) do anything: a letter doesn't move to Ask or fetch.
    @Test func inAViewLettersDontGoToAsk() {
        for ch in ["t", "q", "r", "/"] as [Character] {
            var s = sample()
            s.focus = .pane
            #expect(s.handle(.char(ch), height: 30) == .none)
            #expect(s.focus == .pane && s.editor.text.isEmpty)
        }
        var s = sample()
        s.focus = .pane
        #expect(s.handle(.tab, height: 30) == .none)
        #expect(s.focus == .pane)
    }

    // MARK: Keys: pane

    @Test func paneScrollsAndClamps() {
        var s = sample()          // 40 lines, pane height 23 at height 30: max scroll 17
        s.focus = .pane
        #expect(s.handle(.up, height: 30) == .none)
        #expect(s.scroll == 0)
        _ = s.handle(.down, height: 30)
        #expect(s.scroll == 1)
        _ = s.handle(.pageDown, height: 30)
        #expect(s.scroll == 17)
        _ = s.handle(.down, height: 30)
        #expect(s.scroll == 17)
        _ = s.handle(.pageUp, height: 30)
        #expect(s.scroll == 0)
        _ = s.handle(.char(" "), height: 30)
        #expect(s.scroll == 17)
        _ = s.handle(.char("b"), height: 30)
        #expect(s.scroll == 0)
    }

    @Test func staleScrollIsClampedWhenTheContentShrinks() {
        var s = sample()          // pane height 23
        s.scroll = 17
        s.content = (1 ... 30).map { "row \($0)" }
        let f = s.frame(width: 100, height: 30, color: false)
        #expect(f.lines[3].contains("row 8"))
        #expect(f.lines[3 + 22].contains("row 30"))
        s.content = (1 ... 10).map { "row \($0)" }
        let short = s.frame(width: 100, height: 30, color: false)
        #expect(short.lines[3].contains("row 1"))
        #expect(short.lines[3 + 9].contains("row 10"))
    }

    @Test func shortContentNeverScrolls() {
        var s = sample()
        s.content = ["a", "b"]
        s.focus = .pane
        _ = s.handle(.down, height: 30)
        _ = s.handle(.pageDown, height: 30)
        #expect(s.scroll == 0)
    }

    @Test func leftAndEscapeLeaveThePane() {
        var s = sample()
        s.focus = .pane
        #expect(s.handle(.left, height: 30) == .none)
        #expect(s.focus == .list)
        s.focus = .pane
        #expect(s.handle(.escape, height: 30) == .none)
        #expect(s.focus == .list)
    }

    @Test func settingsPaneKeysGoToThePicker() {
        var s = sample()
        s.selected = 10
        s.picker = settingsPicker()
        s.focus = .pane
        #expect(s.handle(.down, height: 30) == .none)
        #expect(s.picker?.row == .unlockFor)
        #expect(s.handle(.right, height: 30) == .none)
        #expect(s.focus == .pane)
        let changed = s.picker!.choices(.unlockFor)[(s.picker!.choices(.unlockFor).firstIndex(of: "24h") ?? 0) + 1]
        #expect(s.handle(.enter, height: 30) == .saveSetting(key: "cli.unlock-for", value: changed))
        #expect(s.handle(.escape, height: 30) == .none)
        #expect(s.focus == .list)
        #expect(s.picker != nil)
    }

    // MARK: Keys: ask

    @Test func enterSubmitsTheTypedLine() {
        var s = sample()
        s.focus = .ask
        type(&s, "how much on food")
        #expect(s.handle(.enter, height: 30) == .submit("how much on food"))
        #expect(s.editor.text == "")
    }

    @Test func enterOnAnEmptyLineDoesNothing() {
        var s = sample()
        s.focus = .ask
        #expect(s.handle(.enter, height: 30) == .none)
        type(&s, "   ")
        #expect(s.handle(.enter, height: 30) == .none)
    }

    @Test func escapeInAskGoesBackToTheList() {
        var s = sample()
        s.focus = .ask
        #expect(s.handle(.escape, height: 30) == .none)
        #expect(s.focus == .list)
    }

    // MARK: Keys: activity

    @Test func escapeStopsWhileWorkingWhateverTheFocus() {
        for focus in [CLIFullScreen.Focus.list, .pane, .ask] {
            var s = sample()
            s.focus = focus
            s.activity = .working(spin: 2)
            #expect(s.handle(.escape, height: 30) == .stop)
            s.activity = .touchID
            #expect(s.handle(.escape, height: 30) == .stop)
        }
    }

    @Test func enterWhileWorkingDoesNothing() {
        var s = sample()
        s.focus = .ask
        type(&s, "next")
        s.activity = .working(spin: 0)
        #expect(s.handle(.enter, height: 30) == .none)
        #expect(s.editor.text == "next")
    }

    @Test func enterWhileWaitingForTouchIDDoesNothing() {
        var s = sample()
        s.focus = .ask
        type(&s, "next")
        s.activity = .touchID
        #expect(s.handle(.enter, height: 30) == .none)
        #expect(s.editor.text == "next")
        s.focus = .list
        #expect(s.handle(.enter, height: 30) == .none)
        #expect(s.focus == .list)
    }

    @Test func controlCInterruptsAlways() {
        for focus in [CLIFullScreen.Focus.list, .pane, .ask] {
            var s = sample()
            s.focus = focus
            #expect(s.handle(.ctrl("c"), height: 30) == .interrupt)
            s.activity = .working(spin: 0)
            #expect(s.handle(.ctrl("c"), height: 30) == .interrupt)
        }
    }

    // MARK: Views

    @Test func viewOpsMapViewsToSessionCommands() {
        #expect(CLIFullScreen.viewOps == [
            "Summary": "/summary", "Accounts": "/accounts", "Transactions": "/tx", "Spending": "/spending",
            "Budget": "/budget", "Bills": "/bills", "Net worth": "/networth", "Cash flow": "/cashflow",
            "Investments": "/investments",
        ])
        #expect(CLIFullScreen.viewOps["Ask"] == nil && CLIFullScreen.viewOps["Settings"] == nil)
        #expect(CLIFullScreen.views.count == 11)
    }

    @Test func tableCommandsFindTheirView() {
        #expect(CLIFullScreen.view(forCommand: "summary") == 0)
        #expect(CLIFullScreen.view(forCommand: "tx") == 2)
        #expect(CLIFullScreen.view(forCommand: "networth") == 6)
        #expect(CLIFullScreen.view(forCommand: "investments") == 8)
        #expect(CLIFullScreen.view(forCommand: "settings") == nil)
        #expect(CLIFullScreen.view(forCommand: "transactions") == nil)
        for (i, name) in CLIFullScreen.views.enumerated() {
            guard let command = CLIFullScreen.viewOps[name] else { continue }
            #expect(CLIFullScreen.view(forCommand: String(command.dropFirst())) == i)
        }
        #expect(CLIFullScreen.views[CLIFullScreen.askIndex] == "Ask")
        #expect(CLIFullScreen.views[CLIFullScreen.settingsIndex] == "Settings")
    }

    @Test(arguments: [(80, 20), (100, 30), (143, 41)])
    func thePaneIsWhatTheFrameLeavesForContent(size: (Int, Int)) {
        let (width, height) = size
        let pane = CLIFullScreen.paneWidth(width)
        let rows = CLIFullScreen.paneRows(height)
        #expect(pane == width - 18 && rows == height - 7)
        var s = CLIFullScreen()
        // A line exactly as wide as the pane shows whole; one more column is cut.
        s.content = (0 ..< rows).map { String(repeating: "\($0 % 10)", count: pane) }
        let f = s.frame(width: width, height: height, color: false)
        for i in 0 ..< rows { #expect(f.lines[3 + i].contains(s.content[i]) && !f.lines[3 + i].contains("…")) }
        s.content = [String(repeating: "x", count: pane + 1)]
        #expect(s.frame(width: width, height: height, color: false).lines[3].contains("…"))
    }

    // MARK: Shared helpers

    @Test func activityTextIsNilWhenReady() {
        #expect(CLIStatusLine.activityText(.ready) == nil)
        #expect(CLIStatusLine.activityText(.note("x")) == "x")
        #expect(CLIScreenText.drawable("\u{7}") == "·")
        #expect(CLIScreenText.drawable("a") == "a")
    }
}
