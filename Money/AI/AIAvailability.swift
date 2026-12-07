import FoundationModels
import Foundation

/// Wraps `SystemLanguageModel.default.availability` (spec 8.1).
enum AIAvailability {
    static var isAvailable: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-noAI") { return false }
        #endif
        return SystemLanguageModel.default.isAvailable
    }

    /// Calm, human reason when the model can't be used; nil when it is available.
    static var unavailableReason: String? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-noAI") { return "On-device AI is turned off for this test run." }
        #endif
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(.deviceNotEligible):
            return "This device doesn't support Apple Intelligence, so the on-device assistant isn't available."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Apple Intelligence is turned off. You can enable it in Settings to use the on-device assistant."
        case .unavailable(.modelNotReady):
            return "The on-device model is still getting ready. Try again in a little while."
        case .unavailable:
            return "The on-device model isn't available right now."
        }
    }
}
