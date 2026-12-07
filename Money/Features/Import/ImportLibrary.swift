import Foundation
import MoneyCore

/// Saved statement templates and the fingerprints of files already imported. A small JSON file in Application
/// Support, protected with complete file protection. It holds column positions and bank names, no transactions.
struct ImportLibrary: Codable, Sendable {
    var templates: [StatementTemplate] = []
    /// SHA256 of each imported file, so the same statement can't come in twice.
    var importedFiles: [String] = []

    private static var url: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("import-library.json")
    }

    static func load() -> ImportLibrary {
        guard let url, let data = try? Data(contentsOf: url),
              let lib = try? JSONDecoder().decode(ImportLibrary.self, from: data) else { return ImportLibrary() }
        return lib
    }

    func save() throws {
        guard let url = Self.url else { return }
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func delete() {
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    mutating func upsert(_ template: StatementTemplate) {
        templates.removeAll { $0.id == template.id }
        templates.append(template)
        templates.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
