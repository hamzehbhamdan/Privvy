import Foundation

/// Turns a bundle into bytes and back. Decoding checks the whole bundle and returns nothing if any part is wrong.
public enum DeviceSyncCodec {
    static let magic = Data("FSYNC".utf8)
    static let maxDecompressedBytes = 256 * 1024 * 1024
    /// A session is a UUID string; anything much longer isn't one.
    static let maxSessionIDBytes = 64

    public static func encode(_ b: DeviceSyncBundle) throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        let json = try e.encode(b)
        let packed = try (json as NSData).compressed(using: .lzfse) as Data
        var out = magic
        out.append(UInt8(DeviceSyncBundle.currentVersion))
        out.append(packed)
        return out
    }

    public static func decode(_ d: Data) throws -> DeviceSyncBundle {
        let headerSize = magic.count + 1
        guard d.count > headerSize, d.prefix(magic.count) == magic else { throw DeviceSyncError.malformed }
        let version = Int(d[d.startIndex + magic.count])
        if version > DeviceSyncBundle.currentVersion { throw DeviceSyncError.unsupportedVersion(version) }
        guard version >= 1 else { throw DeviceSyncError.malformed }

        let body = Data(d.dropFirst(headerSize))
        guard let json = try? (body as NSData).decompressed(using: .lzfse) as Data,
              json.count <= maxDecompressedBytes else { throw DeviceSyncError.malformed }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let bundle = try? dec.decode(DeviceSyncBundle.self, from: json) else { throw DeviceSyncError.malformed }
        try validate(bundle)
        var clean = bundle
        clean.bank.items = bundle.bank.items.map(DeviceSyncBundle.copyWithoutSyncCursor)
        return clean
    }

    private static func validate(_ b: DeviceSyncBundle) throws {
        guard !b.deviceID.isEmpty else { throw DeviceSyncError.malformed }
        if let session = b.sessionID, session.isEmpty || session.utf8.count > maxSessionIDBytes {
            throw DeviceSyncError.malformed
        }
        let owned = Set(b.owned.keys)
        guard b.bank.items.allSatisfy({ owned.contains($0.id) }),
              b.bank.accounts.allSatisfy({ owned.contains($0.itemID) }) else { throw DeviceSyncError.malformed }
        let accountIDs = Set(b.bank.accounts.map(\.id))
        guard b.bank.transactions.allSatisfy({ accountIDs.contains($0.accountID) }) else { throw DeviceSyncError.malformed }
        guard b.bank.holdings.allSatisfy({ accountIDs.contains($0.accountID) }),
              b.bank.investmentTxns.allSatisfy({ accountIDs.contains($0.accountID) }),
              b.bank.liabilities.allSatisfy({ accountIDs.contains($0.accountID) }),
              b.bank.snapshots.allSatisfy({ accountIDs.contains($0.accountID) }),
              b.bank.recurring.allSatisfy({ owned.contains($0.itemID) }) else { throw DeviceSyncError.malformed }
        guard b.edits.allSatisfy({ ($0.value == nil) == $0.stamp.deleted }) else { throw DeviceSyncError.malformed }
    }
}
