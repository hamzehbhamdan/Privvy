import LocalAuthentication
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
    private let timeout: Duration = .seconds(300)

    init() {
        isEnabled = UserDefaults.standard.object(forKey: "lock.enabled") as? Bool ?? true
        isLocked = isEnabled
        #if DEBUG
        // Debug builds only: lets simulator screenshots skip the passcode sheet.
        if ProcessInfo.processInfo.arguments.contains("-skipLock") { isLocked = false; skipForDebug = true }
        #endif
    }

    private var skipForDebug = false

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

    func unlock() async {
        guard isEnabled else { isLocked = false; return }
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
                Text("Your money, on this phone only.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
                Button {
                    Task { await lock.unlock() }
                } label: {
                    Label("Unlock", systemImage: "faceid")
                }
                .buttonStyle(.pill)
                .padding(.top, 8)
                if let err = lock.lastError {
                    Text(err).font(Typography.tiny).foregroundStyle(Theme.rust)
                }
            }
        }
        .task { await lock.unlock() }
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
