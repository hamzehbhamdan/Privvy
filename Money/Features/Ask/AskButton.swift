import SwiftUI

/// Opens Ask from anywhere below RootView.
struct AskAction: Sendable {
    var run: @MainActor @Sendable () -> Void = {}
    @MainActor func callAsFunction() { run() }
}

extension EnvironmentValues {
    @Entry var openAsk = AskAction()
}

/// Ask as a compact sparkles button in the top-right corner of each tab (spec 8.4). It sits in the navigation bar,
/// so it never covers amounts on the page.
private struct AskToolbarButton: ViewModifier {
    @Environment(\.openAsk) private var openAsk

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarSpacer(.fixed, placement: .barTrailing)
            ToolbarItem(placement: .barTrailing) {
                Button { openAsk() } label: {
                    Image(systemName: "sparkles")
                }
                .tint(Theme.accent)
                .accessibilityLabel("Ask about your money")
            }
        }
    }
}

extension View {
    /// iPhone: a sparkles button on the page. The Mac window has one Ask button in its toolbar for every page.
    @ViewBuilder func askButton() -> some View {
        #if os(iOS)
        modifier(AskToolbarButton())
        #else
        self
        #endif
    }
}
