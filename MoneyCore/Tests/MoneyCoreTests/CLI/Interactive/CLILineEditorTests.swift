import Testing
@testable import MoneyCore

@Suite("CLI line editor")
struct CLILineEditorTests {
    func typed(_ s: String) -> CLILineEditor {
        var e = CLILineEditor()
        for c in s { _ = e.handle(.char(c)) }
        return e
    }

    @Test func insertAtCursor() {
        var e = typed("ac")
        #expect(e.handle(.left) == .edited)
        _ = e.handle(.char("b"))
        #expect(e.text == "abc")
        #expect(e.cursor == 2)
    }

    @Test func movesAndEnds() {
        var e = typed("one two")
        _ = e.handle(.left); _ = e.handle(.right); _ = e.handle(.right)
        #expect(e.cursor == 7)
        _ = e.handle(.home); #expect(e.cursor == 0)
        _ = e.handle(.end); #expect(e.cursor == 7)
        _ = e.handle(.ctrl("a")); #expect(e.cursor == 0)
        _ = e.handle(.ctrl("e")); #expect(e.cursor == 7)
    }

    @Test func wordMoves() {
        var e = typed("one  two three")
        _ = e.handle(.wordLeft); #expect(e.cursor == 9)
        _ = e.handle(.wordLeft); #expect(e.cursor == 5)
        _ = e.handle(.wordRight); #expect(e.cursor == 8)
        _ = e.handle(.wordRight); #expect(e.cursor == 14)
        _ = e.handle(.wordRight); #expect(e.cursor == 14)
    }

    @Test func backspaceAndDelete() {
        var e = typed("abc")
        _ = e.handle(.backspace); #expect(e.text == "ab")
        _ = e.handle(.home)
        _ = e.handle(.backspace); #expect(e.text == "ab")
        _ = e.handle(.delete); #expect(e.text == "b")
        _ = e.handle(.end)
        _ = e.handle(.delete); #expect(e.text == "b")
    }

    @Test func killWordAndLine() {
        var e = typed("one two  ")
        _ = e.handle(.ctrl("w")); #expect(e.text == "one ")
        _ = e.handle(.ctrl("w")); #expect(e.text == "")
        e = typed("hello world")
        _ = e.handle(.wordLeft)
        _ = e.handle(.ctrl("u"))
        #expect(e.text == "world")
        #expect(e.cursor == 0)
    }

    @Test func pasteBecomesOneLine() {
        var e = CLILineEditor()
        #expect(e.handle(.paste("a\nb\r\nc")) == .edited)
        #expect(e.text == "a b c")
        #expect(e.cursor == 5)
    }

    /// A tab pasted from a spreadsheet or a table separates what's on either side: it becomes a space, where any
    /// other control character is dropped.
    @Test func pastedTabBecomesASpace() {
        var e = CLILineEditor()
        #expect(e.handle(.paste("Coffee\t4.50")) == .edited)
        #expect(e.text == "Coffee 4.50")
        _ = e.handle(.paste("\ta\t\tb\u{7}c\u{1B}d"))
        #expect(e.text == "Coffee 4.50 a  bcd")
        #expect(e.cursor == e.text.count)
    }

    @Test func bigPasteInsertsAll() {
        var e = typed("x")
        let big = String(repeating: "ab\n", count: 3334).prefix(10_000)
        _ = e.handle(.paste(String(big)))
        #expect(e.text.count == 10_001)
        #expect(e.cursor == 10_001)
        #expect(!e.text.contains("\n"))
    }

    @Test func enterSubmitsAndClears() {
        var e = typed("hi")
        #expect(e.handle(.enter) == .submit("hi"))
        #expect(e.text == "")
        #expect(e.cursor == 0)
    }

    @Test func historyWalk() {
        var e = CLILineEditor()
        for line in ["one", "two", "two", "three"] {
            e.set(line); _ = e.handle(.enter)
        }
        _ = e.handle(.enter) // empty submit isn't saved
        for c in "dra" { _ = e.handle(.char(c)) }
        _ = e.handle(.up); #expect(e.text == "three")
        _ = e.handle(.up); #expect(e.text == "two")
        _ = e.handle(.up); #expect(e.text == "one")
        _ = e.handle(.up); #expect(e.text == "one")
        #expect(e.cursor == 3)
        _ = e.handle(.down); #expect(e.text == "two")
        _ = e.handle(.down); #expect(e.text == "three")
        _ = e.handle(.down); #expect(e.text == "dra")
        _ = e.handle(.down); #expect(e.text == "dra")
    }

    @Test func setEndsAHistoryWalk() {
        var e = CLILineEditor()
        for line in ["one", "two"] { e.set(line); _ = e.handle(.enter) }
        _ = e.handle(.up); #expect(e.text == "two")
        e.set("/tx ")                                   // a menu entry filled in while walking
        _ = e.handle(.down); #expect(e.text == "/tx ")  // nothing newer: the line stays as set
        _ = e.handle(.up); #expect(e.text == "two")     // a fresh walk starts at the newest line
        _ = e.handle(.down); #expect(e.text == "/tx ")  // and comes back to what was set
        e.clear()
        _ = e.handle(.up); #expect(e.text == "two")
        e.clear()
        _ = e.handle(.down); #expect(e.text == "")
    }

    @Test func historyIsCappedAt500() {
        var e = CLILineEditor()
        for i in 0..<600 { e.set("line \(i)"); _ = e.handle(.enter) }
        for _ in 0..<700 { _ = e.handle(.up) }
        #expect(e.text == "line 100")
    }

    @Test func unhandledKeys() {
        var e = typed("a")
        #expect(e.handle(.escape) == .unhandled)
        #expect(e.handle(.tab) == .unhandled)
        #expect(e.text == "a")
    }

    @Test func setAndClear() {
        var e = CLILineEditor(text: "abc")
        #expect(e.cursor == 3)
        e.set("hello"); #expect(e.cursor == 5)
        e.clear(); #expect(e.text == ""); #expect(e.cursor == 0)
    }

    @Test func combiningMarkKeepsCursorInRange() {
        var e = CLILineEditor()
        _ = e.handle(.char("e"))
        _ = e.handle(.char("\u{301}"))
        #expect(e.text.count == 1)
        #expect(e.cursor == 1)
        _ = e.handle(.backspace)
        #expect(e.text == "")
        #expect(e.cursor == 0)
    }
}
