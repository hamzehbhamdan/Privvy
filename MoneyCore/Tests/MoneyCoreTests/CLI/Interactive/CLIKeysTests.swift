import Testing
@testable import MoneyCore

@Suite("CLI key decoder")
struct CLIKeysTests {
    static let esc: UInt8 = 0x1B

    func decode(_ s: String) -> [CLIKey] {
        var d = CLIKeyDecoder()
        return d.feed(Array(s.utf8))
    }

    @Test func arrows() {
        #expect(decode("\u{1B}[A\u{1B}[B\u{1B}[C\u{1B}[D") == [.up, .down, .right, .left])
        #expect(decode("\u{1B}OA\u{1B}OB\u{1B}OC\u{1B}OD") == [.up, .down, .right, .left])
    }

    @Test func wordMoves() {
        #expect(decode("\u{1B}[1;3D\u{1B}[1;3C") == [.wordLeft, .wordRight])
        #expect(decode("\u{1B}b\u{1B}f") == [.wordLeft, .wordRight])
    }

    @Test func homeEndDeletePages() {
        #expect(decode("\u{1B}[H\u{1B}[1~\u{1B}[F\u{1B}[4~") == [.home, .home, .end, .end])
        #expect(decode("\u{1B}[3~\u{1B}[5~\u{1B}[6~\u{1B}[Z") == [.delete, .pageUp, .pageDown, .backTab])
    }

