#if DEBUG
import AppKit
import MoneyCore

/// Debug builds only: `-windowSize 1440x900` sizes the main window at launch, for screenshots at known sizes.
@MainActor
enum MacDebug {
    /// `-ollamaSort YES` sorts every merchant again with the Ollama model; `-ollamaRecheck coffee` checks a phrase's
    /// places again. Demo data only; prints what happened, for checks run from Terminal.
    static func runOllamaChecks(app: AppModel) async {
        let args = ProcessInfo.processInfo.arguments
        guard app.isDemo, app.ollama.usable else { return }
        if args.contains("-ollamaSort") {
            // Apple Intelligence sorts new merchants right after launch; wait for it.
            try? await Task.sleep(for: .seconds(2))
            while app.isCategorizing { try? await Task.sleep(for: .milliseconds(200)) }
            let start = Date()
            await app.sortAgainWithOllama()
            print("SORT [\(Int(Date().timeIntervalSince(start)))s] \(app.toast ?? "no message") · waiting for a look: \(app.aiReview.count)")
            fflush(stdout)
        }
        if let i = args.firstIndex(of: "-ollamaRecheck"), i + 1 < args.count {
            let phrase = args[i + 1], ins = app.insights, start = Date()
            let all = ins.summary.merchantCandidates(in: DayRange(ins.today.adding(days: -364), ins.today))
            try? await app.ollama.prepare(.sorting)
            let m = await app.merchantMatcher.recheck(phrase, among: all, engine: app.ollama.engine)
            app.ollama.release(.sorting)
            let names = all.filter { m.counted.contains($0.key) }.map(\.name)
            let kinds = await app.merchantMatcher.kinds(for: all.filter { m.counted.contains($0.key) }.map(\.key))
            print("RECHECK [\(Int(Date().timeIntervalSince(start)))s] \(phrase): \(names) of \(all.count) · kinds \(kinds.values.sorted())")
            fflush(stdout)
        }
    }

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
