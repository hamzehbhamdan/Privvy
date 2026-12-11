import MoneyCore
import SwiftUI

/// The top of a new chat in Ask, on the Mac: which model answers, Apple Intelligence or one of the person's Ollama
/// models. It's the same choice as Settings › Intelligence. Once the chat starts, Ask just names the model.
struct AskEnginePicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let ollama = app.ollama
        Menu {
            Picker("Answers from", selection: choice) {
                Label("Apple Intelligence", systemImage: "sparkles").tag(AIEngine.apple.id)
                if !models.isEmpty {
                    Section("Ollama") {
                        ForEach(models, id: \.self) { Label($0, systemImage: "cpu").tag(AIEngine.ollama($0).id) }
                    }
                }
            }
            .pickerStyle(.inline)
            if models.isEmpty, ollama.status == .stopped {
                Button("Start Ollama to See Your Models") { Task { await ollama.open() } }
            }
            Divider()
            Button("Intelligence Settings…") {
                AppProfile.defaults.set(MacSettingsView.intelligenceTab, forKey: MacSettingsView.tabKey)
                openSettings()
            }
        } label: {
            HStack(spacing: 4) {
                Label(ollama.engine.name, systemImage: ollama.usable ? "cpu" : "sparkles")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).accessibilityHidden(true)
            }
            .font(Typography.tiny).foregroundStyle(Theme.muted)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose which model answers")
        .accessibilityLabel("Answers from \(ollama.engine.name)")
        // Lists what's installed; it doesn't start Ollama or load anything.
        .task { await ollama.refresh() }
    }

    /// Installed Ollama models that can answer, and the chosen one while Ollama isn't running to list them.
    private var models: [String] {
        var names = app.ollama.choices.map(\.name)
        if app.ollama.enabled, let m = app.ollama.model, !names.contains(m) { names.insert(m, at: 0) }
        return names
    }

    private var choice: Binding<String> {
        Binding(get: { app.ollama.engine.id }, set: { id in
            switch AIEngine(id: id) {
            case .apple:
                app.ollama.enabled = false
            case .ollama(let m):
                app.ollama.model = m
                app.ollama.enabled = true
            }
        })
    }
}
