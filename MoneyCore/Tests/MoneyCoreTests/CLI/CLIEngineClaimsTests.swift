// The Ollama hold is released once, after the last user has closed and finished: whatever order a hang-up races in.
import Testing
@testable import MoneyCore

@Suite("CLI engine claims")
struct CLIEngineClaimsTests {
    @Test func closeBeforeFirstClaimRefusesTheAsk() {
        var c = CLIEngineClaims<Int>()
        do { let r = c.closed(1); #expect(r == false) }
        do { let r = c.began(1); #expect(r == false) }
    }

    @Test func closeAfterFinishReleases() {
        var c = CLIEngineClaims<Int>()
        do { let r = c.began(1); #expect(r) }; c.usedEngine(1)
        do { let r = c.finished(1); #expect(r == false) }
        do { let r = c.closed(1); #expect(r == true) }
    }

    @Test func closeDuringAskWaitsForTheAsk() {
        var c = CLIEngineClaims<Int>()
        do { let r = c.began(1); #expect(r) }; c.usedEngine(1)
        do { let r = c.closed(1); #expect(r == false) }
        do { let r = c.finished(1); #expect(r == true) }
        // Nothing more to release.
        do { let r = c.closed(1); #expect(r == false) }
    }

    @Test func connectionThatNeverUsedTheEngineNeverReleases() {
        var c = CLIEngineClaims<Int>()
        do { let r = c.began(1); #expect(r) }
        do { let r = c.finished(1); #expect(r == false) }
        do { let r = c.closed(1); #expect(r == false) }
    }

    @Test func overlappingConnectionsReleaseOnlyAfterTheLast() {
        var c = CLIEngineClaims<Int>()
        do { let r = c.began(1); #expect(r) }; c.usedEngine(1)
        do { let r = c.began(2); #expect(r) }; c.usedEngine(2)
        do { let r = c.closed(1); #expect(r == false) }
        do { let r = c.finished(1); #expect(r == false) }   // 2 still holds it
        do { let r = c.closed(2); #expect(r == false) }     // 2 is still asking
        do { let r = c.finished(2); #expect(r == true) }
    }

    @Test func overlappingAsksOnOneConnection() {
        var c = CLIEngineClaims<Int>()
        do { let r = c.began(1); #expect(r) }; c.usedEngine(1)
        do { let r = c.began(1); #expect(r) }
        do { let r = c.closed(1); #expect(r == false) }
        do { let r = c.finished(1); #expect(r == false) }
        do { let r = c.finished(1); #expect(r == true) }
    }
}
