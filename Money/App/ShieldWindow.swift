import SwiftUI
import UIKit

/// Hosts the lock screen and privacy cover in a separate UIWindow above the app's own window.
/// SwiftUI sheets, alerts and full-screen covers are presented above the root view's ZStack, so an
/// in-hierarchy overlay can't cover them. A window at alert level + 1 covers everything.
@MainActor
final class ShieldWindow {
    private let window: UIWindow
    private let lock: AppLock

    init(scene: UIWindowScene, lock: AppLock) {
        self.lock = lock
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: ShieldView(lock: lock))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.backgroundColor = .clear
        update()
    }

    /// Shows the window while locked or covered, and hides it (so touches reach the app) otherwise.
    func update() {
        withObservationTracking {
            window.isHidden = !lock.needsShield
        } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
    }
}

private struct ShieldView: View {
    let lock: AppLock

    var body: some View {
        if lock.isLocked {
            LockScreen(lock: lock)
        } else if lock.isCovered {
            PrivacyCover()
        }
    }
}

/// Finds the app's window scene and installs the shield window once.
struct ShieldWindowInstaller: UIViewRepresentable {
    let lock: AppLock

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onScene = { scene in
            if context.coordinator.shield == nil {
                context.coordinator.shield = ShieldWindow(scene: scene, lock: lock)
            }
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator { var shield: ShieldWindow? }

    final class ProbeView: UIView {
        var onScene: ((UIWindowScene) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { onScene?(scene) }
        }
    }
}
