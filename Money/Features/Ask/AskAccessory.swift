import SwiftUI

/// "Ask about your money" in the tab bar's bottom accessory (spec 8.4). Collapses inline when the tab bar minimizes.
struct AskAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(Theme.accent)
                Text(placement == .inline ? "Ask" : "Ask about your money")
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
            }
            .font(.system(size: 15, weight: .medium))
            .padding(.horizontal, 16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ask about your money")
    }
}
