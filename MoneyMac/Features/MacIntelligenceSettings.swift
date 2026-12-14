import MoneyCore
import SwiftUI

/// Settings › Intelligence: Apple Intelligence by default, or the person's own model with Ollama on this Mac.
struct MacIntelligenceSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var checking = false
    @State private var confirmHistoryOff = false
    @State private var confirmClearHistory = false

    var body: some View {
        @Bindable var ollama = app.ollama
        Form {
            Section("How you ask") {
                AskModeChoice()
            }

            Section {
                LabeledContent("Apple Intelligence") {
                    Text(AIAvailability.isAvailable ? "Ready" : "Not available").foregroundStyle(.secondary)
                }
                Toggle(isOn: $ollama.enabled) {
                    Text("Use a model from Ollama")
                    Text("A bigger model you run yourself on this Mac answers Ask, with more tools and multi-step questions. Slower, and it takes a lot of memory while Ask is open.")
                }
            } footer: {
                Text(ollama.enabled
                     ? "Apple Intelligence answers whenever your model can't. Siri and the automatic sorting after each sync keep using Apple Intelligence."
                     : "Ask, Siri and sorting use Apple Intelligence on this Mac.")
                    .settingsFooter()
            }

            Section {
                Toggle(isOn: keepHistory) {
                    Text("Keep chat history")
                    Text("Ask saves your chats on this Mac so you can go back to them. They aren't synced or included in backups.")
                }
                .disabled(app.isDemo)
                if app.keepsAskHistory {
                    LabeledContent("Saved chats") {
                        Button("Delete All Chats…") { confirmClearHistory = true }
                            .disabled(app.isDemo || app.askHistory.chats.isEmpty)
                    }
                }
            } header: {
                Text("Ask")
            } footer: {
                if app.isDemo { Text("Chat history can't be changed during a demo, so it can't touch your real chats.").settingsFooter() }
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
                        if ollama.current?.canThink == true {
                            Toggle(isOn: $ollama.think) {
                                Text("Think before answering")
                                Text("The model reasons first. Better on hard questions, but answers take longer.")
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
                    Text("Finances talks to Ollama only at 127.0.0.1, on this Mac, and never uses Ollama's cloud models. Your model sees what Apple Intelligence sees: totals, merchant names and categories, never your transactions one by one. Finances opens Ollama if it isn't running, loads the model when you ask a question, and frees the model's memory when you close Ask or quit Finances.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Turn off chat history?", isPresented: $confirmHistoryOff, titleVisibility: .visible) {
            Button("Turn Off and Delete Chats", role: .destructive) { app.keepsAskHistory = false }
        } message: {
            Text("Ask stops saving chats, and the ones saved on this Mac are deleted. This can't be undone.")
        }
        .confirmationDialog("Delete all chats?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Delete All Chats", role: .destructive) { app.clearAskHistory() }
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

    /// Turning it off asks first when there are chats it would delete.
    private var keepHistory: Binding<Bool> {
        Binding(get: { app.keepsAskHistory }, set: { on in
            if on || app.askHistory.chats.isEmpty { app.keepsAskHistory = on } else { confirmHistoryOff = true }
        })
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
            notes.append("This model is large for this Mac's memory. Answers may be slow, and other apps may slow down while Ask is open.")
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
