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
}
