import Testing
@testable import MoneyCore

@Suite("CLI shell words")
struct CLIShellWordsTests {
    @Test func plainWords() throws {
        #expect(try CLIShellWords.split("tx -n 5") == ["tx", "-n", "5"])
        #expect(try CLIShellWords.split("  a   b  ") == ["a", "b"])
        #expect(try CLIShellWords.split("") == [])
    }

    @Test func quotes() throws {
        #expect(try CLIShellWords.split("--merchant \"Corner Café\"") == ["--merchant", "Corner Café"])
        #expect(try CLIShellWords.split("'Corner Café'") == ["Corner Café"])
        #expect(try CLIShellWords.split("a\"b c\"d") == ["ab cd"])
        #expect(try CLIShellWords.split("\"say \\\"hi\\\"\"") == ["say \"hi\""])
        #expect(try CLIShellWords.split("'a\\b'") == ["a\\b"])
    }

    @Test func backslashSpace() throws {
        #expect(try CLIShellWords.split("a\\ b") == ["a b"])
    }

    @Test func emptyQuotesAreAWord() throws {
        #expect(try CLIShellWords.split("\"\"") == [""])
        #expect(try CLIShellWords.split("a '' b") == ["a", "", "b"])
    }

    @Test func openQuoteThrows() {
        #expect(throws: CLIUsageError("A quote isn't closed.")) { try CLIShellWords.split("a \"b") }
        #expect(throws: CLIUsageError("A quote isn't closed.")) { try CLIShellWords.split("'b") }
    }
}
