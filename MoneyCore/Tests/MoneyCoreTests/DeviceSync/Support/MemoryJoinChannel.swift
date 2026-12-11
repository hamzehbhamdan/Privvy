import Foundation
@testable import MoneyCore

/// One end of an in-memory join connection, made in pairs. What one end sends arrives at the other in order, buffered,
/// as `alter` leaves it (tests change or watch messages on the way). `close()` ends the connection for both ends: each
/// still reads what was already sent to it, then `.connectionFailed`. Sending after the other end closed is dropped, as
/// on a network.
actor MemoryJoinChannel: JoinChannel {
    private var inbox: AsyncStream<Data>.Iterator
    private let inboxEnd: AsyncStream<Data>.Continuation
    private let peerInbox: AsyncStream<Data>.Continuation
    private let alter: @Sendable (Data) -> Data
    private var closed = false

    private init(inbox: AsyncStream<Data>, inboxEnd: AsyncStream<Data>.Continuation,
                 peerInbox: AsyncStream<Data>.Continuation, alter: @escaping @Sendable (Data) -> Data) {
        self.inbox = inbox.makeAsyncIterator()
        self.inboxEnd = inboxEnd
        self.peerInbox = peerInbox
        self.alter = alter
    }

    /// Two connected ends.
    static func pair(alter: @escaping @Sendable (Data) -> Data = { $0 }) -> (MemoryJoinChannel, MemoryJoinChannel) {
        let (a, aEnd) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        let (b, bEnd) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        return (MemoryJoinChannel(inbox: a, inboxEnd: aEnd, peerInbox: bEnd, alter: alter),
                MemoryJoinChannel(inbox: b, inboxEnd: bEnd, peerInbox: aEnd, alter: alter))
    }

    func send(_ d: Data) async throws {
        guard !closed else { throw DeviceSyncError.connectionFailed }
        peerInbox.yield(alter(d))
    }

    func receive(maxBytes: Int) async throws -> Data {
        guard !closed else { throw DeviceSyncError.connectionFailed }
        // The iterator is a handle on the stream's shared buffer: a copy reads the same messages.
        var iterator = inbox
        let next = await iterator.next(isolation: self)
        inbox = iterator
        guard let next else { throw DeviceSyncError.connectionFailed }
        guard next.count <= maxBytes else { throw DeviceSyncError.malformed }
        return next
    }

    func close() {
        closed = true
        inboxEnd.finish()
        peerInbox.finish()
    }
}
