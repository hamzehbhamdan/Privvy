import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI screen text")
struct CLIScreenTextTests {
    @Test func widthIgnoresStyleCodes() {
        #expect(CLIScreenText.width("\u{1B}[1mabc\u{1B}[0m") == 3)
        #expect(CLIScreenText.width("plain") == 5)
        #expect(CLIScreenText.width("é…") == 2)
    }

    /// Terminal columns, by the wcwidth rules: marks and joiners take none; East Asian wide characters and emoji
    /// (a ZWJ family or a flag is one) take two.
    @Test func widthIsCountedInTerminalColumns() {
        let cases: [(String, Int)] = [
            ("a", 1), ("e\u{301}", 1), ("\u{301}", 0), ("\u{200D}", 0), ("\u{FE0F}", 0), ("漢", 2), ("Ａ", 2),
            ("한", 2), ("☕", 2), ("👨‍👩‍👧", 2), ("🇺🇸", 2), ("❤", 1), ("❤️", 2), ("1️⃣", 2), ("…", 1), ("─", 1),
            ("Joe's Café ☕", 13), ("\u{1B}[1m漢字\u{1B}[0m", 4),
        ]
        for (text, columns) in cases { #expect(CLIScreenText.width(text) == columns, "\(text)") }
    }

    /// Clipping, padding and wrapping count columns too: a wide character that doesn't fit isn't split.
    @Test func clipPadAndWrapCountColumns() {
        #expect(CLIScreenText.clip("漢字漢字", to: 5) == "漢字…")
        #expect(CLIScreenText.clip("漢字漢字", to: 4) == "漢…")
        #expect(CLIScreenText.pad("漢字漢字", to: 4) == "漢… ")
        #expect(CLIScreenText.pad("☕", to: 3) == "☕ ")
        #expect(CLIScreenText.wrap("漢字 漢字 漢字", to: 6) == ["漢字", "漢字", "漢字"])
        #expect(CLIScreenText.wrap("漢字漢字漢字", to: 5) == ["漢字", "漢字", "漢字"])
        #expect(CLIScreenText.wrap("☕ coffee ☕ coffee", to: 9) == ["☕ coffee", "☕ coffee"])
        // A row's description column is a column, not a Character count.
        #expect(CLIScreenText.reflow("  漢字  does a thing that wraps", to: 20) == ["  漢字  does a thing", "        that wraps"])
    }

    @Test func clipKeepsStylesBalanced() {
        #expect(CLIScreenText.clip("\u{1B}[1mabcdef\u{1B}[0m", to: 4) == "\u{1B}[1mabc…\u{1B}[0m")
        #expect(CLIScreenText.clip("abcdef", to: 4) == "abc…")
        #expect(CLIScreenText.clip("abc", to: 4) == "abc")
        #expect(CLIScreenText.clip("abcdef", to: 1) == "…")
        #expect(CLIScreenText.clip("abcdef", to: 0) == "")
        #expect(CLIScreenText.clip("\u{1B}[2mab\u{1B}[0mcdef", to: 4) == "\u{1B}[2mab\u{1B}[0mc…")
    }

    @Test func padFillsToWidth() {
        #expect(CLIScreenText.width(CLIScreenText.pad("abc", to: 10)) == 10)
        #expect(CLIScreenText.width(CLIScreenText.pad("\u{1B}[1mabc\u{1B}[0m", to: 10)) == 10)
        #expect(CLIScreenText.pad("abcdefgh", to: 5) == "abcd…")
    }

    // MARK: Wrapping

    private func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}[0m", with: "").replacingOccurrences(of: "\u{1B}[2m", with: "")
    }

    @Test func aLineThatFitsIsUnchanged() {
        #expect(CLIScreenText.wrap("short line", to: 20) == ["short line"])
        #expect(CLIScreenText.wrap("\u{1B}[2mdim\u{1B}[0m", to: 3) == ["\u{1B}[2mdim\u{1B}[0m"])
        #expect(CLIScreenText.wrap("", to: 10) == [""])
    }

    @Test func wrapsAtSpaces() {
        #expect(CLIScreenText.wrap("You spent $1,284.62 in November, across 37 purchases.", to: 20)
            == ["You spent $1,284.62", "in November, across", "37 purchases."])
    }

