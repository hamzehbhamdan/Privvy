import MoneyCore
import SwiftUI

/// Ask › History: past chats, newest first and grouped by day, with search. Choosing one continues it; swipe or
/// right-click to delete one. Everything here is on this device only.
struct AskHistoryView: View {
    @Environment(AppModel.self) private var app
    /// The chat open in Ask right now.
    let current: UUID
    /// An answer is being worked out, so another chat can't be opened yet.
    let thinking: Bool
    let open: (AskHistory.Chat) -> Void
    /// A chat was deleted (nil: all of them), so Ask can start fresh if it was the open one.
    let deleted: (UUID?) -> Void

    @State private var query = ""
    @State private var confirmClear = false

    var body: some View {
        let history = app.askHistory
        VStack(spacing: 0) {
            if history.chats.isEmpty {
                empty
            } else {
                search
                list(history)
            }
        }
        .confirmationDialog("Delete all chats?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete All Chats", role: .destructive) {
                history.removeAll()
                deleted(nil)
            }
        } message: {
            Text("Every saved chat on this \(Device.noun) is deleted. This can't be undone.")
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 26)).foregroundStyle(Theme.faint)
            Text("No chats yet").font(Typography.body.weight(.semibold)).foregroundStyle(Theme.ink)
            Text("Questions you ask are saved here, on this \(Device.noun) only, so you can go back to them.")
                .font(Typography.sub).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.muted)
            TextField("Search chats", text: $query)
                .textFieldStyle(.plain)
                .font(Typography.body)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
        .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 6)
    }

    /// Rows line up with the title and the search field.
    /// (A Mac list pads its rows a little itself.)
    #if os(macOS)
    private static let insets = EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
    #else
    private static let insets = EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20)
    #endif

    private func list(_ history: AskHistory) -> some View {
        let chats = history.chats(matching: query)
        return List {
            if chats.isEmpty {
                Text("No chats match \u{201C}\(query)\u{201D}.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(Self.insets)
            }
            ForEach(AskHistory.Archive.sections(chats, now: Date()), id: \.title) { section in
                Section {
                    ForEach(section.chats) { chat in
                        row(chat)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { delete(chat, from: history) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button("Delete Chat", systemImage: "trash", role: .destructive) { delete(chat, from: history) }
                            }
                    }
                } header: {
                    Text(section.title).font(Typography.tiny.weight(.semibold)).foregroundStyle(Theme.muted)
                        #if os(macOS)
                        .padding(.leading, 4)
                        #endif
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Chats stay on this \(Device.noun). They aren't synced or included in backups.")
                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                Button("Delete All Chats…", role: .destructive) { confirmClear = true }
                    .font(Typography.sub).foregroundStyle(Theme.rust)
                    .buttonStyle(.plain)
            }
            .padding(.top, 12)
            .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(Self.insets)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ chat: AskHistory.Chat) -> some View {
        Button { open(chat) } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chat.title).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(2)
                    Text(Self.subtitle(chat)).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if chat.id == current {
                    Text("Open").font(Typography.tiny.weight(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(thinking)
        .listRowBackground(Color.clear)
        .listRowInsets(Self.insets)
    }

    private func delete(_ chat: AskHistory.Chat, from history: AskHistory) {
        history.delete(chat.id)
        deleted(chat.id)
    }

    /// "2:14 PM · 3 questions · gemma4:26b": when, how long, and the person's own model if it answered.
    static func subtitle(_ chat: AskHistory.Chat, now: Date = Date(), calendar: Calendar = .current) -> String {
        let when = calendar.isDate(chat.updated, inSameDayAs: now) || calendar.isDateInYesterday(chat.updated)
            ? chat.updated.formatted(date: .omitted, time: .shortened)
            : chat.updated.formatted(.dateTime.month(.abbreviated).day())
        let asked = chat.messages.filter { !$0.smallTalk }.count
        var parts = [when, asked == 1 ? "1 question" : "\(asked) questions"]
        if let model = chat.messages.compactMap(\.answeredBy).last { parts.append(model) }
        return parts.joined(separator: " · ")
    }
}
