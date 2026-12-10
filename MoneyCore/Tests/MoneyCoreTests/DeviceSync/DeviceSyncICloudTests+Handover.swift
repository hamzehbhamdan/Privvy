import Foundation
import Testing
@testable import MoneyCore

/// At-least-once delivery (final review I1): a bundle handed to the app counts as delivered only once the app
/// acknowledges it (merged, or replaced by a newer one). Handed over and not acknowledged, it isn't handed over again
/// in the same run, but a relaunch hands it over again, so a bundle the app held only in memory (a locked iPhone, an
/// unbound first sync) is never lost.
extension DeviceSyncICloudTests {
    /// The transport's books as a relaunch reads them back: the inbox file, and the gate opened by the first fetch.
    static func relaunched(_ books: ICloudBooks, at url: URL) throws -> ICloudBooks {
        try ICloudFiles.save(books.inbox, to: url)
        var after = ICloudBooks()
        after.inbox = try #require(ICloudFiles.read(ICloudInbox.self, from: url).value)
        after.engineStarted()
        after.fetchFinished()
        return after
    }

    @Test func handedOverBundleIsDeliveredAgainAfterARelaunchUntilAcknowledged() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-handover-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let bundle = Self.fakeBundle("handover", size: 1_600_000)
        var books = ICloudBooks()
        for p in pieces(bundle, device: "mac-1", generation: 30) { books.inbox.receive(p, ownDeviceID: "phone-1") }
        books.engineStarted()
        books.fetchFinished()

        // Handed to the app, which kept it only in memory (unbound, or merged while the phone was locked).
        let handed = try #require(books.nextDelivery(ownDeviceID: "phone-1"))
        #expect(handed.data == bundle && handed.generation == 30)
        books.handedOver(deviceID: handed.deviceID, generation: handed.generation)

        // Not handed over twice in one run.
        #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil)
        // Nothing is marked delivered, and the pieces stay on disk.
        #expect(books.inbox.delivered["mac-1"] == nil)
        #expect(!books.inbox.pieces.isEmpty)

        // The app was stopped before it merged it: the relaunch hands it over again.
        var again = try Self.relaunched(books, at: url)
        let redelivered = try #require(again.nextDelivery(ownDeviceID: "phone-1"))
        #expect(redelivered.data == bundle && redelivered.generation == 30)

        // Merged this time: acknowledged, so it's delivered, its pieces go, and no relaunch hands it over again.
        again.handedOver(deviceID: redelivered.deviceID, generation: redelivered.generation)
        again.acknowledge(deviceID: redelivered.deviceID, generation: redelivered.generation)
        #expect(again.inbox.delivered["mac-1"] == 30)
        #expect(again.inbox.pieces.isEmpty)
        let later = try Self.relaunched(again, at: url)
        #expect(later.nextDelivery(ownDeviceID: "phone-1") == nil)
    }

    @Test func newerBundleIsHandedOverWhileAnOlderOneWaitsForItsAcknowledgment() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-handover-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = Self.fakeBundle("older", size: 700_000), second = Self.fakeBundle("newer", size: 900_000)
        var books = ICloudBooks()
        books.engineStarted()
        books.fetchFinished()
        for p in pieces(first, device: "mac-1", generation: 40) { books.inbox.receive(p, ownDeviceID: "phone-1") }
        let older = try #require(books.nextDelivery(ownDeviceID: "phone-1"))
        books.handedOver(deviceID: older.deviceID, generation: older.generation)

        // A newer generation comes in before the older one was merged: it's handed over too.
        for p in pieces(second, device: "mac-1", generation: 41) { books.inbox.receive(p, ownDeviceID: "phone-1") }
        let newer = try #require(books.nextDelivery(ownDeviceID: "phone-1"))
        #expect(newer.generation == 41 && newer.data == second)
        books.handedOver(deviceID: newer.deviceID, generation: newer.generation)
        #expect(books.nextDelivery(ownDeviceID: "phone-1") == nil)

        // The older one is acknowledged (replaced by the newer): the newer one is still held, not lost.
        books.acknowledge(deviceID: older.deviceID, generation: older.generation)
        #expect(books.inbox.delivered["mac-1"] == 40)
        let restarted = try Self.relaunched(books, at: url)
        #expect(restarted.nextDelivery(ownDeviceID: "phone-1")?.generation == 41)

        // An account switch forgets what was handed over with everything else.
        var switched = books
        switched.forgetAll()
        switched.engineStarted()
        switched.fetchFinished()
        #expect(switched.nextDelivery(ownDeviceID: "phone-1") == nil)
    }
}
