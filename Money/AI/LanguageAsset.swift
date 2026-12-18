import Foundation
import MoneyCore
import NaturalLanguage
import Observation

/// Apple's language file for typed Ask: the contextual embedding that the meaning model (`ContextualKindHead`) and the
/// BERT part read with. The OS downloads it on its own schedule; until it's here those two parts sit out and typed Ask
/// runs on the other two with the higher bar. Ask and Settings show where it stands and offer the download
/// (`LanguageAssetPrompt`). The download goes through Apple's own `requestAssets`: nothing about the person is in it.
@MainActor @Observable final class LanguageAsset {
    static let shared = LanguageAsset()

    private(set) var state: LanguageAssetPrompt.State = .checking

    /// DEBUG `-noLanguageAsset`: the check reports the file missing (until a download), to try the card and the flow
    /// on a device that has it.
    private var pretendMissing: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-noLanguageAsset")
        #else
        false
        #endif
    }()

    /// The embeddings typed Ask reads with: the English one (the meaning model) and the Latin-script one (BERT), once
    /// each. Usually the same model.
    private var embeddings: [NLContextualEmbedding] {
        var seen = Set<String>()
        return [NLContextualEmbedding(language: .english), NLContextualEmbedding(script: .latin)]
            .compactMap { $0 }
            .filter { seen.insert($0.modelIdentifier).inserted }
    }

    /// Looks again (cheap: no download, no load). A download that's running keeps its state, and a failed one keeps
    /// saying so (with Try again) while the file is still missing.
    func refresh() {
        guard state != .downloading else { return }
        let all = embeddings
        if all.isEmpty { state = .notOffered }
        else if pretendMissing || all.contains(where: { !$0.hasAvailableAssets }) { if state != .failed { state = .missing } }
        else { state = .ready }
    }

    /// Asks Apple for every file that's missing. When they're all here, typed Ask reloads its models, so the next
    /// question uses every part.
    func download() async {
        guard state != .downloading else { return }
        state = .downloading
        var outcome: LanguageAssetPrompt.State = .ready
        var arrived = false
        for embedding in embeddings where pretendMissing || !embedding.hasAvailableAssets {
            let result = try? await embedding.requestAssets()
            if result == .available { arrived = true; continue }
            outcome = result == .notAvailable ? .notOffered : .failed
            break
        }
        if outcome == .ready { pretendMissing = false }
        // Any file that arrived can bring a part back, even when another failed.
        if arrived { await KindModels.shared.reload() }
        state = outcome
    }
}
