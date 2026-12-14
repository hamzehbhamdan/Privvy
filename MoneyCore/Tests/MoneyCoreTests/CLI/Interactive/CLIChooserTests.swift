import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI chooser")
struct CLIChooserTests {
    private func w(_ s: String) -> Int { CLIScreenText.width(s) }
    private let title = "Welcome to finances. How should it look?"
    private let hint = "←→ switch · Enter choose · change it later with /look"

    // MARK: Keys

    @Test func startsOnInlineAndArrowsSwitch() {
        var c = CLIChooser()
        #expect(c.highlighted == .inline)
        for key in [CLIKey.right, .left, .down, .up] {
            let before = c.highlighted
            #expect(c.handle(key) == .switched)
            #expect(c.highlighted != before)
        }
        #expect(c.highlighted == .inline)
        _ = c.handle(.right)
        #expect(c.highlighted == .full)
    }

    @Test func enterChoosesTheHighlightedLook() {
        var c = CLIChooser()
        #expect(c.handle(.enter) == .chose(.inline))
        _ = c.handle(.right)
        #expect(c.handle(.enter) == .chose(.full))
    }

    @Test func escapeAndCtrlCQuitAndOtherKeysDoNothing() {
        var c = CLIChooser()
        #expect(c.handle(.escape) == .quit)
        #expect(c.handle(.ctrl("c")) == .quit)
        #expect(c.handle(.char("x")) == .none)
        #expect(c.handle(.tab) == .none)
        #expect(c.highlighted == .inline)
    }

    // MARK: Frame

    @Test func fitsPreviewNeeds84By30() {
        #expect(CLIChooser.fitsPreview(width: 84, height: 30))
        #expect(!CLIChooser.fitsPreview(width: 83, height: 30))
        #expect(!CLIChooser.fitsPreview(width: 84, height: 29))
    }

