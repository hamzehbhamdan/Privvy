import Foundation

/// A minimal zip archive writer: files stored uncompressed, with UTF-8 names. Enough for an Excel workbook (which is
/// a zip of XML files) and for several CSV files in one download, without a third-party library.
public enum ZipWriter {
    public enum Failure: Error { case tooLarge }

    public static func data(_ files: [(path: String, data: Data)], modified: Date = Date()) throws -> Data {
        let (time, date) = dos(modified)
        var out = Data()
        var central = Data()
        for file in files {
            let name = Data(file.path.utf8)
            guard file.data.count < Int(UInt32.max), out.count < Int(UInt32.max), name.count < Int(UInt16.max)
            else { throw Failure.tooLarge }
            let crc = CRC32.checksum(file.data)
            let offset = UInt32(out.count)
            let size = UInt32(file.data.count)
            // Local file header.
            out.append(le32: 0x0403_4B50)
            out.append(le16: 20)        // version needed: 2.0
            out.append(le16: 0x0800)    // names are UTF-8
            out.append(le16: 0)         // stored
            out.append(le16: time)
            out.append(le16: date)
            out.append(le32: crc)
            out.append(le32: size)
            out.append(le32: size)
            out.append(le16: UInt16(name.count))
            out.append(le16: 0)
            out.append(name)
            out.append(file.data)
            // Its entry in the central directory.
            central.append(le32: 0x0201_4B50)
            central.append(le16: 20)    // made by: 2.0
            central.append(le16: 20)
            central.append(le16: 0x0800)
            central.append(le16: 0)
            central.append(le16: time)
            central.append(le16: date)
            central.append(le32: crc)
            central.append(le32: size)
            central.append(le32: size)
            central.append(le16: UInt16(name.count))
            central.append(le16: 0)     // extra
            central.append(le16: 0)     // comment
            central.append(le16: 0)     // disk
            central.append(le16: 0)     // internal attributes
            central.append(le32: 0)     // external attributes
            central.append(le32: offset)
            central.append(name)
        }
        guard files.count < Int(UInt16.max), out.count + central.count < Int(UInt32.max) else { throw Failure.tooLarge }
        let start = UInt32(out.count)
        out.append(central)
        // End of central directory.
        out.append(le32: 0x0605_4B50)
        out.append(le16: 0)
        out.append(le16: 0)
        out.append(le16: UInt16(files.count))
        out.append(le16: UInt16(files.count))
        out.append(le32: UInt32(central.count))
        out.append(le32: start)
        out.append(le16: 0)
        return out
    }

    /// MS-DOS time and date, as zip stores them (local time, two-second steps, from 1980).
    static func dos(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max((c.year ?? 1980) - 1980, 0)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16(min(year, 127) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }
}

/// CRC-32 (IEEE 802.3), the checksum zip uses.
public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for b in bytes { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func append(le16 v: UInt16) {
        append(UInt8(v & 0xFF))
        append(UInt8(v >> 8))
    }

    mutating func append(le32 v: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { append(UInt8((v >> UInt32(shift)) & 0xFF)) }
    }
}
