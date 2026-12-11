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
}