    @Test func largeFrameHasTitleChoicesPreviewAndHint() {
        var c = CLIChooser()
        for look in CLILook.allCases {
            if look == .full { _ = c.handle(.right) }
            let f = c.frame(step: 0, width: 100, height: 40, color: false)
            #expect(f.cursorRow == nil && f.cursorColumn == nil)
            #expect(f.lines.count == 1 + 1 + 1 + 1 + 21 + 1 + 1)
            #expect(f.lines[0] == title)
            #expect(f.lines[1] == "")
            let other = look == .inline ? CLILook.full : .inline
            #expect(f.lines[2].contains("❯ " + look.title))
            #expect(!f.lines[2].contains("❯ " + other.title))
            #expect(f.lines[2].contains(other.title))
            #expect(f.lines[3] == "")
            #expect(f.lines[4].contains("╭") && f.lines[4].contains("╮"))
            #expect(f.lines[24].contains("╰") && f.lines[24].contains("╯"))
            for row in 5 ... 23 { #expect(f.lines[row].contains("│")) }
            #expect(f.lines[25] == "")
            #expect(f.lines[26].contains(hint))
            #expect(!f.lines.joined().contains("Try each one below"))
            for line in f.lines { #expect(w(line) <= 100) }
        }
    }

    @Test func previewBoxIsTheDemoScreenInsideABorder() {
        let c = CLIChooser()
        let f = c.frame(step: 44, width: 84, height: 30, color: false)
        let demo = CLIDemo.screen(.inline, step: 44, color: false)
        #expect(f.lines.count == 27)
        let box = Array(f.lines[4 ... 24])
        #expect(box.count == 21)
        for line in box { #expect(w(line.trimmingCharacters(in: .whitespaces)) == 82) }
        for (i, row) in demo.enumerated() {
            #expect(box[i + 1].contains("│ " + row + " │"))
        }
        for line in f.lines { #expect(w(line) <= 84) }
    }

    @Test func stepWrapsAroundTheDemoLength() {
        let c = CLIChooser()
        let n = CLIDemo.steps(.inline)
        #expect(c.frame(step: n + 3, width: 90, height: 30, color: false)
            == c.frame(step: 3, width: 90, height: 30, color: false))
    }

    @Test(arguments: [(83, 30), (84, 29), (80, 24), (40, 10)])
    func smallFrameHasNoPreview(size: (Int, Int)) {
        let (width, height) = size
        let c = CLIChooser()
        for color in [false, true] {
            let f = c.frame(step: 5, width: width, height: height, color: color)
            #expect(f.cursorRow == nil)
            #expect(f.lines.count == 8)
            if !color { #expect(f.lines[0] == CLIScreenText.clip(title, to: width)) }
            #expect(f.lines[1] == "")
            #expect(f.lines[2].contains("❯ " + CLILook.inline.title))
            #expect(f.lines[3].contains("Answers print in place") || width < 60)
            #expect(f.lines[4].contains(CLILook.full.title))
            #expect(f.lines[6] == "")
            #expect(f.lines[7].contains("←→ switch") || width < 60)
            #expect(!f.lines.joined().contains("╭"))
            for line in f.lines { #expect(w(line) <= width) }
        }
    }

    @Test func smallFrameDescriptionsAreOneLineEach() {
        var c = CLIChooser()
        let f = c.frame(step: 0, width: 80, height: 24, color: false)
        #expect(f.lines[2].contains("❯ Inline, like Claude Code"))
        #expect(f.lines[3].contains("Answers print in place, with a box to type in, like Claude Code."))
        #expect(f.lines[4].contains("  Full screen") && !f.lines[4].contains("❯"))
        #expect(f.lines[5].contains("A full-window dashboard with a list of views and an Ask box."))
        #expect(f.lines[6] == "")
        _ = c.handle(.right)
        let g = c.frame(step: 0, width: 80, height: 24, color: false)
        #expect(g.lines[4].contains("❯ Full screen"))
        #expect(f.lines.last?.contains(hint) == true)
    }

    @Test func colourOffHasNoEscapeAndColourOnHighlightsBold() {
        let c = CLIChooser()
        for size in [(100, 40), (60, 20)] {
            let off = c.frame(step: 3, width: size.0, height: size.1, color: false)
            #expect(!off.lines.joined().contains("\u{1B}"))
            let on = c.frame(step: 3, width: size.0, height: size.1, color: true)
            #expect(on.lines.joined().contains("\u{1B}["))
            for line in on.lines { #expect(w(line) <= size.0) }
        }
    }

    // MARK: Demo

    @Test func everyScreenOfBothLooksIs19LinesOf78() {
        for look in CLILook.allCases {
            #expect(CLIDemo.steps(look) > 10)
            for step in 0 ..< CLIDemo.steps(look) {
                for color in [false, true] {
                    let screen = CLIDemo.screen(look, step: step, color: color)
                    #expect(screen.count == 19, "\(look) step \(step)")
                    for line in screen { #expect(w(line) == 78, "\(look) step \(step): \(line)") }
                    if !color { #expect(!screen.joined().contains("\u{1B}")) }
                }
            }
        }
    }

    /// The mock's timing, as (how many steps, milliseconds each), phase by phase.
    private static let inlineTiming: [(Int, Int)] = [
        (1, 1000), (32, 45), (11, 120), (1, 1600), (2, 350), (1, 1000), (1, 2300), (3, 300), (1, 800), (1, 1300),
        (1, 1000), (1, 1700), (1, 2800),
    ]
    private static let fullTiming: [(Int, Int)] = [
        (1, 1500), (1, 1100), (1, 1300), (1, 1100), (1, 1900), (1, 700), (1, 700), (1, 500), (32, 45), (11, 120),
        (1, 2200), (1, 600), (1, 1300), (1, 1000), (1, 1600), (1, 2800),
    ]

    @Test func everyDelayMatchesTheMocksTiming() {
        for (look, timing) in [(CLILook.inline, Self.inlineTiming), (.full, Self.fullTiming)] {
            let expected = timing.flatMap { Array(repeating: $0.1, count: $0.0) }
            #expect(CLIDemo.steps(look) == expected.count)
            for (step, ms) in expected.enumerated() {
                #expect(CLIDemo.delay(look, step: step) == .milliseconds(ms), "\(look) step \(step)")
            }
        }
    }

    @Test func inlineDemoTypesAnswersShowsBudgetAndSavesASetting() {
        let screens = (0 ..< CLIDemo.steps(.inline)).map { CLIDemo.screen(.inline, step: $0, color: false).joined(separator: "\n") }
        #expect(screens.contains { $0.contains("› how much did I spend la") })
        #expect(screens.contains { $0.contains("Thinking…") })
        #expect(screens.contains { $0.contains("You spent $1,284.62 in November, across 37 purchases.") })
        #expect(screens.contains { $0.contains("$787.60") && $0.contains("$35.80") && $0.contains("Groceries") })
        #expect(screens.contains { $0.contains("Touch ID: touch the sensor on your Mac to save") })
        let last = screens[screens.count - 1]
        #expect(last.contains("7 days"))
        #expect(screens.contains { $0.contains("‹ 24 hours ›") })
        #expect(screens.contains { $0.contains("‹ 7 days ›") })
        #expect(screens.allSatisfy { !$0.contains("Try each one below") })
        #expect(screens.contains { $0.contains("Unlocked until 3:14 AM · Apple Intelligence · / for commands") })
    }

    @Test func fullDemoMovesDownTheViewsAsksAndSavesASetting() {
        let screens = (0 ..< CLIDemo.steps(.full)).map { CLIDemo.screen(.full, step: $0, color: false).joined(separator: "\n") }
        #expect(screens.contains { $0.contains("▸ Spending") && $0.contains("Spending by category") })
        #expect(screens.contains { $0.contains("▸ Summary") })
        #expect(screens.contains { $0.contains("▸ Budget") })
        #expect(screens.contains { $0.contains("▸ Ask") && $0.contains("You spent $1,284.62 in November") })
        #expect(screens.contains { $0.contains("▸ Settings") && $0.contains("‹ 7 days ›") })
        #expect(screens.contains { $0.contains("Unlocked until 3:14 AM") })
        #expect(screens.last!.contains("7 days"))
    }

    @Test func demoTablesAreTheRealRendererWithMadeUpNumbers() {
        let spending = CLIDemo.screen(.full, step: 3, color: false).joined(separator: "\n")
        #expect(spending.contains("Spending by category, December 2026") && spending.contains("$213.40")
            && spending.contains("Total") && spending.contains("$1,212.40"))
        let budget = CLIDemo.screen(.inline, step: 48, color: false).joined(separator: "\n")
        #expect(budget.contains("› /budget") && budget.contains("Safe per day") && budget.contains("$35.80")
            && budget.contains("Days left") && budget.contains("22") && budget.contains("-$32.10")
            && budget.contains("Over pace") && budget.contains("On track"))
        let summary = CLIDemo.screen(.full, step: 0, color: false).joined(separator: "\n")
        #expect(summary.contains("$23,580.12") && summary.contains("Rent") && summary.contains("▸ Summary"))
        #expect(CLIDemo.screen(.inline, step: 1, color: false).joined().contains("› h"))
    }

    // MARK: Equality with the real frames

    private let budgetNow = Date(timeIntervalSince1970: 1_796_839_200)

    private func fullWith(_ configure: (inout CLIFullScreen) -> Void) -> [String] {
        var f = CLIFullScreen()
        f.title = "Finances · made-up numbers"
        f.lockText = "Unlocked until 3:14 AM"
        configure(&f)
        return f.frame(width: 78, height: 19, color: false, enforceMinimum: false).lines
    }

    private func budgetPane() -> [String] {
        CLIFormat.render(.budget(CLIDemo.Script.budget), as: .table, locale: CLIDemo.Script.locale,
                         now: CLIDemo.Script.now, timeZone: CLIDemo.Script.timeZone, width: 59)
            .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { " " + $0 }
    }

    @Test func inlineStepsEndInTheRealInlineFrame() {
        let status = CLIStatusLine.text(CLIDemo.Script.status, running: true, activity: .ready,
                                        now: CLIDemo.Script.statusNow, timeZone: CLIDemo.Script.timeZone,
                                        locale: CLIDemo.Script.locale)
            .replacingOccurrences(of: "\u{202F}", with: " ")
        var typing = CLIInlineScreen()
        typing.editor.set("how much")
        typing.status = status
        let screen = CLIDemo.screen(.inline, step: 8, color: false)
        #expect(Array(screen[3 ..< 7]) == typing.frame(width: 78, color: false).lines.map { CLIScreenText.pad($0, to: 78) })

        var picking = CLIInlineScreen()
        picking.picker = CLISettingsPicker(CLIDemo.Script.settings, row: .unlockFor)
        _ = picking.picker?.handle(.right)
        picking.status = CLIStatusLine.text(CLIDemo.Script.status, running: true, activity: .note("Touch ID: touch the sensor on your Mac to save"),
                                            now: CLIDemo.Script.statusNow, timeZone: CLIDemo.Script.timeZone,
                                            locale: CLIDemo.Script.locale)
        let touch = CLIDemo.screen(.inline, step: 55, color: false)
        #expect(Array(touch.suffix(7)) == picking.frame(width: 78, color: false).lines.map { CLIScreenText.pad($0, to: 78) })
    }

    @Test func fullStepsAreTheRealFullFrame() {
        // Step 6: Budget, its pane open and scrolled one line.
        #expect(CLIDemo.screen(.full, step: 6, color: false) == fullWith {
            $0.selected = 4; $0.focus = .pane; $0.scroll = 1; $0.content = budgetPane()
        })
        // Step 20: typing in the Ask box over the scrolled Budget.
        #expect(CLIDemo.screen(.full, step: 20, color: false) == fullWith {
            $0.selected = 4; $0.focus = .ask; $0.scroll = 1; $0.content = budgetPane()
            $0.editor.set(String(CLIDemo.Script.question.prefix(13)))
        })
        // Step 45: thinking in the Ask view (spinner frame 5).
        #expect(CLIDemo.screen(.full, step: 45, color: false) == fullWith {
            $0.selected = 9; $0.focus = .ask; $0.activity = .working(spin: 5)
            $0.content = [" › " + CLIDemo.Script.question]
        })
    }

