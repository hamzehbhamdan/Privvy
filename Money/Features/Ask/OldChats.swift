import Foundation
import MoneyCore
import Observation

/// The chats an earlier version of Ask saved on this device, in one file. Nothing reads or writes them any more.
/// This only notices that the file is still there and, when the person says so in Settings, removes it. It never
/// opens the file. The demo never touches it.
@MainActor @Observable
final class OldChats {
    /// The file is still on this device.
    private(set) var exist: Bool

    init() {
        exist = Self.defaultFile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    static var defaultFile: URL? {
        AppProfile.supportFile("ask-history.json")
    }

    /// Removes the file.
    func delete() {
        if let file = Self.defaultFile { try? FileManager.default.removeItem(at: file) }
        exist = false
    }
}
