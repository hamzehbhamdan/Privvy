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

    @Test func everyDelayIsPositive() {
        for look in CLILook.allCases {
            for step in 0 ..< CLIDemo.steps(look) { #expect(CLIDemo.delay(look, step: step) > .zero) }
        }
        #expect(CLIDemo.delay(.inline, step: 0) == .milliseconds(1000))
        #expect(CLIDemo.delay(.inline, step: 1) == .milliseconds(45))
        #expect(CLIDemo.delay(.full, step: 0) == .milliseconds(1500))
        #expect(CLIDemo.delay(.full, step: CLIDemo.steps(.full) - 1) == .milliseconds(2800))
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

    @Test func fullDemoScreenFitsWithoutTheMinimumSizeCheck() {
        var s = CLIFullScreen()
        #expect(s.frame(width: 78, height: 19, color: false).lines.count == 1)   // the public one still refuses
        #expect(s.frame(width: 78, height: 19, color: false, enforceMinimum: false).lines.count == 19)
        s.selected = 2
        #expect(s.frame(width: 80, height: 20, color: false, enforceMinimum: true)
            == s.frame(width: 80, height: 20, color: false))
    }
}
