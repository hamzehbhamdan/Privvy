import Foundation
import MoneyCore

/// Saved statement templates and the fingerprints of files already imported. A small JSON file in Application
/// Support, protected with complete file protection. It holds column positions and bank names, no transactions.
/// Read and written through `ImportLibraryFile`, which sets a file that can't be decoded aside.
struct ImportLibrary: Codable, Sendable {
    var templates: [StatementTemplate] = []
    /// Investment statement layouts: which labeled figure is the account value.
    var valueLayouts: [ValueLayout] = []
    /// SHA256 of each imported file, so the same statement can't come in twice.
    var importedFiles: [String] = []

    init() {}

    /// Older files have no `valueLayouts`; every key is optional so they still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        templates = try c.decodeIfPresent([StatementTemplate].self, forKey: .templates) ?? []
        valueLayouts = try c.decodeIfPresent([ValueLayout].self, forKey: .valueLayouts) ?? []
        importedFiles = try c.decodeIfPresent([String].self, forKey: .importedFiles) ?? []
    }

    static var file: ImportLibraryFile? {
        AppProfile.supportFile(ImportLibraryFile.name).map(ImportLibraryFile.init(url:))
    }

    /// A missing file is a fresh library. A file that can't be read is set aside to `import-library.json.bak`
    /// (replacing an older one) so the next save doesn't overwrite templates and file fingerprints for good; until sync
    /// has let go of the layouts it held, they're unknown to it, never "none" (`ImportLibraryFile`).
    static func load() -> ImportLibrary {
        file?.load(ImportLibrary.self) ?? ImportLibrary()
    }

    /// For sync: the library as saved (an empty one when there's no file yet), or the folder locked (the iPhone is
    /// locked) or unknown (set aside, damaged, or unreadable while unlocked). Never moves the file aside.
    static func readForSync(deviceLocked: @autoclosure () -> Bool) -> SyncFolderRead<ImportLibrary> {
        guard let file else { return deviceLocked() ? .locked : .unknown }
        return file.readForSync(ImportLibrary.self, empty: ImportLibrary(), deviceLocked: deviceLocked())
    }

    func save() throws {
        try Self.file?.save(self)
    }

    static func delete() {
        file?.delete()
    }

    mutating func upsert(_ layout: ValueLayout) {
        valueLayouts.removeAll { $0.id == layout.id }
        valueLayouts.append(layout)
        valueLayouts.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    mutating func upsert(_ template: StatementTemplate) {
        templates.removeAll { $0.id == template.id }
        templates.append(template)
        templates.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