    @Test func aWordLongerThanTheWidthIsCut() {
        #expect(CLIScreenText.wrap("abcdefghij klm", to: 4) == ["abcd", "efgh", "ij", "klm"])
    }

    @Test func continuationLinesKeepTheIndent() {
        #expect(CLIScreenText.wrap("  - All spending: Nov 1–30 · 37 purchases", to: 20)
            == ["  - All spending:", "  Nov 1–30 · 37", "  purchases"])
    }

    @Test func aStyleOpenAtTheBreakIsClosedAndOpenedAgain() {
        let dim = "\u{1B}[2m", reset = "\u{1B}[0m"
        let lines = CLIScreenText.wrap(dim + "one two three four" + reset, to: 9)
        #expect(lines == [dim + "one two" + reset, dim + "three" + reset, dim + "four" + reset])
        let mixed = CLIScreenText.wrap("\u{1B}[1m› \u{1B}[0mhow much did I spend", to: 10)
        #expect(mixed.map(plain).map { $0.replacingOccurrences(of: "\u{1B}[1m", with: "") }
            == ["› how much", "did I", "spend"])
        #expect(mixed[0].hasPrefix("\u{1B}[1m›"))
        #expect(!mixed[1].contains("\u{1B}[1m"))
    }

    @Test(arguments: [1, 2, 5, 13, 40])
    func everyPieceFitsAndNothingIsLost(width: Int) {
        let text = "\u{1B}[2mSources\u{1B}[0m: the quick brown fox jumps over the lazy dog, twice — and then again."
        let lines = CLIScreenText.wrap(text, to: width)
        for line in lines { #expect(CLIScreenText.width(line) <= width) }
        let words = { (s: String) in plain(s).split(whereSeparator: \.isWhitespace).joined() }
        #expect(words(lines.joined(separator: " ")) == words(text))
    }

    // MARK: Reflow (help pages in the Full-screen pane)

    @Test func reflowJoinsAParagraphBeforeWrappingIt() {
        // The page's own line breaks inside a paragraph don't leave a short line behind.
        #expect(CLIScreenText.reflow("Leaves the session. So do `exit` or `quit` typed alone,\nand Ctrl-C twice.", to: 40)
            == ["Leaves the session. So do `exit` or", "`quit` typed alone, and Ctrl-C twice."])
        #expect(CLIScreenText.reflow("one two\nthree four", to: 40) == ["one two three four"])
    }

    @Test func reflowKeepsBlankLinesHeadingsAndRowsThatFit() {
        let page = "Usage: /tx [options]\n\nOptions:\n  -n N   Show up to N rows\n  --all  Show every match"
        #expect(CLIScreenText.reflow(page, to: 80) == page.components(separatedBy: "\n"))
    }

    @Test func aRowWrapsUnderItsDescription() {
        #expect(CLIScreenText.reflow("  Access    Read only or Off. Only Settings turns it on.", to: 40)
            == ["  Access    Read only or Off. Only", "            Settings turns it on."])
        // A description that starts past the middle hangs from the row's own indent instead.
        #expect(CLIScreenText.reflow("  --from yyyy-MM-dd, --to yyyy-MM-dd   Only this range of days", to: 50)
            == ["  --from yyyy-MM-dd, --to yyyy-MM-dd   Only this", "  range of days"])
    }

    /// Every session help page, in both looks, at the pane's widths and a terminal's: no line too wide, no word
    /// lost.
    @Test(arguments: [40, 61, 81, 100])
    func helpPagesReflowToThePane(width: Int) {
        let words = { (s: String) in plain(s).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        for look in CLILook.allCases {
            let pages = [CLISessionText.help(color: true, look: look)]
                + CLISessionCommands.menu.map { CLISessionText.help(topic: $0.name, color: false, look: look) }
            for page in pages {
                let lines = CLIScreenText.reflow(page, to: width)
                for line in lines { #expect(CLIScreenText.width(line) <= width, "\(line)") }
                #expect(words(lines.joined(separator: "\n")) == words(page))
            }
        }
    }
}
