import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI look")
struct CLILookTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("look-\(UUID().uuidString)")
    }

    @Test func titles() {
        #expect(CLILook.inline.title == "Inline, like Claude Code")
        #expect(CLILook.full.title == "Full screen")
        #expect(CLILookPreference.fileName == "look")
    }

    @Test func missingIsNil() {
        #expect(CLILookPreference.read(from: tempFile()) == nil)
    }

    @Test func readsTrimmedLowercase() throws {
        let url = tempFile()
        try "full\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(CLILookPreference.read(from: url) == .full)
        try " inline ".write(to: url, atomically: true, encoding: .utf8)
        #expect(CLILookPreference.read(from: url) == .inline)
        try "Full".write(to: url, atomically: true, encoding: .utf8)
        #expect(CLILookPreference.read(from: url) == nil)
        try "".write(to: url, atomically: true, encoding: .utf8)
        #expect(CLILookPreference.read(from: url) == nil)
    }

    @Test func writeThenRead() throws {
        let url = tempFile()
        try CLILookPreference.write(.full, to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "full\n")
        #expect(CLILookPreference.read(from: url) == .full)
        try CLILookPreference.write(.inline, to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "inline\n")
        #expect(CLILookPreference.read(from: url) == .inline)
    }
}
