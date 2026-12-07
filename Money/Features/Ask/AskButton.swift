import SwiftUI

/// Floating Ask button, bottom right (spec 8.4).
struct AskButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "sparkles")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(Theme.accent, in: .circle)
                .shadow(color: Theme.ink.opacity(0.18), radius: 12, y: 6)
        }
        .accessibilityLabel("Ask about your money")
    }
}
