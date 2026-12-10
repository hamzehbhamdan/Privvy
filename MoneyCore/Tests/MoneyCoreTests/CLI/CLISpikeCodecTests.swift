// SPIKE (cli-spike): the spike's socket codec: round trips, the size cap checked before allocation, unknown requests.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI spike codec")
struct CLISpikeCodecTests {
    /// Splits a frame the way a socket read would: `read(n)` hands back the next `n` bytes and records what was asked.
    final class Reader {
        var data: Data
        var asked: [Int] = []
        init(_ data: Data) { self.data = data }
        func read(_ n: Int) throws -> Data {
            asked.append(n)
            guard data.count >= n else { throw CLISpikeCodecError.truncated }
            let out = data.prefix(n)
            data = data.dropFirst(n)
            return Data(out)
        }
    }

    @Test(arguments: [CLISpikeRequest.ping, .status, .unlock])
    func requestRoundTrip(_ request: CLISpikeRequest) throws {
        let reader = Reader(try CLISpikeCodec.frame(request))
        let body = try CLISpikeCodec.readBody(reader.read)
        #expect(try CLISpikeCodec.request(from: body) == request)
        #expect(reader.data.isEmpty)
    }

    @Test(arguments: [CLISpikeResponse.pong, .status(locked: true), .status(locked: false), .unlock(.unlocked),
                      .unlock(.stillLocked), .unlock(.timedOut), .refused])
    func responseRoundTrip(_ response: CLISpikeResponse) throws {
        let body = try CLISpikeCodec.readBody(Reader(try CLISpikeCodec.frame(response)).read)
        #expect(try CLISpikeCodec.response(from: body) == response)
    }

    @Test func wireShape() throws {
        let frame = try CLISpikeCodec.frame(.status(locked: true))
        #expect(String(decoding: frame.dropFirst(4), as: UTF8.self) == #"{"locked":true,"op":"status","v":1}"#)
        #expect(Array(frame.prefix(4)) == [0, 0, 0, UInt8(frame.count - 4)])
    }

    @Test func sizeCapCheckedBeforeTheBodyIsRead() throws {
        // The header claims 2 GiB; the reader must never be asked for it.
        let reader = Reader(Data([0x7F, 0xFF, 0xFF, 0xFF]) + Data(repeating: 0x20, count: 16))
        #expect(throws: CLISpikeCodecError.badLength(0x7FFF_FFFF)) { try CLISpikeCodec.readBody(reader.read) }
        #expect(reader.asked == [CLISpikeCodec.headerBytes])
    }

    @Test func emptyAndJustOverTheCapAreRefused() throws {
        #expect(throws: CLISpikeCodecError.badLength(0)) { try CLISpikeCodec.bodyLength(header: Data([0, 0, 0, 0])) }
        let over = CLISpikeCodec.maxBodyBytes + 1
        let header = Data([0, 0, UInt8(over >> 8), UInt8(over & 0xFF)])
        #expect(throws: CLISpikeCodecError.badLength(over)) { try CLISpikeCodec.bodyLength(header: header) }
        let at = CLISpikeCodec.maxBodyBytes
        #expect(try CLISpikeCodec.bodyLength(header: Data([0, 0, UInt8(at >> 8), UInt8(at & 0xFF)])) == at)
    }

    @Test func truncatedFrameIsRefused() throws {
        let frame = try CLISpikeCodec.frame(.ping)
        #expect(throws: CLISpikeCodecError.truncated) { try CLISpikeCodec.readBody(Reader(frame.dropLast()).read) }
    }

    @Test func unknownRequestIsRejected() throws {
        let body = Data(#"{"v":1,"op":"accounts"}"#.utf8)
        #expect(throws: CLISpikeCodecError.unknownRequest("accounts")) { try CLISpikeCodec.request(from: body) }
        // A response isn't a request either.
        let pong = try CLISpikeCodec.readBody(Reader(try CLISpikeCodec.frame(.pong)).read)
        #expect(throws: CLISpikeCodecError.unknownRequest("pong")) { try CLISpikeCodec.request(from: pong) }
    }

    @Test func otherVersionsAndJunkAreRejected() throws {
        #expect(throws: CLISpikeCodecError.unsupportedVersion(2)) {
            try CLISpikeCodec.request(from: Data(#"{"v":2,"op":"ping"}"#.utf8))
        }
        #expect(throws: CLISpikeCodecError.malformed) { try CLISpikeCodec.request(from: Data("ping".utf8)) }
        #expect(throws: CLISpikeCodecError.malformed) {
            try CLISpikeCodec.response(from: Data(#"{"v":1,"op":"status"}"#.utf8))
        }
    }

    @Test func socketPathFitsSunPath() {
        let container = URL(fileURLWithPath: "/Users/someone/Library/Group Containers/\(CLISpikeNames.teamGroup)")
        let path = CLISpikeNames.socketPath(container: container)
        #expect(path?.hasSuffix("/ABCDE12345.com.example.money.cli/cli-spike.sock") == true)
        #expect(CLISpikeNames.socketPath(container: URL(fileURLWithPath: "/" + String(repeating: "x", count: 100))) == nil)
    }

    @Test func requirementNamesTeamAndIdentifier() {
        #expect(CLISpikeNames.requirement(identifier: CLISpikeNames.cliIdentifier)
            == #"anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345" and identifier "com.example.money.cli-spike""#)
    }
}
