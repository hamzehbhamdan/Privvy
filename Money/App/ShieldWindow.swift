import SwiftUI
import UIKit

/// Hosts the lock screen and privacy cover in a separate UIWindow above the app's own window.
/// SwiftUI sheets, alerts and full-screen covers are presented above the root view's ZStack, so an
/// in-hierarchy overlay can't cover them. A window at alert level + 1 covers everything.
@MainActor
final class ShieldWindow {
    private let window: UIWindow
    private let lock: AppLock
    private weak var scene: UIWindowScene?
    private var observers: [NSObjectProtocol] = []

    init(scene: UIWindowScene, lock: AppLock) {
        self.lock = lock
        self.scene = scene
        window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: ShieldView(lock: lock))
        host.view.backgroundColor = .clear
        host.view.accessibilityViewIsModal = true
        window.rootViewController = host
        window.backgroundColor = .clear

        // Cover synchronously when the scene is about to deactivate, so the app-switcher snapshot
        // is taken with the cover already drawn (the SwiftUI scenePhase change can arrive a beat later).
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIScene.willDeactivateNotification, object: scene, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.coverNow() }
        })
        observers.append(center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: scene, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.coverNow() }
        })
        update()
    }

    private func coverNow() {
        lock.isCovered = true
        apply(show: true)
        window.rootViewController?.view.layoutIfNeeded()
    }

    /// Shows the window while locked or covered, and hides it (so touches reach the app) otherwise.
    func update() {
        withObservationTracking {
            apply(show: lock.needsShield)
        } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
    }

    private func apply(show: Bool) {
        guard show != !window.isHidden else { return }
        if show {
            // Drop any focused text field in the app so keystrokes can't land behind the shield.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            window.isHidden = false
            window.makeKey()
        } else {
            window.isHidden = true
            scene?.windows.first { $0 !== window && $0.windowLevel == .normal }?.makeKey()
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
