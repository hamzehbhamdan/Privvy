import Foundation

/// The file the saved statement layouts are kept in (`import-library.json`, with the fingerprints of the files already
/// imported), as the import screens and sync read it. Generic over the app's library type, so the app keeps its own.
///
/// A library that can't be decoded is set aside (`load`): moved to `.bak`, so the next save doesn't write over it, with
/// a note beside it written first. The import screens then start from an empty library, but sync must never read that
/// as "no layouts": it would stamp every synced layout as deleted, and the other device would delete its copies too.
/// So while the note is there, the layouts are unknown to sync (`readForSync`).
public struct ImportLibraryFile: Sendable {
    public static let name = "import-library.json"

    public let url: URL

    public init(url: URL) { self.url = url }

    /// Where a library that couldn't be decoded is moved to (replacing an older one).
    public var backupURL: URL { url.appendingPathExtension("bak") }

    /// Beside the file: there while the library was set aside.
    public var setAsideNoteURL: URL { url.deletingPathExtension().appendingPathExtension("damaged") }

    public var isSetAside: Bool { FileManager.default.fileExists(atPath: setAsideNoteURL.path) }

    /// The import screens' read: the library, or nil to start from an empty one. Nil when there's no file yet or it
    /// can't be opened just now (a locked iPhone). A file that can't be decoded is set aside first.
    public func load<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let library = try? JSONDecoder().decode(type, from: data) { return library }
        setAside()
        return nil
    }

    /// Notes the damage, then moves the file to `.bak`. If the note can't be written the file stays where it is: sync
    /// reads a file it can't decode as unknown too, and a library moved aside without the note would read as empty.
    private func setAside() {
        do {
            try Data().write(to: setAsideNoteURL, options: .privateFile)
        } catch {
            NSLog("ImportLibrary: couldn't decode import-library.json or note it; left it where it is")
            return
        }
        try? FileManager.default.removeItem(at: backupURL)
        do {
            try FileManager.default.moveItem(at: url, to: backupURL)
            NSLog("ImportLibrary: couldn't decode import-library.json; moved it to import-library.json.bak")
        } catch {
            NSLog("ImportLibrary: couldn't decode import-library.json and couldn't move it aside")
        }
    }

    /// Sync's read: the library, an empty one when there's no file yet, or the folder locked or unknown. Never moves
    /// the file aside.
    /// - Locked: the device is locked (`deviceLocked`, an iPhone), so the file can't be opened until it's unlocked.
    /// - Unknown: the library was set aside, or is there but can't be decoded, or can't be opened on a device that
    ///   isn't locked (any Mac, an unlocked iPhone), where no unlock will open it. Unknown, not locked, so a merge isn't
    ///   held for an unlock that changes nothing.
    public func readForSync<T: Decodable & Sendable>(_ type: T.Type, empty: T,
                                                     deviceLocked: @autoclosure () -> Bool) -> SyncFolderRead<T> {
        if deviceLocked() { return .locked }
        // Set aside: what's in the file now (nothing, or what was saved since) isn't the library sync knows.
        if isSetAside { return .unknown }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if DeviceSyncState.isNoSuchFile(error) { return .read(empty) }
            // Asked again: the iPhone may have locked since.
            return deviceLocked() ? .locked : .unknown
        }
        guard let library = try? JSONDecoder().decode(type, from: data) else { return .unknown }
        return .read(library)
    }

    /// Whether a set-aside may end, given the sync state as saved: once it holds no stamp of a saved layout, none is
    /// left to mark deleted, so the library sync reads from then on (empty, or what was saved since) takes nothing
    /// from the other device, and the other device's layouts come back. Sync forgets those stamps in the first cycle
    /// that reads the layouts as unknown; a save in the meantime (an import right after the set-aside) doesn't end it.
    public static func setAsideMayEnd(after saved: DeviceSyncState) -> Bool {
        !saved.stamps.stamps.keys.contains { $0.hasPrefix(DeviceSyncExtrasCodec.importFormatPrefix) }
    }

    /// Ends a set-aside (`setAsideMayEnd`): the layouts read again.
    public func endSetAside() {
        try? FileManager.default.removeItem(at: setAsideNoteURL)
    }

    public func save<T: Encodable>(_ library: T) throws {
        try JSONEncoder().encode(library).write(to: url, options: .privateFile)
    }

    /// Delete all data: the library, and the note of a set-aside with it.
    public func delete() {
        try? FileManager.default.removeItem(at: url)
        endSetAside()
    }
}
