import Foundation

/// Turns raw bank/processor descriptions into a stable lowercase merchant key.
/// "SQ *Blue Bottle #123 Chicago IL" and "Blue Bottle" both become "blue bottle".
public enum MerchantNormalizer {
    /// Normalizes a raw description.
    public static func normalize(_ raw: String) -> String {
        var s = raw.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let original = s

        // Card-processor prefixes such as "sq *", "tst*", "paypal *".
        for _ in 0..<3 {
            guard let r = s.range(of: prefixPattern, options: .regularExpression) else { break }
            s.removeSubrange(r)
        }
        // "uber *trip" keeps its word; "amazon.com*2k4hd" drops the opaque id after the star.
        s = s.replacingOccurrences(of: #"\s*\*\s*\S*\d\S*.*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "*", with: " ")
        // Store numbers: "#1234", "# 12".
        s = s.replacingOccurrences(of: #"#\s*[a-z0-9-]*"#, with: " ", options: .regularExpression)
        // Phone numbers and web suffixes.
        s = s.replacingOccurrences(of: #"\b\d{3}[-. ]\d{3}[-. ]\d{4}\b"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\.(com|net|org|io|co)\b"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "+", with: " plus ")
        s = s.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "&", with: "")
        s = String(s.map { $0.isLetter || $0.isNumber ? $0 : " " })

        var tokens = s.split(separator: " ").map(String.init)
        let beforeStripping = tokens
        stripTrailingNoise(&tokens)
        if tokens.isEmpty { tokens = beforeStripping }
        var result = tokens.joined(separator: " ")
        for (alias, canonical) in aliases where result == alias || result.hasPrefix(alias + " ") {
            result = canonical + result.dropFirst(alias.count)
            break
        }
        return result.isEmpty ? original : result
    }

    /// Normalizes a transaction, preferring Plaid's `merchantName` over the raw name.
    public static func normalize(_ txn: Transaction) -> String {
        if let m = txn.merchantName?.trimmingCharacters(in: .whitespaces), !m.isEmpty {
            let n = normalize(m)
            if !n.isEmpty { return n }
        }
        return normalize(txn.name)
    }

    // MARK: - Internals

    private static let prefixPattern = #"^(sq|tst|sp|paypal|pp|pos|ach|dd|py|gg|bt|cke)\s*\*\s*"#

    private static let aliases: [(String, String)] = [
        ("amzn mktp", "amazon"), ("amazon mktp", "amazon"), ("amazon mktplace", "amazon"),
        ("amzn digital", "amazon"), ("amzn", "amazon"), ("wal mart", "walmart"), ("wm supercenter", "walmart"),
    ]

    private static let states: Set<String> = [
        "al", "ak", "az", "ar", "ca", "co", "ct", "de", "fl", "ga", "hi", "id", "il", "in", "ia", "ks", "ky",
        "la", "me", "md", "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh", "nj", "nm", "ny", "nc", "nd",
        "oh", "ok", "or", "pa", "ri", "sc", "sd", "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi", "wy", "dc",
    ]
    /// State codes that are also common words: only stripped right after a known city.
    private static let ambiguousStates: Set<String> = ["in", "or", "me", "hi", "ok", "de", "la", "id", "al", "pa", "ma", "oh", "co"]

    private static let cities: [[String]] = [
        "new york", "los angeles", "san francisco", "san diego", "san jose", "san antonio", "las vegas",
        "new orleans", "salt lake city", "kansas city", "st louis", "saint louis", "fort worth", "oklahoma city",
        "chicago", "houston", "phoenix", "philadelphia", "dallas", "austin", "jacksonville", "columbus",
        "charlotte", "indianapolis", "seattle", "denver", "washington", "boston", "nashville", "detroit",
        "portland", "memphis", "louisville", "baltimore", "milwaukee", "albuquerque", "tucson", "fresno",
        "sacramento", "atlanta", "omaha", "raleigh", "miami", "oakland", "minneapolis", "tulsa", "cleveland",
        "tampa", "pittsburgh", "cincinnati", "orlando", "brooklyn", "evanston", "oak park", "naperville",
        "cambridge", "somerville", "berkeley", "palo alto", "santa monica", "honolulu", "anchorage", "boise",
        "richmond", "madison", "buffalo", "newark", "durham", "scottsdale", "irvine", "pasadena",
    ].map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }

    private static func stripTrailingNoise(_ t: inout [String]) {
        var changed = true
        while changed, t.count > 1 {
            changed = false
            guard let last = t.last else { break }
            if ["us", "usa", "llc", "inc", "ltd"].contains(last) || last.allSatisfy(\.isNumber) {
                t.removeLast(); changed = true; continue      // also store numbers, zip codes, dates
            }
            if states.contains(last) {
                let rest = Array(t.dropLast())
                if let cityLen = cities.first(where: { rest.suffix($0.count).elementsEqual($0) })?.count,
                   rest.count > cityLen {
                    t = Array(rest.dropLast(cityLen)); changed = true; continue
                }
                if !ambiguousStates.contains(last) {
                    t.removeLast(); changed = true; continue
                }
            }
            if let cityLen = cities.first(where: { t.suffix($0.count).elementsEqual($0) })?.count,
               t.count > cityLen {
                t.removeLast(cityLen); changed = true; continue
            }
        }
    }
}