    @Test func singleBytes() {
        var d = CLIKeyDecoder()
        #expect(d.feed([0x7F, 0x08, 0x0D, 0x0A, 0x09, 0x03, 0x01, 0x1A]) ==
                [.backspace, .backspace, .enter, .enter, .tab, .ctrl("c"), .ctrl("a"), .ctrl("z")])
        #expect(d.feed(Array("hi é".utf8)) == [.char("h"), .char("i"), .char(" "), .char("é")])
    }

    @Test func otherControlBytesAreDropped() {
        var d = CLIKeyDecoder()
        #expect(d.feed([0x00, 0x1C, 0x1F, 0x61]) == [.char("a")])
    }

    @Test func utf8SplitOverFeeds() {
        var d = CLIKeyDecoder()
        #expect(d.feed([0xC3]) == [])
        #expect(d.feed([0xA9]) == [.char("é")])
        #expect(d.feed([0xF0, 0x9F]) == [])
        #expect(d.feed([0x98, 0x80]) == [.char("😀")])
    }

    @Test func malformedUTF8IsDropped() {
        var d = CLIKeyDecoder()
        #expect(d.feed([0x80, 0xFF, 0xC3, 0x28, 0x61]) == [.char("("), .char("a")])
    }

    @Test func paste() {
        #expect(decode("\u{1B}[200~a\nb\u{1B}[201~") == [.paste("a\nb")])
        var d = CLIKeyDecoder()
        #expect(d.feed(Array("\u{1B}[20".utf8)) == [])
        #expect(d.feed(Array("0~a\n".utf8)) == [])
        #expect(d.feed(Array("é".utf8).prefix(1) + []) == [])
        #expect(d.feed(Array("é".utf8).suffix(1) + Array("b\u{1B}[20".utf8)) == [])
        #expect(d.feed(Array("1~x".utf8)) == [.paste("a\néb"), .char("x")])
    }

    @Test func pasteTakesBytesAsText() {
        #expect(decode("\u{1B}[200~\u{1B}[A\t\u{1B}[201~") == [.paste("\u{1B}[A\t")])
    }

    static let short: Duration = .milliseconds(50)

    @Test func flushLoneEscape() {
        var d = CLIKeyDecoder()
        #expect(d.feed([Self.esc]) == [])
        #expect(d.flush(quiet: Self.short) == [.escape])
        #expect(d.flush(quiet: Self.short) == [])
    }

    @Test func flushDropsOtherIncompleteSequences() {
        var d = CLIKeyDecoder()
        #expect(d.feed([Self.esc, 0x5B]) == [])
        #expect(d.flush(quiet: Self.short) == [])
        #expect(d.feed([0xC3]) == [])
        #expect(d.flush(quiet: Self.short) == [])
        #expect(d.feed([0x61]) == [.char("a")])
    }

    // Task 4 had "flush never ends a paste". Revised: a short quiet still doesn't (a long paste can pause), but a paste
    // that gets no bytes for `pasteQuiet` ends with what came, so a lost end marker can't swallow every key.
    @Test func onlyALongQuietEndsAPaste() {
        var d = CLIKeyDecoder()
        #expect(d.feed(Array("\u{1B}[200~abc".utf8)) == [])
        #expect(d.isPasting)
        #expect(d.flush(quiet: Self.short) == [])
        #expect(d.flush(quiet: .milliseconds(1_999)) == [])
        #expect(d.feed(Array("def\u{1B}[201~".utf8)) == [.paste("abcdef")])
        #expect(!d.isPasting)

        var e = CLIKeyDecoder()
        #expect(e.feed(Array("\u{1B}[200~abc".utf8)) == [])
        #expect(e.flush(quiet: CLIKeyDecoder.pasteQuiet) == [.paste("abc")])
        #expect(!e.isPasting)
        // Keys work again, Ctrl-C included.
        #expect(e.feed([0x03, 0x61]) == [.ctrl("c"), .char("a")])
        #expect(CLIKeyDecoder.pasteQuiet == .seconds(2))
    }

    @Test func aPasteEndedByTheQuietKeepsWhatLookedLikeTheEndMarker() {
        // The held-back bytes might have begun the end marker; with no more coming they're pasted text.
        var d = CLIKeyDecoder()
        #expect(d.feed(Array("\u{1B}[200~ab\u{1B}[20".utf8)) == [])
        #expect(d.flush(quiet: .seconds(3)) == [.paste("ab\u{1B}[20")])
        #expect(d.feed([0x61]) == [.char("a")])
    }

    @Test func aStrayPasteStartCanBeQuitFrom() {
        // A stray ESC[200~ with no end: after the quiet, Ctrl-C is a key again.
        var d = CLIKeyDecoder()
        #expect(d.feed(Array("\u{1B}[200~".utf8)) == [])
        #expect(d.feed([0x03]) == [])
        #expect(d.flush(quiet: CLIKeyDecoder.pasteQuiet) == [.paste("\u{03}")])
        #expect(d.feed([0x03]) == [.ctrl("c")])
    }

    @Test func anEscInAPasteAtAReadBoundaryThatIsntTheEnd() {
        // The read ends on an ESC, held back as a possible end marker; the next read shows it isn't one.
        var d = CLIKeyDecoder()
        #expect(d.feed(Array("\u{1B}[200~ab\u{1B}".utf8)) == [])
        #expect(d.feed(Array("[Ax".utf8)) == [])
        #expect(d.feed(Array("\u{1B}[201~".utf8)) == [.paste("ab\u{1B}[Ax")])
        // Held further in: `ESC[20` then `0~`, a paste start inside the paste, is text too.
        var e = CLIKeyDecoder()
        #expect(e.feed(Array("\u{1B}[200~ab\u{1B}[20".utf8)) == [])
        #expect(e.feed(Array("0~cd\u{1B}[201~y".utf8)) == [.paste("ab\u{1B}[200~cd"), .char("y")])
    }

    @Test func pasteWithNoEndIsCapped() {
        var d = CLIKeyDecoder()
        #expect(d.feed(Array("\u{1B}[200~".utf8)) == [])
        // 100,000 bytes of paste over many reads: past the cap they're dropped, not kept.
        for _ in 0 ..< 100 { #expect(d.feed(Array(repeating: UInt8(ascii: "a"), count: 1_000)) == []) }
        // The end marker, split over two reads, still ends the paste, and what follows is a key again.
        #expect(d.feed(Array("\u{1B}[2".utf8)) == [])
        #expect(d.feed(Array("01~x".utf8)) == [.paste(String(repeating: "a", count: CLIKeyDecoder.pasteCap)), .char("x")])
        #expect(CLIKeyDecoder.pasteCap == 64 * 1024)
    }

    @Test func pasteCapNeverSplitsACharacter() {
        // "é" is two bytes; after one "a" the cap falls in the middle of one, which is left out whole.
        var d = CLIKeyDecoder()
        let body = "a" + String(repeating: "é", count: 40_000)
        let keys = d.feed(Array(("\u{1B}[200~" + body + "\u{1B}[201~").utf8))
        #expect(keys == [.paste("a" + String(repeating: "é", count: (CLIKeyDecoder.pasteCap - 1) / 2))])
    }

    @Test func pasteUnderTheCapIsWhole() {
        var d = CLIKeyDecoder()
        let body = String(repeating: "ab\n", count: 10_000)
        #expect(d.feed(Array(("\u{1B}[200~" + body).utf8)) == [])
        #expect(d.feed(Array("\u{1B}[201~".utf8)) == [.paste(body)])
    }

    @Test func unknownSequencesAreDropped() {
        #expect(decode("\u{1B}[99~a") == [.char("a")])
        #expect(decode("\u{1B}[201~a") == [.char("a")])
        #expect(decode("\u{1B}xa") == [.char("a")])
    }
}
