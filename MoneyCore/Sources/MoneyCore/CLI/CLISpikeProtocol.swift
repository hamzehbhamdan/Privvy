// SPIKE (cli-spike): the few requests and answers the spike's command-line tool and the Mac app's Debug-only spike
// server share, and how they're framed on the local socket. Not Phase 1: see docs/cli-scope.md ("Spike result").
import Foundation

/// What the spike's CLI may ask. None of it reveals financial data: only that the app is alive and whether it's locked.
public enum CLISpikeRequest: Equatable, Sendable {
    case ping
    case status
    /// Asks the app to run its own App Lock prompt. The app decides; the CLI only hears the outcome.
    case unlock
}

/// How an `unlock` ended, as the app saw it.
public enum CLISpikeUnlockResult: String, Equatable, Sendable {
    case unlocked
    /// The prompt was cancelled or failed.
    case stillLocked
    /// No answer from the person before the server stopped waiting. The app stays locked.
    case timedOut
}

public enum CLISpikeResponse: Equatable, Sendable {
    case pong
    case status(locked: Bool)
    case unlock(CLISpikeUnlockResult)
    /// A request from a checked peer that the server doesn't answer.
    case refused
}

public enum CLISpikeCodecError: Error, Equatable {
    /// The frame says its body is longer than `CLISpikeCodec.maxBodyBytes` (or is empty).
    case badLength(Int)
    /// The other side stopped before the whole frame arrived.
    case truncated
    case unsupportedVersion(Int)
    case unknownRequest(String)
    case unknownResponse(String)
    case malformed
}

/// Frames are a 4-byte big-endian body length, then that many bytes of JSON: `{"v":1,"op":"ping"}`.
public enum CLISpikeCodec {
    public static let version = 1
    public static let headerBytes = 4
    /// Requests and answers are a few dozen bytes; anything longer is refused before a byte of it is read.
    public static let maxBodyBytes = 1_024

    private struct Wire: Codable {
        var v: Int
        var op: String
        var locked: Bool?
        var result: String?
    }

    public static func frame(_ request: CLISpikeRequest) throws -> Data {
        let op: String
        switch request {
        case .ping: op = "ping"
        case .status: op = "status"
        case .unlock: op = "unlock"
        }
        return try frame(Wire(v: version, op: op))
    }

    public static func frame(_ response: CLISpikeResponse) throws -> Data {
        switch response {
        case .pong: return try frame(Wire(v: version, op: "pong"))
        case .status(let locked): return try frame(Wire(v: version, op: "status", locked: locked))
        case .unlock(let result): return try frame(Wire(v: version, op: "unlock", result: result.rawValue))
        case .refused: return try frame(Wire(v: version, op: "refused"))
        }
    }

    private static func frame(_ wire: Wire) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = try encoder.encode(wire)
        guard body.count <= maxBodyBytes else { throw CLISpikeCodecError.badLength(body.count) }
        let n = UInt32(body.count)
        return Data([UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]) + body
    }

    /// The body length a header announces, refused when it's empty or over the cap, so nothing is allocated for it.
    public static func bodyLength(header: Data) throws -> Int {
        guard header.count == headerBytes else { throw CLISpikeCodecError.truncated }
        let bytes = [UInt8](header)
        let n = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard n > 0, n <= maxBodyBytes else { throw CLISpikeCodecError.badLength(n) }
        return n
    }

    /// Reads one frame's body. `read(n)` returns exactly `n` bytes or throws; the body is asked for only after its
    /// length passed the cap.
    public static func readBody(_ read: (Int) throws -> Data) throws -> Data {
        let n = try bodyLength(header: try read(headerBytes))
        let body = try read(n)
        guard body.count == n else { throw CLISpikeCodecError.truncated }
        return body
    }

    private static func wire(_ body: Data) throws -> Wire {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: body) else { throw CLISpikeCodecError.malformed }
        guard wire.v == version else { throw CLISpikeCodecError.unsupportedVersion(wire.v) }
        return wire
    }

    public static func request(from body: Data) throws -> CLISpikeRequest {
        let wire = try wire(body)
        switch wire.op {
        case "ping": return .ping
        case "status": return .status
        case "unlock": return .unlock
        default: throw CLISpikeCodecError.unknownRequest(String(wire.op.prefix(32)))
        }
    }

    public static func response(from body: Data) throws -> CLISpikeResponse {
        let wire = try wire(body)
        switch wire.op {
        case "pong": return .pong
        case "status":
            guard let locked = wire.locked else { throw CLISpikeCodecError.malformed }
            return .status(locked: locked)
        case "unlock":
            guard let raw = wire.result, let result = CLISpikeUnlockResult(rawValue: raw) else {
                throw CLISpikeCodecError.malformed
            }
            return .unlock(result)
        case "refused": return .refused
        default: throw CLISpikeCodecError.unknownResponse(String(wire.op.prefix(32)))
        }
    }
}

/// Names both sides agree on: who may talk to whom, and where the socket is.
public enum CLISpikeNames {
    public static let teamID = "ABCDE12345"
    /// The Mac app's signing identifier (its bundle ID).
    public static let appIdentifier = "com.example.money.mac"
    /// The spike CLI's signing identifier.
    public static let cliIdentifier = "com.example.money.cli-spike"
    /// The App Groups tried, in the order the spike tries them: the existing iOS-style group, then a macOS-style one.
    public static let iosStyleGroup = "group.com.example.money"
    public static let teamGroup = "\(teamID).com.example.money.cli"
    public static let socketName = "cli-spike.sock"
    /// `sockaddr_un.sun_path` holds 104 bytes, the closing NUL included.
    public static let maxSocketPathBytes = 103

    /// A code requirement: signed by an Apple-issued certificate for this team, with this identifier.
    public static func requirement(identifier: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\" and identifier \"\(identifier)\""
    }

    /// The socket's path in a group container, or nil when it wouldn't fit in `sun_path`.
    public static func socketPath(container: URL) -> String? {
        let path = container.appendingPathComponent(socketName).path
        return path.utf8.count <= maxSocketPathBytes ? path : nil
    }
}