    // MARK: Full-screen phases

    @Test func fullAskTypingThinkingAndSavedPhases() {
        let text = { (step: Int) in CLIDemo.screen(.full, step: step, color: false).joined(separator: "\n") }
        // Ask: focus moves to the box (step 7), then one character per step.
        #expect(text(7).contains("Enter asks · Esc goes back to the list"))
        for n in [1, 13, 32] {
            let line = CLIDemo.screen(.full, step: 7 + n, color: false)[16]
            #expect(line.hasPrefix("│ › " + String(CLIDemo.Script.question.prefix(n))), "typed \(n)")
        }
        // Thinking: Ask view, one spinner frame per step.
        for step in 40 ... 50 {
            let t = text(step)
            #expect(t.contains("▸ Ask") && t.contains("Thinking…  Esc stops it"), "step \(step)")
            #expect(t.contains(String(CLIStatusLine.spinnerFrames[(step - 40) % 10]) + " Thinking…"))
        }
        #expect(text(51).contains("You spent $1,284.62 in November, across 37 purchases."))
        #expect(!text(51).contains("Thinking"))
        // Settings: opens, changes, waits for Touch ID, saves.
        #expect(text(53).contains("‹ 24 hours ›") && text(53).contains("▸ Settings"))
        #expect(text(54).contains("‹ 7 days ›"))
        #expect(text(55).contains("Touch ID: touch the sensor on your Mac to save"))
        #expect(text(56).contains("Saved: CLI unlock lasts 7 days.") && text(56).contains("‹ 7 days ›"))
    }

