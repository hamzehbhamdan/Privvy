import Foundation
import MoneyCore
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// Export files are made only when you save or share one, each in its own folder under the app's tmp/Exports, with
/// the same file protection as your data. Old ones are removed when a new one is made and at every launch, so a
/// table of your spending doesn't linger in the app's container after you've sent it on.
enum ExportFiles {
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true) }

    /// Builds the file away from the main thread and writes it, named for what it holds.
    static func write(_ request: ExportRequest, insights: Insights, demo: Bool) async throws -> URL {
        purge(olderThan: 10 * 60)
        let export = DataExport(insights: insights)
        let name = export.fileName(request, demo: demo)
        let data = try await Task.detached(priority: .userInitiated) { try export.data(request) }.value
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: .privateFile)
        return url
    }

    /// Removes export folders made more than `age` seconds ago; every one of them with no age.
    static func purge(olderThan age: TimeInterval? = nil) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-(age ?? 0))
        for dir in dirs {
            let made = (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if age == nil || made < cutoff { try? fm.removeItem(at: dir) }
        }
    }

    static func contentType(_ request: ExportRequest) -> UTType {
        switch request.fileExtension {
        case "xlsx": UTType("org.openxmlformats.spreadsheetml.sheet") ?? .spreadsheet
        case "zip": .zip
        default: .commaSeparatedText
        }
    }
}

#if os(iOS)
/// Opens the share sheet for a file from wherever the app is (a sheet, Ask), so one tap makes and shares it.
/// Save to Files, AirDrop, Mail and Numbers or Excel are all in it.
@MainActor
enum ShareSheet {
    static func present(_ url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              let root = scene.keyWindow?.rootViewController else { return }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 0, height: 0)
        }
        top.present(sheet, animated: true)
    }
}
#endif

#if os(macOS)
import SwiftUI

extension View {
    /// The Mac's save dialog for an export: opens in Downloads and its button says Download. The app is
    /// sandboxed, so the person still picks the place; the dialog only starts there.
    func downloadDialog() -> some View {
        fileDialogDefaultDirectory(Self.downloadsFolder).fileDialogConfirmationLabel("Download")
    }

    /// The person's own Downloads folder (inside the sandbox the home folder is the app's container).
    private static var downloadsFolder: URL {
        let home = getpwuid(getuid())?.pointee.pw_dir.map { String(cString: $0) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: "Downloads", directoryHint: .isDirectory)
    }
}
#endif
