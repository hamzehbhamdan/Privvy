import Foundation

/// Writes the format-2 binary layouts: fixed fields, big-endian numbers, and explicit lengths within caps. A value that
/// doesn't fit its field is a programming error, never written short or long.
public struct SyncWireWriter {
    public private(set) var data = Data()

    public init() {}

    public mutating func u8(_ value: UInt8) { data.append(value) }
    public mutating func u16(_ value: UInt16) { appendBigEndian(value) }
    public mutating func u32(_ value: UInt32) { appendBigEndian(value) }
    public mutating func u64(_ value: UInt64) { appendBigEndian(value) }

    /// Exactly `count` bytes, with no length.
    public mutating func fixed(_ bytes: Data, count: Int) {
        precondition(bytes.count == count, "A fixed field of the wrong length")
        data.append(bytes)
    }

    /// A u8 length, then the bytes. `max` is at most 255.
    public mutating func short(_ bytes: Data, max: Int) {
        precondition(max <= Int(UInt8.max) && bytes.count <= max, "A short field over its cap")
        u8(UInt8(bytes.count))
        data.append(bytes)
    }

    /// A u32 length, then the bytes.
    public mutating func long(_ bytes: Data, max: Int) {
        precondition(max <= Int(UInt32.max) && bytes.count <= max, "A long field over its cap")
        u32(UInt32(bytes.count))
        data.append(bytes)
    }

    /// UTF-8 with a u8 length, or a u16 length when `maxBytes` is over 255.
    public mutating func string(_ s: String, maxBytes: Int) {
        let bytes = Data(s.utf8)
        precondition(maxBytes <= Int(UInt16.max) && bytes.count <= maxBytes, "A string over its cap")
        if maxBytes > Int(UInt8.max) { u16(UInt16(bytes.count)) } else { u8(UInt8(bytes.count)) }
        data.append(bytes)
    }

    /// The iPhone is 0, the Mac 1.
    public mutating func role(_ r: DeviceRole) {
        switch r {
        case .phone: u8(0)
        case .mac: u8(1)
        }
    }

    private mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }
}

/// Reads the format-2 binary layouts strictly, as `SyncWireWriter` writes them. Every failure is
/// `DeviceSyncError.malformed`: input over its cap, a field past the end, a length over its cap, a role that isn't 0 or
/// 1, a string that isn't UTF-8, or bytes left over at `finish()`. Everything it returns starts at index 0.
public struct SyncWireReader {
    private let data: Data
    private var offset = 0

    public init(_ data: Data, maxBytes: Int) throws {
        guard data.count <= maxBytes else { throw DeviceSyncError.malformed }
        // Re-based, so a slice (a frame's payload) reads from index 0.
        self.data = Data(data)
    }

    public mutating func u8() throws -> UInt8 { try take(1)[0] }
    public mutating func u16() throws -> UInt16 { try bigEndian() }
    public mutating func u32() throws -> UInt32 { try bigEndian() }
    public mutating func u64() throws -> UInt64 { try bigEndian() }

    public mutating func fixed(count: Int) throws -> Data { try take(count) }

    /// A u8 length of at most `max`, then the bytes.
    public mutating func short(max: Int) throws -> Data { try take(Int(try u8()), max: max) }

    /// A u32 length of at most `max`, then the bytes.
    public mutating func long(max: Int) throws -> Data { try take(Int(try u32()), max: max) }

    /// UTF-8 of at most `maxBytes`, with a u8 length, or a u16 length when `maxBytes` is over 255.
    public mutating func string(maxBytes: Int) throws -> String {
        let length = maxBytes > Int(UInt8.max) ? Int(try u16()) : Int(try u8())
        guard let s = String(validating: try take(length, max: maxBytes), as: UTF8.self) else {
            throw DeviceSyncError.malformed
        }
        return s
    }

    public mutating func role() throws -> DeviceRole {
        switch try u8() {
        case 0: return .phone
        case 1: return .mac
        default: throw DeviceSyncError.malformed
        }
    }

    /// Everything left, if it's at most `max` bytes.
    public mutating func rest(max: Int) throws -> Data { try take(data.count - offset, max: max) }

    /// Nothing may be left over.
    public func finish() throws {
        guard offset == data.count else { throw DeviceSyncError.malformed }
    }

    private mutating func take(_ count: Int, max: Int) throws -> Data {
        guard count <= max else { throw DeviceSyncError.malformed }
        return try take(count)
    }

    private mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, count <= data.count - offset else { throw DeviceSyncError.malformed }
        let bytes = Data(data[offset..<offset + count])
        offset += count
        return bytes
    }

    private mutating func bigEndian<T: FixedWidthInteger & UnsignedInteger>() throws -> T {
        try take(MemoryLayout<T>.size).reduce(0) { $0 << 8 | T($1) }
    }
}