    @Test func fullBudgetShowsTheOverPaceRowOnlyAfterTheScroll() {
        let before = CLIDemo.screen(.full, step: 5, color: false).joined(separator: "\n")
        let after = CLIDemo.screen(.full, step: 6, color: false).joined(separator: "\n")
        #expect(!before.contains("Shopping"))
        #expect(after.contains("Shopping") && after.contains("-$32.10") && after.contains("Over pace"))
        // Every Budget step keeps the Status column of its table.
        #expect(before.contains("Status"))
    }

    @Test func madeUpFiguresAgree() {
        let spending = CLIDemo.screen(.full, step: 3, color: false).joined(separator: "\n")
        #expect(spending.contains("$1,284.62"))          // last month's total is November's, as the answer says
        #expect(spending.contains("$1,212.40"))
        #expect(CLIDemo.Script.transactions.matched != 37)
        let header = CLIDemo.screen(.inline, step: 0, color: false)[1]
        #expect(header.contains("$23,580") && header.contains("$788") && header.contains("$36/day")
            && header.contains("Rent due Dec 14"))
    }

    // MARK: Golden frames (colour off)

    @Test func goldenChooserAtTheAnswerStep() {
        let lines = CLIChooser().frame(step: 44, width: 84, height: 30, color: false).lines
        let expected: [String] = [
            "Welcome to finances. How should it look?",
            "",
            "  ❯ Inline, like Claude Code        Full screen ",
            "",
            " ╭─ Preview ──────────────────────────────────────────────────────────────────────╮",
            " │ ✻ Finances  made-up numbers                                                    │",
            " │   Net worth $23,580 · Free to spend $788 · $36/day · Rent due Dec 14           │",
            " │                                                                                │",
            " │ › how much did I spend last month?                                             │",
            " │ You spent $1,284.62 in November, across 37 purchases.                          │",
            " │                                                                                │",
            " │ Sources                                                                        │",
            " │   - All spending: Nov 1–30 · 37 purchases ($1,284.62)                          │",
            " │                                                                                │",
            " │ Answered by computing from your data.                                          │",
            " │                                                                                │",
            " │ ╭────────────────────────────────────────────────────────────────────────────╮ │",
            " │ │ ›                                                                          │ │",
            " │ ╰────────────────────────────────────────────────────────────────────────────╯ │",
            " │   Unlocked until 3:14 AM · Apple Intelligence · / for commands                 │",
            " │                                                                                │",
            " │                                                                                │",
            " │                                                                                │",
            " │                                                                                │",
            " ╰────────────────────────────────────────────────────────────────────────────────╯",
            "",
            "  ←→ switch · Enter choose · change it later with /look",
        ]
        #expect(lines == expected)
    }

    @Test func goldenFullBudgetAfterTheScroll() {
        let expected: [String] = [
            "┌────────────────────────────────────────────────────────────────────────────┐",
            "│ Finances · made-up numbers                          Unlocked until 3:14 AM │",
            "├───────────────┬────────────────────────────────────────────────────────────┤",
            "│  Summary      │ Plan           $2,000.00                                   │",
            "│  Accounts     │ Spent          $1,212.40                                   │",
            "│  Transactions │ Bills due      $0.00                                       │",
            "│  Spending     │ Free to spend  $787.60                                     │",
            "│▸ Budget       │ Safe per day   $35.80                                      │",
            "│  Bills        │ Status         On track                                    │",
            "│  Net worth    │ Days left      22                                          │",
            "│  Cash flow    │                                                            │",
            "│  Investments  │ Category          Target    Spent     Left  Status         │",
            "│  Ask          │ Groceries        $300.00  $213.40   $86.60  On track       │",
            "│  Settings     │ Drinks & dining   $80.00   $64.20   $15.80  Close          │",
            "│               │ Shopping          $60.00   $92.10  -$32.10  Over pace      │",
            "├───────────────┴────────────────────────────────────────────────────────────┤",
            "│ › Ask anything…                                                            │",
            "└────────────────────────────────────────────────────────────────────────────┘",
            "  ↑↓ PgUp PgDn scroll · ← back to the list                                    ",
        ]
        #expect(CLIDemo.screen(.full, step: 6, color: false) == expected)
    }

    @Test func fullDemoScreenFitsWithoutTheMinimumSizeCheck() {
        var s = CLIFullScreen()
        #expect(s.frame(width: 78, height: 19, color: false).lines.count == 1)   // the public one still refuses
        #expect(s.frame(width: 78, height: 19, color: false, enforceMinimum: false).lines.count == 19)
        s.selected = 2
        #expect(s.frame(width: 80, height: 20, color: false, enforceMinimum: true)
            == s.frame(width: 80, height: 20, color: false))
    }
}
