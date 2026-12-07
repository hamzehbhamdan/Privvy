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
    /// LinkKit keeps no strong reference to its handler, so we hold it while Link is open.
    private static var activeHandler: (any Handler)?

    static func open(linkToken: String) async -> LinkOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<LinkOutcome, Never>) in
            var finished = false
            func finish(_ outcome: LinkOutcome) {
                guard !finished else { return }
                finished = true
                activeHandler = nil
                continuation.resume(returning: outcome)
            }

            var config = LinkTokenConfiguration(token: linkToken) { success in
                let inst = success.metadata.institution
                finish(.success(publicToken: success.publicToken, institutionID: inst.id, institutionName: inst.name))
            }
            config.onExit = { exit in
                finish(.exited(message: exit.error?.displayMessage ?? exit.error.map { _ in "Link closed with an error." }))
            }

            switch Plaid.create(config) {
            case .success(let handler):
                guard let top = topViewController() else {
                    finish(.failed("Couldn't find a screen to show Plaid Link on."))
                    return
                }
                activeHandler = handler
                handler.open(presentUsing: .viewController(top))
            case .failure(let error):
                finish(.failed("Plaid Link couldn't start: \(error.localizedDescription)"))
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
