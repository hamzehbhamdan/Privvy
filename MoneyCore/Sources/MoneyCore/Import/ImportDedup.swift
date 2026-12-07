import Foundation
import CryptoKit

public enum ImportDedup {
    /// Normalized key: account, day, amount and cleaned description (lowercase, digits/punctuation-insensitive, via MerchantNormalizer if it fits).
    public static func key(accountID: String, day: DayKey, amountCents: Cents, description: String) -> String {
        "\(accountID)|\(day.raw)|\(amountCents)|\(clean(description))"
    }

    static func clean(_ description: String) -> String {
        let n = MerchantNormalizer.normalize(description)
        let letters = String(n.map { $0.isLetter ? $0 : " " })
        let c = StatementText.collapse(letters).lowercased()
        if !c.isEmpty { return c }
        let fallback = String(description.lowercased().filter { $0.isLetter })
        return fallback
    }

    /// Splits rows into new and duplicates of existing transactions in that account. Two identical rows in the same file are BOTH kept if the existing data has fewer copies (count-aware matching).
    public static func split(_ rows: [ParsedRow], accountID: String, existing: [Transaction]) -> (new: [ParsedRow], duplicates: [ParsedRow]) {
        var available: [String: Int] = [:]
        for t in existing where t.accountID == accountID {
            available[key(accountID: accountID, day: t.day, amountCents: t.amountCents, description: t.name), default: 0] += 1
        }
        var new: [ParsedRow] = [], dups: [ParsedRow] = []
        for r in rows {
            let k = key(accountID: accountID, day: r.day, amountCents: r.amountCents, description: r.description)
            if let n = available[k], n > 0 {
                available[k] = n - 1
                dups.append(r)
            } else {
                new.append(r)
            }
        }
        return (new, dups)
    }

    /// Stable transaction id "imp:" + short SHA256 hex of the key and its occurrence number, so re-importing gives the same ids.
    public static func transactionID(accountID: String, row: ParsedRow, occurrence: Int) -> String {
        let k = key(accountID: accountID, day: row.day, amountCents: row.amountCents, description: row.description)
        return "imp:" + String(hex(SHA256.hash(data: Data("\(k)#\(occurrence)".utf8))).prefix(24))
    }

    /// Ids for new rows (already past `split`), one per row in order. Identical rows get consecutive occurrence
    /// numbers, but a number whose id is already stored for the account is skipped: an overlapping statement's new
    /// "COFFEE 4.50" must not take the id of the copy already saved, or it would be read as an update and lost.
    public static func transactionIDs(for rows: [ParsedRow], accountID: String, existingIDs: Set<String>) -> [String] {
        var next: [String: Int] = [:]
        var taken = existingIDs
        return rows.map { r in
            let k = key(accountID: accountID, day: r.day, amountCents: r.amountCents, description: r.description)
            var n = next[k, default: 0]
            var id = transactionID(accountID: accountID, row: r, occurrence: n)
            while taken.contains(id) {
                n += 1
                id = transactionID(accountID: accountID, row: r, occurrence: n)
            }
            next[k] = n + 1
            taken.insert(id)
            return id
        }
    }

    /// SHA256 hex of the file bytes, so the same statement can't be imported twice.
    public static func fileFingerprint(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
