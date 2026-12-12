// How the `finances` tool and the Mac app frame their messages on the local socket: a 4-byte big-endian body length,
// then that many bytes of compact JSON with sorted keys. The length is checked against a cap before anything is read.
import Foundation

public enum CLICodecError: Error, Equatable {
    /// The frame says its body is longer than the cap (or is empty).
    case badLength(Int)
    /// The other side stopped before the whole frame arrived.
    case truncated
    case unsupportedVersion(Int)
    case unknownRequest(String)
    case unknownResponse(String)
    case malformed
}

public enum CLICodec {
    /// 2: the `cancel` request. A side on another version gets the one "different versions" answer (exit 6).
    public static let version = 2
    public static let headerBytes = 4
    /// Requests are a few hundred bytes at most.
    public static let maxRequestBytes = 65_536
    /// Answers can carry long transaction lists and exported files.
    public static let maxResponseBytes = 16_777_216

    /// Just the fields every message has, read before the rest so a newer or unknown message is told apart from junk.
    private struct Head: Decodable {
        var v: Int
        var op: String?
    }

    private static func encoded(_ value: some Encodable, cap: Int) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = try encoder.encode(value)
        guard body.count <= cap else { throw CLICodecError.badLength(body.count) }
        let n = UInt32(body.count)
        return Data([UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]) + body
    }

    public static func frame(_ request: CLIRequest) throws -> Data {
        try encoded(request, cap: maxRequestBytes)
    }

    /// Whether `request` can be framed: its body is within `maxRequestBytes`. A pasted question can be longer.
    public static func fits(_ request: CLIRequest) -> Bool {
        (try? frame(request)) != nil
    }

    public static func frame(_ response: CLIResponse) throws -> Data {
        try encoded(response, cap: maxResponseBytes)
    }

    /// The body length a header announces, refused when it's empty or over `cap`, so nothing is allocated for it.
    public static func bodyLength(header: Data, cap: Int) throws -> Int {
        guard header.count == headerBytes else { throw CLICodecError.truncated }
        let bytes = [UInt8](header)
        let n = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        guard n > 0, n <= cap else { throw CLICodecError.badLength(n) }
        return n
    }

    /// Reads one frame's body. `read(n)` returns exactly `n` bytes or throws; the body is asked for only after its
    /// length passed the cap.
    public static func readBody(cap: Int, _ read: (Int) throws -> Data) throws -> Data {
        let n = try bodyLength(header: try read(headerBytes), cap: cap)
        let body = try read(n)
        guard body.count == n else { throw CLICodecError.truncated }
        return body
    }

    private static func head(_ body: Data) throws -> Head {
        guard let head = try? JSONDecoder().decode(Head.self, from: body) else { throw CLICodecError.malformed }
        guard head.v == version else { throw CLICodecError.unsupportedVersion(head.v) }
        return head
    }

    public static func request(from body: Data) throws -> CLIRequest {
        let head = try head(body)
        guard let op = head.op else { throw CLICodecError.malformed }
        guard CLIOp(rawValue: op) != nil else { throw CLICodecError.unknownRequest(String(op.prefix(32))) }
        guard let request = try? JSONDecoder().decode(CLIRequest.self, from: body) else { throw CLICodecError.malformed }
        return request
    }

    public static func response(from body: Data) throws -> CLIResponse {
        let head = try head(body)
        if let op = head.op, CLIOp(rawValue: op) == nil { throw CLICodecError.unknownResponse(String(op.prefix(32))) }
        guard let response = try? JSONDecoder().decode(CLIResponse.self, from: body) else { throw CLICodecError.malformed }
        return response
    }
}
