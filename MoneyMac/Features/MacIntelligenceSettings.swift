import MoneyCore
import SwiftUI

/// Settings › Intelligence: Apple Intelligence by default, or the person's own model with Ollama on this Mac.
struct MacIntelligenceSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var checking = false
    @State private var confirmDeleteOldChats = false
    @State private var confirmDeleteConversations = false
    @State private var confirmForgetWordings = false
    /// This Mac's "Sync Ask conversations" (Settings › Sync): what deleting and forgetting reach.
    @AppStorage(AskChatStore.syncKey) private var syncAsk = true

    /// What deleting and forgetting here reach: nothing beyond this device while device sync or Ask's switch is off,
    /// nor until sync has read Ask again after it was off (`AskChatStore.deletesReach`).
    private var askReach: AskConversationsNote.Reach {
        guard syncAsk else { return .thisDevice }
        return AskChatStore.deletesReach(syncOn: app.deviceSync.isOn, state: app.deviceSync.state)
    }

    var body: some View {
        @Bindable var ollama = app.ollama
        Form {
            if !app.isDemo {
                Section {
                    LabeledContent("Conversations") {
                        Button("Delete All…") { confirmDeleteConversations = true }
                            .disabled(app.askChats.conversations.isEmpty)
                    }
                    LabeledContent("Learned wordings") {
                        Button("Forget…") { confirmForgetWordings = true }
                            .disabled(app.askChats.learned.isEmpty)
                    }
                } header: {
                    Text("Ask")
                } footer: {
                    Text(AskConversationsNote.text(reach: askReach, other: app.deviceSync.otherDevice)).settingsFooter()
                }
            }

            Section {
                LabeledContent("Apple Intelligence") {
                    Text(AIAvailability.isAvailable ? "Ready" : "Not available").foregroundStyle(.secondary)
                }
                if app.typingAvailable {
                    LabeledContent("Language file") { MacLanguageAssetRow() }
                }
                Toggle(isOn: $ollama.enabled) {
                    Text("Use a model from Ollama")
                    Text("A bigger model you run yourself on this Mac sorts your merchants again when you ask, and checks the places on a list you open.")
                }
            } footer: {
                Text(ollama.enabled
                     ? "Apple Intelligence still sorts new merchants as they arrive and makes the first picks for a new list. Ask and Siri use it too."
                     : "Ask's friendly lines, Siri and sorting use Apple Intelligence on this Mac.")
                    .settingsFooter()
            }

            if app.oldChats.exist && !app.isDemo {
                Section("Old chats") {
                    LabeledContent("Saved chats") {
                        Button("Delete old chats") { confirmDeleteOldChats = true }
                    }
                }
            }

            if ollama.enabled {
                Section {
                    LabeledContent("Status") {
                        HStack(spacing: 8) {
                            if checking { ProgressView().controlSize(.small) }
                            Text(statusText).foregroundStyle(.secondary).lineLimit(1).help(statusText)
                            statusButton
                        }
                    }
                    if !ollama.choices.isEmpty {
                        Picker("Model", selection: $ollama.model) {
                            ForEach(ollama.choices) { m in
                                Text(Self.label(m)).tag(Optional(m.name))
                            }
                        }
                    }
                } header: {
                    Text("Ollama")
                } footer: {
                    // Only when there's something to say: an empty section would leave a gap.
                    if !modelNotes.isEmpty {
                        Text(modelNotes.joined(separator: "\n")).settingsFooter()
                    }
                }
                Section("Sorting") {
                    LabeledContent {
                        Button(app.isCategorizing ? "Sorting…" : "Sort Again") { Task { await app.sortAgainWithOllama() } }
                            .disabled(!ollama.usable || app.isCategorizing)
                    } label: {
                        Text("Sort merchants again")
                        Text(sortingText)
                    }
                    Text("To check which places count as coffee, gas or anything else, open the list from an answer in Ask and choose Check Again.")
                        .foregroundStyle(.secondary)
                }
                Section("Privacy") {
                    Text("Finances talks to Ollama only at 127.0.0.1, on this Mac, and never uses Ollama's cloud models. Your model sees what Apple Intelligence sees when it sorts: merchant names and categories, never your transactions one by one. Finances opens Ollama if it isn't running, loads the model when it has merchants to sort or a list to pick, and frees the model's memory when it's done or when you quit Finances.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete all conversations?", isPresented: $confirmDeleteConversations, titleVisibility: .visible) {
            Button("Delete All Conversations", role: .destructive) { app.askChats.deleteAll() }
        } message: {
            Text(AskConversationsNote.deleteAllMessage(reach: askReach, other: app.deviceSync.otherDevice))
        }
        .confirmationDialog("Forget learned wordings?", isPresented: $confirmForgetWordings, titleVisibility: .visible) {
            Button("Forget Wordings", role: .destructive) { app.askChats.forgetWordings() }
        } message: {
            Text(AskConversationsNote.forgetMessage(reach: askReach, other: app.deviceSync.otherDevice))
        }
        .confirmationDialog("Delete old chats?", isPresented: $confirmDeleteOldChats, titleVisibility: .visible) {
            Button("Delete Old Chats", role: .destructive) { app.oldChats.delete() }
        } message: {
            Text("Every saved chat on this Mac is deleted. This can't be undone.")
        }
        .frame(minHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: ollama.enabled) {
            guard ollama.enabled else { return }
            checking = true
            await ollama.refresh()
            checking = false
        }
    }

    /// Short, so it fits beside the button; the model's name is in the picker below.
    private var statusText: String {
        switch app.ollama.status {
        case .unknown: "Checking…"
        case .notInstalled: "Not installed"
        case .stopped: "Not running"
        case .starting: "Starting…"
        case .running: "Running"
        case .loading: "Loading the model…"
        case .ready: "Model loaded"
        case .failed(let why): why
        }
    }

    /// What to know about the installed models: a size warning, ones that can't be chosen, or that none can.
    private var modelNotes: [String] {
        let ollama = app.ollama
        guard !ollama.models.isEmpty else { return [] }
        var notes: [String] = []
        if ollama.isLarge {
            notes.append("This model is large for this Mac's memory. Sorting may be slow, and other apps may slow down while it runs.")
        }
        let skipped = ollama.models.compactMap { m in OllamaRuntime.whyNot(m).map { "\(m.name) (\($0))" } }
        if !skipped.isEmpty { notes.append("Not offered: \(skipped.joined(separator: ", ")).") }
        if ollama.choices.isEmpty {
            notes.append("None of your models can use tools. In Terminal, try ollama pull llama3.1:8b or ollama pull qwen3:8b.")
        }
        return notes
    }

    @ViewBuilder private var statusButton: some View {
        switch app.ollama.status {
        case .notInstalled:
            Button("Get Ollama") { openURL(OllamaRuntime.downloadURL) }
        case .stopped, .failed:
            Button("Start Ollama") {
                Task { checking = true; await app.ollama.open(); checking = false }
            }
            .disabled(checking || !app.ollama.installed)
        case .running, .unknown:
            Button("Check Again") {
                Task { checking = true; await app.ollama.refresh(); checking = false }
            }
            .disabled(checking)
        default:
            EmptyView()
        }
    }

    private var sortingText: String {
        if let p = app.sortingProgress { return p.done == 0 ? "Loading the model…" : "\(p.done) of \(p.total) merchants" }
        return "Your model looks again at every merchant Apple Intelligence sorted. Your rules and your own changes stay."
    }

    /// "gemma4:26b · 25.8B · 18 GB".
    static func label(_ m: OllamaModel) -> String {
        let gb = Double(m.sizeBytes) / 1_000_000_000
        let size = gb >= 10 ? String(format: "%.0f GB", gb) : String(format: "%.1f GB", gb)
        return ([m.name, m.parameterSize].compactMap { $0 } + [size]).joined(separator: " · ")
    }
}

/// Apple's language file for typed Ask (`LanguageAsset`): where it stands, and Download while it's missing.
private struct MacLanguageAssetRow: View {
    @State private var asset = LanguageAsset.shared

    var body: some View {
        HStack(spacing: 8) {
            if asset.state == .downloading { ProgressView().controlSize(.small) }
            Text(LanguageAssetPrompt.shortStatus(asset.state)).foregroundStyle(.secondary)
            if LanguageAssetPrompt.offersDownload(asset.state) {
                Button(asset.state == .failed ? LanguageAssetPrompt.tryAgain : LanguageAssetPrompt.download) {
                    Task { await asset.download() }
                }
            }
        }
        .help(LanguageAssetPrompt.status(asset.state, device: "Mac"))
        .onAppear { asset.refresh() }
    }
}
