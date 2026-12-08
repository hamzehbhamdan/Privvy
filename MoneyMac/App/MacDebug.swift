#if DEBUG
import AppKit

/// Debug builds only: `-windowSize 1440x900` sizes the main window at launch, for screenshots at known sizes.
@MainActor
enum MacDebug {
    static func applyWindowSize() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-windowSize"), i + 1 < args.count else { return }
        let parts = args[i + 1].split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
                  let screen = window.screen ?? NSScreen.main else { return }
            let size = CGSize(width: parts[0], height: parts[1])
            let visible = screen.visibleFrame
            let origin = CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            window.setFrame(CGRect(origin: origin, size: size), display: true, animate: false)
        }
    }
}
#endif
