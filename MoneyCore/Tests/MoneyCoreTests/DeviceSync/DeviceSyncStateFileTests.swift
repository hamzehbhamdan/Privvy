import Foundation
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncStateFileTests {
    @Test func stateReadTellsAMissingFileFromALockedOrDamagedOne() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("devicesync-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(DeviceSyncFiles.stateName)

        // Never set up.
        #expect(DeviceSyncState.read(from: url).isMissing)

        // There but not readable as a state: damaged, never mistaken for "never set up".
        try Data("not a state".utf8).write(to: url)
        let damaged = DeviceSyncState.read(from: url)
        #expect(damaged.isDamaged && !damaged.isMissing)

        // Saved and read back.
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.peerDeviceID = "mac-1"
        try state.save(to: url)
        let loaded = DeviceSyncState.read(from: url)
        #expect(loaded.state?.deviceID == "phone-1" && loaded.state?.peerDeviceID == "mac-1")

        // A file that's there but can't be opened yet (an iPhone not unlocked since it started) is unavailable: the
        // controller waits and never starts over from a blank state.
        let locked = DeviceSyncState.classify { throw CocoaError(.fileReadNoPermission) }
        #expect(locked.isUnavailable && !locked.isMissing)
        #expect(DeviceSyncState.classify { throw CocoaError(.fileReadNoSuchFile) }.isMissing)
        #expect(DeviceSyncState.classify { throw POSIXError(.ENOENT) }.isMissing)
    }

    @Test func journalFileRoundTripsAndReportsDamage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("devicesync-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = DeviceSyncFiles(directory: dir).journal

        #expect(try DeviceSyncJournal.read(from: url) == nil)
        try DeviceSyncJournal.delete(at: url)

        var after = DeviceSyncState(deviceID: "mac-1", role: .mac)
        after.peerDeviceID = "phone-1"
        let journal = DeviceSyncJournal(before: DeviceSyncState(deviceID: "mac-1", role: .mac), after: after,
                                        extrasBefore: [:], extrasAfter: ["setting/compare.monthsBack": Data("6".utf8)],
                                        addedItems: ["plaid-a"], removedItems: [])
        try journal.save(to: url)
        let read = try #require(try DeviceSyncJournal.read(from: url))
        #expect(read.after.peerDeviceID == "phone-1" && read.addedItems == ["plaid-a"])
        #expect(read.extrasAfter == journal.extrasAfter)

        try Data("not a journal".utf8).write(to: url)
        #expect(throws: DeviceSyncJournal.Damaged()) { try DeviceSyncJournal.read(from: url) }
        try DeviceSyncJournal.delete(at: url)
        #expect(try DeviceSyncJournal.read(from: url) == nil)
    }

    @Test func fileNamesAreTheDesignOnes() {
        #expect(DeviceSyncFiles.stateName == "device-sync-state.json")
        #expect(DeviceSyncFiles.undoName == "device-sync-undo.bin")
        #expect(DeviceSyncFiles.iCloudStateName == "device-sync-ckstate.bin")
        #expect(DeviceSyncFiles.journalName == "device-sync-apply.json")
        let base = URL(fileURLWithPath: "/tmp/Test Support", isDirectory: true)
        #expect(DeviceSyncFiles(directory: base).state.lastPathComponent == "device-sync-state.json")
        #expect(DeviceSyncFiles(directory: base).iCloudState.deletingLastPathComponent().path == base.path)
    }
}
