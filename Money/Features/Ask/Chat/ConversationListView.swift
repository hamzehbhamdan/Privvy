import MoneyCore
import SwiftUI

/// Ask's conversations, newest first, each titled by its first question; New conversation at the top. Swipe (iPhone)
/// or right-click (Mac) to delete one; it's gone from this device. A sheet on iPhone, a popover on the Mac.
struct ConversationListView: View {
    let store: AskChatStore
    /// The conversation open now.
    let current: UUID
    var open: (UUID) -> Void
    var new: () -> Void
    var delete: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Conversations")
                    .askFont(20, mac: 15, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if !Device.isMac {
                    Button("Done") { dismiss() }
                        .askFont(16, mac: 13, weight: .medium)
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.top, Device.isMac ? 14 : 20).padding(.bottom, 10)
            List {
                Button {
                    new()
                    dismiss()
                } label: {
                    Label("New conversation", systemImage: "square.and.pencil")
                        .askFont(15, mac: 13, weight: .semibold)
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: Device.isMac ? 24 : 36)
                }
                .buttonStyle(.plain)
                ForEach(store.conversations) { c in
                    Button {
                        open(c.id)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.title)
                                .askFont(15, mac: 13, weight: c.id == current ? .semibold : .regular)
                                .foregroundStyle(Theme.ink)
                                .lineLimit(2)
                            Text(c.updated, format: .relative(presentation: .named))
                                .askFont(12, mac: 11)
                                .foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Delete", role: .destructive) { delete(c.id) }
                    }
                    .contextMenu {
                        Button("Delete", role: .destructive) { delete(c.id) }
                    }
                }
                if store.conversations.isEmpty {
                    Text("No conversations yet.")
                        .askFont(14, mac: 12.5)
                        .foregroundStyle(Theme.muted)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .background(Theme.page)
    }
}
