import Foundation
import Testing
@testable import MoneyCore

/// At-least-once, v2 (Task 16): a bundle stays in the inbox, on disk, until the caller consumes it after the merge (or
/// refuses it for good). Nothing is handed over by itself, so a quit before the merge lists it again after a relaunch.
extension DeviceSyncICloudTests {
    /// The books as a relaunch reads them back from the inbox file.
    static func relaunched(_ books: ICloudBooks, at url: URL) throws -> ICloudBooks {
        try ICloudFiles.save(books.inbox, to: url)
        var next = ICloudBooks()
        next.inbox = try #require(ICloudFiles.read(ICloudInbox2.self, from: url).value)
        next.engineStarted(fresh: false)
        next.fetchFinished()
        return next
    }

    @Test func aBundleIsListedAgainAfterARelaunchUntilConsumed() throws {
        let w = try DeviceSyncICloudV2Tests.world()
        let sealed = try BundleSeal.seal(Data(repeating: 5, count: 1500), group: w.group, me: w.b.id, role: .mac,
                                         generation: 3, chunkBytes: 400)
        var books = ICloudBooks()
        books.engineStarted(fresh: true)
        for r in ICloudRecords2.records(for: sealed, zoneID: ICloudChunks.zoneID()) {
            // As the transport does: every record fetched is seen, so the full fetch keeps it.
            books.saw(r.recordID.recordName)
            books.inbox.receive(try #require(ICloudRecords2.piece(from: r)))
        }
        books.fetchFinished()
        let group = ICloudRecords2.hex(w.group.groupID)
        #expect(books.inbox.ready(group: group).count == 1)

        // The app quit before the merge: listed again.
        let url = try tempDir().appendingPathComponent("inbox.bin")
        var again = try Self.relaunched(books, at: url)
        #expect(again.inbox.ready(group: group).count == 1)

        // Merged: the mark rises and the pieces go, and that's what the next relaunch finds.
        again.inbox.accept(sealed.header)
        again.inbox.consume(group: group, device: sealed.header.deviceID.hex, chunkCount: sealed.header.chunkCount)
        let third = try Self.relaunched(again, at: url)
        #expect(third.inbox.ready(group: group).isEmpty && third.inbox.pieces.isEmpty)
        #expect(third.inbox.mark(for: sealed.header) == sealed.header.mark)
    }

    @Test func nothingIsListedBeforeTheFirstFetchOfEveryEngine() {
        var books = ICloudBooks()
        books.fetchFinished()
        #expect(books.deliveryOpen)
        // A new engine (a relaunch, an account change): closed until its first fetch checked the account.
        books.engineStarted(fresh: false)
        #expect(!books.deliveryOpen)
        books.fetchFinished()
        #expect(books.deliveryOpen)
    }
}
