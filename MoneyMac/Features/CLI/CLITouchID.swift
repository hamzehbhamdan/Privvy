// Shows the Touch ID prompts the `finances` command-line tool asks for. The app always shows them, never the CLI, and
// they may appear while Finances is hidden. One prompt at a time; each is withdrawn after 60 seconds, or as soon as the
// CLI hangs up (Ctrl-C).
import Foundation
import LocalAuthentication
import MoneyCore

enum CLITouchIDResult: Sendable, Equatable {
    /// The person touched the sensor (or entered their password).
    case confirmed
    /// Cancelled, refused, withdrawn because the CLI hung up, or this Mac can't ask.
    case failed
    /// Nobody answered within 60 seconds.
    case timedOut
    /// Another prompt is already up; nothing was shown.
    case busy
}

/// Only reports what happened. It never records an unlock: its caller does that, and only on `.confirmed`.
@MainActor
final class CLITouchID {
    /// How long a prompt stays up before the app withdraws it.
    static let timeout: Duration = .seconds(60)

    private enum Withdrawal { case timedOut, cancelled }

    private struct Prompt {
        let id: UUID
        let context: LAContext
        /// Why the app withdrew it, if it did. The first reason wins.
        var withdrawal: Withdrawal?
    }

    /// The prompt that's up, if any.
    private var prompt: Prompt?

    /// Asks for Touch ID (or the password), with `reason` completing "Finances is trying to …".
    func authenticate(reason: String, cancellation: CLICancellation) async -> CLITouchIDResult {
        guard prompt == nil else { return .busy }
        guard !cancellation.isCancelled else { return .failed }
        let id = UUID()
        let context = LAContext()
        var error: NSError?
        // No Touch ID and no password to fall back to: the CLI never unlocks without one.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return .failed }
        prompt = Prompt(id: id, context: context)
        defer { prompt = nil }

        let timer = Task { @MainActor in
            guard (try? await Task.sleep(for: Self.timeout)) != nil else { return }
            self.withdraw(id, because: .timedOut)
        }
        defer { timer.cancel() }
        // Runs on whichever thread cancels, so it hops to the main actor. The id keeps a late hang-up from withdrawing
        // a later prompt.
        cancellation.onCancel {
            Task { @MainActor in self.withdraw(id, because: .cancelled) }
        }

        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return ok ? .confirmed : .failed
        } catch {
            return prompt?.id == id && prompt?.withdrawal == .timedOut ? .timedOut : .failed
        }
    }

    private func withdraw(_ id: UUID, because why: Withdrawal) {
        guard prompt?.id == id, prompt?.withdrawal == nil else { return }
        prompt?.withdrawal = why
        prompt?.context.invalidate()
    }
}
