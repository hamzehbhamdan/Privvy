import Foundation

/// The settings kept in UserDefaults that are the same on both devices. Each raw value is the key the app reads and
/// writes (`@AppStorage` included), spelled only here. Never change one: the choice made here would be lost, and the
/// other device's would stop arriving.
public enum SyncedSetting: String, CaseIterable, Sendable {
    /// "Look up prices for my funds".
    case backfillPrices = "investments.backfillPrices"
    /// Investments' S&P 500 comparison switch.
    case compareSP500 = "investments.compareSP500"
    /// The earlier period Spending and Budget compare with.
    case monthsBack = "compare.monthsBack"

    /// The extra it syncs as.
    public var extraKey: String { "setting/" + rawValue }
}

/// The values kept outside the store that sync (a few shared settings, dismissed rule suggestions, the person's
/// reviewed place lists, saved statement formats, and Ask's conversations and learned wordings), as extras: one key
/// each, canonical JSON bytes.
///
/// Byte-exact both ways: `encode(decode(e)) == e` for anything `encode` made, so applying what arrived and collecting
/// it again gives the same bytes, no stamp moves on its own, and nothing ping-pongs between the devices. The app only
/// reads and writes its stores; all encoding is here.
public enum DeviceSyncExtrasCodec {
    public static let dismissedPrefix = "dismissed/"
    public static let placeListPrefix = "placelist/"
    /// The saved statement layouts' folder: templates and investment layouts.
    public static let importFormatPrefix = "importformat/"
    public static let templatePrefix = "importformat/template/"
    public static let layoutPrefix = "importformat/layout/"

    /// Settings that are the same on both devices. Nil means never changed on this device: not sent, so a default
    /// never overrides a choice made on the other one.
    public struct SharedSettings: Equatable, Sendable {
        public var backfillPrices: Bool?
        public var compareSP500: Bool?
        public var monthsBack: Int?

        public init(backfillPrices: Bool? = nil, compareSP500: Bool? = nil, monthsBack: Int? = nil) {
            self.backfillPrices = backfillPrices
            self.compareSP500 = compareSP500
            self.monthsBack = monthsBack
        }
    }

    /// The person's own list for a phrase: merchant key -> counts.
    public struct PlaceList: Codable, Equatable, Sendable {
        public var title: String
        public var decisions: [String: Bool]

        public init(title: String, decisions: [String: Bool]) {
            self.title = title
            self.decisions = decisions
        }
    }

    public struct Values: Equatable, Sendable {
        public var settings: SharedSettings
        /// Merchants whose "always" suggestion was dismissed.
        public var dismissed: Set<String>
        /// Phrase key (`MerchantMatch.key`) -> list.
        public var placeLists: [String: PlaceList]
        public var templates: [StatementTemplate]
        public var layouts: [ValueLayout]
        /// Ask's conversations, learned wordings and rejections (`DeviceSyncExtrasCodec+Ask.swift`).
        public var ask: AskConversations

        public init(settings: SharedSettings = SharedSettings(), dismissed: Set<String> = [],
                    placeLists: [String: PlaceList] = [:], templates: [StatementTemplate] = [], layouts: [ValueLayout] = [],
                    ask: AskConversations = AskConversations()) {
            self.settings = settings
            self.dismissed = dismissed
            self.placeLists = placeLists
            self.templates = templates
            self.layouts = layouts
            self.ask = ask
        }
    }

    // MARK: Encoding

    public static func encode(_ v: Values) -> [String: Data] {
        var out: [String: Data] = [:]
        if let b = v.settings.backfillPrices { out[SyncedSetting.backfillPrices.extraKey] = json(b) }
        if let b = v.settings.compareSP500 { out[SyncedSetting.compareSP500.extraKey] = json(b) }
        if let n = v.settings.monthsBack { out[SyncedSetting.monthsBack.extraKey] = json(n) }
        for key in v.dismissed where !key.isEmpty { out[dismissedPrefix + key] = json(true) }
        for (key, list) in v.placeLists where isPhraseKey(key) {
            out[placeListPrefix + key] = json(PlaceList(title: title(list.title, key: key), decisions: list.decisions))
        }
        for t in v.templates { out[templatePrefix + t.id.uuidString] = json(t) }
        for l in v.layouts { out[layoutPrefix + l.id.uuidString] = json(l) }
        encodeAsk(v.ask, into: &out)
        return out
    }

    // MARK: Decoding

    /// Reads what it recognises. Unknown keys, wrongly typed values and broken JSON are left out, never guessed at.
    public static func decode(_ extras: [String: Data]) -> Values {
        var v = Values(settings: decodeSettings(extras))
        var templates: [StatementTemplate] = []
        var layouts: [ValueLayout] = []
        for (key, data) in extras {
            if let k = rest(key, after: dismissedPrefix), !k.isEmpty, bool(data) == true {
                v.dismissed.insert(k)
            } else if let k = rest(key, after: placeListPrefix), isPhraseKey(k), let list = value(PlaceList.self, data) {
                v.placeLists[k] = PlaceList(title: title(list.title, key: k), decisions: list.decisions)
            } else if let k = rest(key, after: templatePrefix), let id = UUID(uuidString: k),
                      let t = value(StatementTemplate.self, data), t.id == id {
                templates.append(t)
            } else if let k = rest(key, after: layoutPrefix), let id = UUID(uuidString: k),
                      let l = value(ValueLayout.self, data), l.id == id {
                layouts.append(l)
            }
        }
        v.templates = templates.sorted { $0.id.uuidString < $1.id.uuidString }
        v.layouts = layouts.sorted { $0.id.uuidString < $1.id.uuidString }
        v.ask = decodeAsk(extras)
        return v
    }

    /// Only the three shared settings, as `decode` reads them, without reading every other folder.
    public static func decodeSettings(_ extras: [String: Data]) -> SharedSettings {
        SharedSettings(backfillPrices: extras[SyncedSetting.backfillPrices.extraKey].flatMap(bool),
                       compareSP500: extras[SyncedSetting.compareSP500.extraKey].flatMap(bool),
                       monthsBack: extras[SyncedSetting.monthsBack.extraKey].flatMap { value(Int.self, $0) })
    }

    // MARK: Helpers

    /// A phrase key as the matcher stores it: already normalised, so `review` keeps it unchanged.
    static func isPhraseKey(_ key: String) -> Bool { !key.isEmpty && MerchantMatch.key(key) == key }

    /// The title as the matcher stores it: trimmed, or the phrase itself when empty.
    static func title(_ raw: String, key: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? key : t
    }

    static func rest(_ key: String, after prefix: String) -> String? {
        key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil
    }

    static func bool(_ data: Data) -> Bool? {
        switch data {
        case Data("true".utf8): true
        case Data("false".utf8): false
        default: nil
        }
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Seconds since 2001 as a Double: written and read back without rounding.
        e.dateEncodingStrategy = .deferredToDate
        return e
    }

    static func json<T: Encodable>(_ value: T) -> Data? { try? encoder().encode(value) }

    static func value<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .deferredToDate
        return try? d.decode(type, from: data)
    }
}
