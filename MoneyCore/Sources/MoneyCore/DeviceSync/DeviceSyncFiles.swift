import Foundation

/// Where this device's sync files live: beside the store, in Application Support.
public struct DeviceSyncFiles: Sendable {
    public static let stateName = "device-sync-state.json"
    public static let undoName = "device-sync-undo.bin"
    public static let iCloudStateName = "device-sync-ckstate.bin"
    public static let journalName = "device-sync-apply.json"

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// The app's Application Support folder (created if it isn't there yet).
    public static func standard() throws -> DeviceSyncFiles {
        DeviceSyncFiles(directory: try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                               appropriateFor: nil, create: true))
    }

    public var state: URL { directory.appendingPathComponent(Self.stateName) }
    public var undo: URL { directory.appendingPathComponent(Self.undoName) }
    public var iCloudState: URL { directory.appendingPathComponent(Self.iCloudStateName) }
    public var journal: URL { directory.appendingPathComponent(Self.journalName) }
}

/// What reading the state file found. "Unavailable" (there, but not readable yet: an iPhone not unlocked since it
/// started) is never mistaken for "missing", so a locked phone never starts over from a blank state.
public enum DeviceSyncStateRead: Sendable {
    case missing
    case unavailable
    case damaged
    case loaded(DeviceSyncState)

    public var state: DeviceSyncState? { if case .loaded(let s) = self { s } else { nil } }
    public var isMissing: Bool { if case .missing = self { true } else { false } }
    public var isUnavailable: Bool { if case .unavailable = self { true } else { false } }
    public var isDamaged: Bool { if case .damaged = self { true } else { false } }
}

extension DeviceSyncState {
    public static func read(from url: URL) -> DeviceSyncStateRead {
        classify { try Data(contentsOf: url) }
    }

    /// Sorts the outcome of reading the file. Only "no such file" counts as missing; any other read error means the
    /// file is there but can't be opened now.
    public static func classify(_ read: () throws -> Data) -> DeviceSyncStateRead {
        let data: Data
        do {
            data = try read()
        } catch {
            return isNoSuchFile(error) ? .missing : .unavailable
        }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let state = try? d.decode(DeviceSyncState.self, from: data) else { return .damaged }
        return .loaded(state)
    }

    static func isNoSuchFile(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain,
           e.code == CocoaError.fileReadNoSuchFile.rawValue || e.code == CocoaError.fileNoSuchFile.rawValue {
            return true
        }
        if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOENT) { return true }
        return false
    }
}
