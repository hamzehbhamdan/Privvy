import Foundation

/// The file the person's place lists are kept in (`merchant-matches.json`), with the model's answers about their
/// merchants, as `MerchantMatcher` reads and writes it. A nil `url` keeps everything in memory (demo data never touches
/// disk).
///
/// A file that's there but can't be decoded is damaged: the lists in memory aren't the person's. That's noted beside it
/// (`damagedURL`) and kept across launches and saves, and while it lasts the place lists are unknown to sync
/// (`syncReadiness`): nothing in them is sent or taken, and none is stamped deleted, so the other device keeps all of
/// them. Only sync ends it, once its saved state holds no place-list stamp (`damageMayEnd`, `endDamage`). A list the
/// person saves or forgets meanwhile doesn't: the state may still hold the stamps of the lists the file lost, and
/// reading the lists without them would mark those deleted, and the other device would delete its copies too.
public struct MerchantMatchFile: Sendable {
    public static let name = "merchant-matches.json"

    public let url: URL?
    /// The model's answers and the person's lists: as read, and as they've changed since.
    public var cache = MerchantMatchCache()
    /// The file was read, or there's none yet. False while it can't be opened (a locked iPhone): it's tried again next
    /// time, so the person's lists aren't taken to be empty for the rest of the launch.
    public private(set) var loaded = false
    /// The file was damaged, so the lists in memory aren't the person's, and sync hasn't let go of the ones it held.
    public private(set) var damaged = false
    /// The damage couldn't be noted beside the file: the damaged file itself is then the record, so it isn't saved over.
    private var damageUnnoted = false

    public init(url: URL?) { self.url = url }

    /// Beside the file: there while the file is known to be damaged.
    public var damagedURL: URL? { url?.deletingPathExtension().appendingPathExtension("damaged") }

    public mutating func loadIfNeeded() {
        guard !loaded else { return }
        guard let url else { loaded = true; return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            // No file yet is a fresh cache. Any other failure (a locked iPhone) is tried again next time.
            if DeviceSyncState.isNoSuchFile(error) { loaded = true }
            return
        }
        loaded = true
        if let saved = try? JSONDecoder().decode(MerchantMatchCache.self, from: data) {
            cache = saved
        } else {
            noteDamaged()
        }
        // Noted on an earlier launch: a save since may have written a readable file, but it still isn't the person's.
        if let damagedURL, FileManager.default.fileExists(atPath: damagedURL.path) { damaged = true }
    }

    private mutating func noteDamaged() {
        damaged = true
        guard let damagedURL else { return }
        do {
            try Data().write(to: damagedURL, options: .privateFile)
            damageUnnoted = false
        } catch {
            damageUnnoted = true
        }
    }

    /// Saves a phrase's list (merchant key -> counts), the person's or one sync brought. Damage stays: only sync ends it.
    public mutating func review(_ phrase: String, title: String, _ decisions: [String: Bool]) {
        loadIfNeeded()
        cache.review(phrase, title: title, decisions)
        save()
    }

    /// Forgets a phrase's list. Damage stays: only sync ends it.
    public mutating func removeList(_ phrase: String) {
        loadIfNeeded()
        cache.removeList(phrase)
        save()
    }

    /// Whether damage may end, given the sync state as saved: once it holds no place-list stamp, none is left to mark
    /// deleted, so the lists sync reads from then on (none, or what the person saved since) take nothing from the other
    /// device, and its lists come back. Sync forgets those stamps in the first cycle that reads the lists as unknown.
    public static func damageMayEnd(after saved: DeviceSyncState) -> Bool {
        !saved.stamps.stamps.keys.contains { $0.hasPrefix(DeviceSyncExtrasCodec.placeListPrefix) }
    }

    /// Ends the damage (`damageMayEnd`): the lists read again, and the file holds what's in memory. False when there
    /// was none.
    @discardableResult
    public mutating func endDamage() -> Bool {
        loadIfNeeded()
        guard damaged else { return false }
        damaged = false
        damageUnnoted = false
        if let damagedURL { try? FileManager.default.removeItem(at: damagedURL) }
        save()
        return true
    }

    /// Whether sync can read and replace the place lists.
    public enum SyncReadiness: Sendable, Equatable {
        /// The saved lists are in memory (or there are none).
        case ready
        /// The file couldn't be opened yet (a locked iPhone): try again later.
        case notYet
        /// The file was damaged: the lists here aren't the person's until sync lets go of the ones it held.
        case damaged
    }

    public mutating func syncReadiness() -> SyncReadiness {
        loadIfNeeded()
        if !loaded { return .notYet }
        return damaged ? .damaged : .ready
    }

    /// Writes the cache, except over a damaged file whose damage couldn't be noted: that file is then the only record
    /// of it. The note is tried again first, so what the person saved isn't kept in memory only for longer than needed.
    public mutating func save() {
        guard let url else { return }
        if damaged, damageUnnoted { noteDamaged() }
        guard !(damaged && damageUnnoted), let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: url, options: .privateFile)
    }

    /// Delete all data: the file, and the note of its damage with it.
    public mutating func removeAll() {
        cache.removeAll()
        loaded = true
        damaged = false
        damageUnnoted = false
        if let url { try? FileManager.default.removeItem(at: url) }
        if let damagedURL { try? FileManager.default.removeItem(at: damagedURL) }
    }
}
