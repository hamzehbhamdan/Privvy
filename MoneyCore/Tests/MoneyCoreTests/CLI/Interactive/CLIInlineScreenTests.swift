import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI inline screen")
struct CLIInlineScreenTests {
    private func type(_ s: inout CLIInlineScreen, _ text: String) {
        for c in text { _ = s.handle(.char(c)) }
    }

    private func picker() -> CLISettingsPicker {
        CLISettingsPicker(CLISettings(access: "read", unlockFor: "24h", lockAfter: "5m", saveQuestions: true))
    }

    private func w(_ s: String) -> Int { CLIScreenText.width(s) }

    @Test(arguments: [80, 100, 120, 30])
    func boxIsExactlyTheWidth(width: Int) {
        var s = CLIInlineScreen()
        type(&s, "/s")
        s.status = "Unlocked until 3:14 AM · Apple Intelligence · / for commands"
        for color in [false, true] {
            let f = s.frame(width: width, color: color)
            #expect(f.lines.count > 4)
            for line in f.lines[0 ..< 3] { #expect(w(line) == width) }
            for line in f.lines { #expect(w(line) <= width) }
            #expect(f.lines[0].contains("╭")); #expect(f.lines[2].contains("╯"))
            #expect(f.cursorRow == 1)
            #expect((f.cursorColumn ?? -1) > 0 && (f.cursorColumn ?? width) < width - 1)
        }
    }

    /// Columns counted by hand for these lines: the CJK characters and the emoji take two, everything else one.
    static func columns(_ s: String) -> Int {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .reduce(0) { $0 + ("漢字☕".contains($1) ? 2 : 1) }
    }

    /// A line with CJK and an emoji, at 80 and 60 columns: the box keeps its right border at the window's edge, and
    /// the cursor sits after the last character, counted in columns.
    @Test(arguments: [80, 60])
    func wideCharactersKeepTheBoxAndTheCursor(width: Int) {
        var s = CLIInlineScreen()
        let text = "Paid 漢字 for coffee ☕ at Joe's"
        type(&s, text)
        for color in [false, true] {
            let f = s.frame(width: width, color: color)
            for line in f.lines[0 ..< 3] { #expect(Self.columns(line) == width, "\(line)") }
            #expect(f.cursorColumn == 4 + Self.columns(text))
        }
        // Longer than the box: what shows still ends inside it, with the cursor at the end of the text.
        type(&s, String(repeating: " 漢字☕", count: 20))
        let f = s.frame(width: width, color: false)
        #expect(Self.columns(f.lines[1]) == width)
        #expect((f.cursorColumn ?? width) <= width - 2)
    }

    @Test func noEscapesWithoutColor() {
        var s = CLIInlineScreen()
        type(&s, "/s")
        #expect(!s.frame(width: 80, color: false).lines.joined().contains("\u{1B}"))
        #expect(s.frame(width: 80, color: true).lines.joined().contains("\u{1B}["))
    }

    @Test func menuShowsMatchesWithFirstHighlighted() {
        var s = CLIInlineScreen()
        type(&s, "/s")
        let names = CLISessionCommands.matches("/s").map(\.name)
        #expect(names == ["summary", "spending", "settings", "status"])
        var f = s.frame(width: 80, color: false)
        #expect(f.lines.count == 3 + names.count + 1)
        #expect(f.lines[3].hasPrefix("❯ /summary"))
        #expect(f.lines[4].hasPrefix("  /spending"))
        #expect(s.handle(.down) == .none)
        f = s.frame(width: 80, color: false)
        #expect(f.lines[3].hasPrefix("  /summary"))
        #expect(f.lines[4].hasPrefix("❯ /spending"))
        // clamped at both ends
        for _ in 0 ..< 10 { _ = s.handle(.down) }
        #expect(s.menuIndex == names.count - 1)
        for _ in 0 ..< 10 { _ = s.handle(.up) }
        #expect(s.menuIndex == 0)
        // colour marks the highlighted entry
        let c = s.frame(width: 80, color: true)
        #expect(c.lines[3].contains("\u{1B}[1m"))
    }

    @Test func tabAndEnterFillTheHighlightedEntry() {
        var s = CLIInlineScreen()
        type(&s, "/s")
        _ = s.handle(.down)
        #expect(s.handle(.tab) == .none)
        #expect(s.editor.text == "/spending ")
        #expect(s.menuIndex == 0)
        #expect(s.frame(width: 80, color: false).lines.count == 4)   // menu gone

        var t = CLIInlineScreen()
        type(&t, "/s")
        #expect(t.handle(.enter) == .none)
        #expect(t.editor.text == "/summary ")
    }

    @Test func enterOnAnExactCommandSubmitsIt() {
        var s = CLIInlineScreen()
        type(&s, "/quit")
        #expect(s.handle(.enter) == .submit("/quit"))
        #expect(s.editor.text.isEmpty)
    }

    @Test func escClosesTheMenuUntilTheTextChanges() {
        var s = CLIInlineScreen()
        type(&s, "/s")
        #expect(s.handle(.escape) == .none)
        #expect(s.frame(width: 80, color: false).lines.count == 4)
        // changing the text opens it again: "/st" matches only status
        type(&s, "t")
        #expect(s.frame(width: 80, color: false).lines.count == 3 + 1 + 1)
    }

    @Test func pickerShowsItsFourRowsInsteadOfTheMenu() {
        var s = CLIInlineScreen()
        type(&s, "/se")
        s.picker = picker()
        let f = s.frame(width: 80, color: false)
        #expect(f.lines.count == 3 + 4 + 1)
        #expect(f.lines[3].contains("Access"))
        #expect(f.lines[3].hasPrefix("❯"))
        #expect(f.lines[4].contains("CLI unlock lasts"))
        #expect(f.lines[5].contains("Lock Finances after"))
        #expect(f.lines[6].contains("Save CLI questions"))
        for line in f.lines { #expect(w(line) <= 80) }
    }

    @Test func pickerTakesTheKeys() {
        var s = CLIInlineScreen()
        s.picker = picker()
        #expect(s.handle(.down) == .none)
        #expect(s.picker?.row == .unlockFor)
        #expect(s.handle(.right) == .none)
        #expect(s.handle(.enter) == .saveSetting(key: "cli.unlock-for", value: "7d"))
        #expect(s.picker != nil)
        #expect(s.handle(.ctrl("c")) == .interrupt)
        #expect(s.handle(.escape) == .none)
        #expect(s.picker == nil)
    }

    @Test func aLongLineKeepsTheCursorInTheBox() {
        var s = CLIInlineScreen()
        _ = s.handle(.paste(String(repeating: "x", count: 10_000)))
        for width in [80, 30, 12] {
            let f = s.frame(width: width, color: false)
            for line in f.lines[0 ..< 3] { #expect(w(line) == width) }
            let col = f.cursorColumn ?? -1
            #expect(col > 0 && col < width - 1)
        }
        _ = s.handle(.home)
        let f = s.frame(width: 80, color: false)
        #expect(f.cursorColumn == 4)
    }

    @Test func veryNarrowWindowsStayInsideTheWidth() {
        var s = CLIInlineScreen()
        type(&s, "/s")
        for width in [0, 1, 5, 9, 10] {
            for line in s.frame(width: width, color: true).lines { #expect(w(line) <= width) }
        }
    }

    @Test func keys() {
        var s = CLIInlineScreen()
        #expect(s.handle(.ctrl("d")) == .endOfInput)
        type(&s, "how much")
        #expect(s.handle(.ctrl("d")) == .none)
        #expect(s.handle(.ctrl("c")) == .interrupt)
        #expect(s.handle(.enter) == .submit("how much"))
        #expect(s.handle(.escape) == .none)
    }

    @Test func whileWorking() {
        var s = CLIInlineScreen()
        s.activity = .working(spin: 2)
        type(&s, "next")
        #expect(s.editor.text == "next")
        #expect(s.handle(.enter) == .none)
        #expect(s.editor.text == "next")
        #expect(s.handle(.escape) == .stop)
        #expect(s.handle(.ctrl("c")) == .interrupt)
        s.activity = .touchID
        #expect(s.handle(.escape) == .stop)
        #expect(s.handle(.enter) == .none)
    }

    @Test func statusIsTheLastLine() {
        var s = CLIInlineScreen()
        s.status = "/ for commands"
        let f = s.frame(width: 80, color: false)
        #expect(f.lines.last?.trimmingCharacters(in: .whitespaces) == "/ for commands")
    }

    @Test func controlAndBidiCharactersAreNeverDrawn() {
        let nasty = "\u{1B}[31mhi\tthere\u{9B}x\u{202E}y\u{2066}z"
        for viaPaste in [false, true] {
            var s = CLIInlineScreen()
            if viaPaste { _ = s.handle(.paste(nasty)) } else { for c in nasty { _ = s.handle(.char(c)) } }
            for width in [80, 30, 12, 9, 5, 1] {
                for color in [false, true] {
                    let f = s.frame(width: width, color: color)
                    for line in f.lines { #expect(w(line) <= width) }
                    let all = f.lines.joined()
                    #expect(!all.contains("\u{9B}") && !all.contains("\u{202E}") && !all.contains("\u{2066}"))
                    #expect(!all.contains("\t") && !all.contains("\u{1B}[31m"))
                    if width >= 10 {
                        for line in f.lines[0 ..< 3] { #expect(w(line) == width) }
                        let col = f.cursorColumn ?? -1
                        #expect(col > 0 && col < width - 1)
                    }
                }
            }
        }
        var s = CLIInlineScreen()
        for c in "a\u{1B}b" { _ = s.handle(.char(c)) }
        #expect(s.frame(width: 80, color: false).lines[1].hasPrefix("│ › a·b"))
        #expect(s.frame(width: 80, color: false).cursorColumn == 7)
    }
}
