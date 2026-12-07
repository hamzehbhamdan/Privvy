import LinkKit
import UIKit

/// Result of one Plaid Link session.
enum LinkOutcome: Sendable {
    case success(publicToken: String, institutionID: String, institutionName: String)
    case exited(message: String?)
    case failed(String)
}

/// Opens Plaid Link (LinkKit) from the top view controller and waits for it to finish.
@MainActor
enum LinkPresenter {
    /// LinkKit keeps no strong reference to its handler, so the session holds it while Link is open.
    private static var active: LinkSession?

    static func open(linkToken: String) async -> LinkOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<LinkOutcome, Never>) in
            let session = LinkSession(continuation: continuation) { active = nil }
            active = session
            session.start(linkToken: linkToken)
        }
    }
}

@MainActor
private final class LinkSession {
    private var continuation: CheckedContinuation<LinkOutcome, Never>?
    private var handler: (any Handler)?
    private let onDone: @MainActor () -> Void

    init(continuation: CheckedContinuation<LinkOutcome, Never>, onDone: @escaping @MainActor () -> Void) {
        self.continuation = continuation
        self.onDone = onDone
    }

    func start(linkToken: String) {
        var config = LinkTokenConfiguration(token: linkToken) { [weak self] success in
            let inst = success.metadata.institution
            let outcome = LinkOutcome.success(publicToken: success.publicToken, institutionID: inst.id, institutionName: inst.name)
            Task { @MainActor in self?.finish(outcome) }
        }
        config.onExit = { [weak self] exit in
            let message = exit.error.map { $0.displayMessage ?? "Link closed with an error." }
            Task { @MainActor in self?.finish(.exited(message: message)) }
        }

        switch Plaid.create(config) {
        case .success(let handler):
            guard let top = Self.topViewController() else {
                finish(.failed("Couldn't find a screen to show Plaid Link on."))
                return
            }
            self.handler = handler
            handler.open(presentUsing: .viewController(top))
        case .failure(let error):
            finish(.failed("Plaid Link couldn't start: \(error.localizedDescription)"))
        }
    }

    private func finish(_ outcome: LinkOutcome) {
        guard let continuation else { return }
        self.continuation = nil
        handler = nil
        continuation.resume(returning: outcome)
        onDone()
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
