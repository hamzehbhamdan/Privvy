import MoneyCore
import SwiftUI

/// The card in Ask's empty conversation that offers Apple's language file (`LanguageAsset`), while typing is on and
/// the file isn't here. Not now hides it on this device; Settings' Ask card still offers the download.
struct LanguageAssetCard: View {
    let typingAvailable: Bool
    @State private var asset = LanguageAsset.shared
    @AppStorage("ask.languageFileNotNow") private var dismissed = false

    var body: some View {
        if LanguageAssetPrompt.showsCard(state: asset.state, typingAvailable: typingAvailable, dismissed: dismissed) {
            VStack(alignment: .leading, spacing: 10) {
                Text(LanguageAssetPrompt.cardTitle)
                    .askFont(15, mac: 13.5, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                switch asset.state {
                case .downloading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(LanguageAssetPrompt.status(.downloading, device: Device.model))
                    }
                    .askFont(14, mac: 12.5)
                    .foregroundStyle(Theme.muted)
                case .failed:
                    Text(LanguageAssetPrompt.status(.failed, device: Device.model))
                        .askFont(14, mac: 12.5)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    buttons(primary: LanguageAssetPrompt.tryAgain)
                default:
                    Text(LanguageAssetPrompt.cardBody(device: Device.model))
                        .askFont(14, mac: 12.5)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    buttons(primary: LanguageAssetPrompt.download)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.line))
        }
    }

    private func buttons(primary: String) -> some View {
        HStack(spacing: 10) {
            Button(primary) { Task { await asset.download() } }
                .buttonStyle(.pill)
            Button(LanguageAssetPrompt.notNow) { dismissed = true }
                .buttonStyle(.pillGhost)
        }
    }
}

/// Settings' line for Apple's language file: where it stands, and Download while it's missing.
struct LanguageAssetSettingsRow: View {
    @State private var asset = LanguageAsset.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if asset.state == .downloading { ProgressView().controlSize(.small) }
                Text(LanguageAssetPrompt.status(asset.state, device: Device.model))
                    .font(Typography.sub).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if LanguageAssetPrompt.offersDownload(asset.state) {
                Button(asset.state == .failed ? LanguageAssetPrompt.tryAgain : LanguageAssetPrompt.download) {
                    Task { await asset.download() }
                }
                .buttonStyle(.pillGhost)
            }
        }
        .onAppear { asset.refresh() }
    }
}
