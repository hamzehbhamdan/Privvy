import Foundation
import MoneyCore

/// Saved statement templates and the fingerprints of files already imported. A small JSON file in Application
/// Support, protected with complete file protection. It holds column positions and bank names, no transactions.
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

    private static var url: URL? {
        AppProfile.supportFile("import-library.json")
    }

    /// A missing file is a fresh library. A file that can't be read is moved aside to `import-library.json.bak`
    /// (replacing an older one) so the next save doesn't overwrite templates and file fingerprints for good.
    static func load() -> ImportLibrary {
        guard let url, let data = try? Data(contentsOf: url) else { return ImportLibrary() }
        do {
            return try JSONDecoder().decode(ImportLibrary.self, from: data)
        } catch {
            let backup = url.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: backup)
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                NSLog("ImportLibrary: couldn't decode import-library.json; moved it to import-library.json.bak")
            } catch {
                NSLog("ImportLibrary: couldn't decode import-library.json and couldn't move it aside")
            }
            return ImportLibrary()
        }
    }

    /// For sync: the library as saved, an empty one when there's no file yet, or nil when the file is there but
    /// can't be read now (a locked iPhone) or decoded. Never moves the file aside.
    static func loadForSync() -> ImportLibrary? {
        guard let url else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let e = error as NSError
            return e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError ? ImportLibrary() : nil
        }
        return try? JSONDecoder().decode(ImportLibrary.self, from: data)
    }

    func save() throws {
        guard let url = Self.url else { return }
        try JSONEncoder().encode(self).write(to: url, options: .privateFile)
    }

    static func delete() {
        if let url { try? FileManager.default.removeItem(at: url) }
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
