import LocalAuthentication
#if os(macOS)
import AppKit
#endif
import SwiftUI

/// Face ID / passcode lock on launch and after 5 minutes in the background (spec 11).
@Observable
@MainActor
final class AppLock {
    private(set) var isLocked = true
    private(set) var lastError: String?
    /// True while the scene isn't active (app switcher, Control Center): the privacy cover shows.
    var isCovered = false
    /// Whether anything must sit above the app right now.
    var needsShield: Bool { isLocked || isCovered }
    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "lock.enabled") }
    }

    /// Monotonic (keeps counting while the phone sleeps; ignores wall-clock changes).
    private var backgroundedAt: ContinuousClock.Instant?
    /// How long the app can be away before it locks.
    let timeout: Duration = .seconds(300)

    init() {
        isEnabled = UserDefaults.standard.object(forKey: "lock.enabled") as? Bool ?? true
        isLocked = isEnabled
        #if DEBUG
        // Debug builds only: lets simulator screenshots skip the passcode sheet.
        if ProcessInfo.processInfo.arguments.contains("-skipLock") { isLocked = false; skipForDebug = true }
        #endif
    }

    private var skipForDebug = false

    /// Locks right away (Mac: the screen locked or the Mac went to sleep, or Lock Now from the menu).
    func lockNow() {
        guard isEnabled, !skipForDebug else { return }
        isLocked = true
    }

    func didEnterBackground() {
        backgroundedAt = ContinuousClock.now
    }

    func willEnterForeground() {
        guard isEnabled, !skipForDebug, let backgroundedAt else { return }
        let elapsed = ContinuousClock.now - backgroundedAt
        if elapsed >= timeout || elapsed < .zero { isLocked = true }
        self.backgroundedAt = nil
    }

    /// Asks for Face ID or the passcode before a setting that weakens the lock changes. True when it's okay to go on
    /// (also when the device has no passcode, as with `unlock`).
    func confirmIdentity(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return true }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    /// True while the Face ID / Touch ID prompt is up, so a second request doesn't stack another prompt.
    private var authenticating = false

    func unlock() async {
        guard isEnabled else { isLocked = false; return }
        guard !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        let context = LAContext()
        var error: NSError?
        // .deviceOwnerAuthentication falls back to the passcode when Face ID fails or is unavailable.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode set on this device (e.g. a fresh simulator): don't trap the user out.
            isLocked = false
            lastError = nil
            return
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                      localizedReason: "Unlock your financial data")
            isLocked = !ok
            lastError = nil
        } catch {
            lastError = "Couldn't unlock. Try again."
        }
    }
}

/// Covers the app while locked, and blurs it in the app switcher.
struct LockScreen: View {
    let lock: AppLock

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            VStack(spacing: 18) {
                Wordmark(size: 34)
                Text("Your money, on this \(Device.noun) only.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
                Button {
                    Task { await lock.unlock() }
                } label: {
                    Label("Unlock", systemImage: Device.isMac ? "touchid" : "faceid")
                }
                .buttonStyle(.pill)
                .padding(.top, 8)
                if let err = lock.lastError {
                    Text(err).font(Typography.tiny).foregroundStyle(Theme.rust)
                }
            }
        }
        .task {
            // The Mac asks only while Finances is the app in front: a Touch ID prompt shouldn't pop up over
            // whatever else you're doing when the lock comes on in the background. It asks when you come back.
            #if os(macOS)
            guard NSApplication.shared.isActive else { return }
            #endif
            await lock.unlock()
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await lock.unlock() }
        }
        #endif
    }
}

struct Wordmark: View {
    var size: CGFloat = 22

    var body: some View {
        HStack(spacing: 10) {
            Text("F")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size * 1.25, height: size * 1.25)
                .background(Theme.accent, in: .rect(cornerRadius: size * 0.35))
            Text("Finances").font(Typography.title(size)).foregroundStyle(Theme.ink)
        }
    }
}

struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            Wordmark(size: 28)
        }
    }
}
