import MoneyCore
import SwiftUI

/// A file Ask made, under its answer: what's in it as the numbers stand now, Download (a save dialog on the
/// Mac, the share sheet on the iPhone), and Edit to open Export with the same picks. The file is made only
/// when it's downloaded.
struct AskExportCard: View {
    @Environment(AppModel.self) private var app
    let export: AskExport
    @State private var working = false
    @State private var editing = false
    @State private var error: String?
    #if os(macOS)
    @State private var file: URL?
    @State private var saving = false
    #endif

    var body: some View {
        let summary = DataExport(insights: app.insights).summary(export.request)
        let header = HStack(spacing: 10) {
            Image(systemName: export.request.format == .excel ? "tablecells" : "doc.text")
                .font(.system(size: Self.iconFont, weight: .medium)).foregroundStyle(Theme.accent)
                .frame(width: Self.tile, height: Self.tile)
                .background(Theme.accentSoft, in: .rect(cornerRadius: Self.tile * 0.28))
            VStack(alignment: .leading, spacing: 1) {
                Text(export.title).font(.system(size: Self.titleFont, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(summary.detail).font(Typography.tiny).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        let buttons = HStack(spacing: 6) {
            Button(action: make) {
                Label(working ? "Making file" : "Download", systemImage: "arrow.down")
            }
            .buttonStyle(FileButtonStyle(primary: true))
            .disabled(working || summary.rowCount == 0)
            Button { editing = true } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                .buttonStyle(FileButtonStyle())
        }
        VStack(alignment: .leading, spacing: 10) {
            // Side by side when the panel is wide enough, otherwise the buttons sit under the file's name.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { header; Spacer(minLength: 8); buttons }
                VStack(alignment: .leading, spacing: 10) {
                    header
                    buttons.padding(.leading, Self.tile + 10)
                }
            }
            if let error {
                Text(error).font(Typography.tiny).foregroundStyle(Theme.rust)
            }
        }
        .padding(Device.isMac ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: .rect(cornerRadius: 14))
        .sheet(isPresented: $editing) { ExportView(request: export.request).macSheet(width: 520, height: 700) }
        #if os(macOS)
        .fileMover(isPresented: $saving, file: file) { result in
            switch result {
            case .success(let url): app.show("Downloaded \(url.lastPathComponent)")
            case .failure(let e): error = "Couldn't save the file: \(e.localizedDescription)"
            }
            file = nil
        }
        .downloadDialog()
        #endif
    }

    private static let tile: CGFloat = Device.isMac ? 28 : 32
    private static let iconFont: CGFloat = Device.isMac ? 12.5 : 14
    private static let titleFont: CGFloat = Device.isMac ? 13 : 14

    private func make() {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let url = try await ExportFiles.write(export.request, insights: app.insights, demo: app.isDemo)
                #if os(macOS)
                file = url
                saving = true
                #else
                ShareSheet.present(url)
                #endif
            } catch {
                self.error = "Couldn't make the file: \(error.localizedDescription)"
            }
        }
    }
}

/// The card's two small buttons: a filled one for the file, a quiet one for Edit. Compact on the Mac, where
/// the Ask panel is narrow; tall enough to tap on the iPhone.
private struct FileButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(IconFirst())
            .font(.system(size: Device.isMac ? 12 : 14, weight: .medium))
        .padding(.horizontal, Device.isMac ? 11 : 14)
        .frame(height: Device.isMac ? 26 : 34)
        .foregroundStyle(primary ? Color.white : Theme.ink)
        .background(primary ? Theme.accent : Theme.card, in: .capsule)
        .shadow(color: Theme.ink.opacity(primary ? 0 : 0.08), radius: 1, y: 0.5)
        .contentShape(.capsule)
        .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
        .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private struct IconFirst: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 5) {
                configuration.icon.font(.system(size: Device.isMac ? 10.5 : 12, weight: .semibold))
                configuration.title
            }
        }
    }
}
