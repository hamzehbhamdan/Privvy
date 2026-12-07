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
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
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
    func askButton() -> some View { modifier(AskToolbarButton()) }
}
