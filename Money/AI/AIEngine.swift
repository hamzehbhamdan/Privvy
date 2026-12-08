import Foundation
import MoneyCore

/// Which model answers questions and sorts merchants: Apple Intelligence on this device, or a model the person runs
/// themselves with Ollama on this Mac (Settings › Intelligence). Both run on this computer; nothing goes online.
enum AIEngine: Sendable, Equatable, Hashable {
    case apple
    case ollama(String)

    /// Kept with each saved answer so the app knows which model gave it ("apple", "ollama:gemma4:26b").
    var id: String {
        switch self {
        case .apple: MerchantMatchCache.appleModel
        case .ollama(let model): "ollama:\(model)"
        }
    }

    /// "Apple Intelligence", "gemma4:26b".
    var name: String {
        switch self {
        case .apple: "Apple Intelligence"
        case .ollama(let model): model
        }
    }

    var isOllama: Bool { if case .ollama = self { true } else { false } }

    /// The engine a saved model id names.
    init(id: String) {
        if id.hasPrefix("ollama:") { self = .ollama(String(id.dropFirst("ollama:".count))) } else { self = .apple }
    }
}
