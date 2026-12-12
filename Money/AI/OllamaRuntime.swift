import Foundation
import MoneyCore
import Observation
#if os(macOS)
import AppKit
#endif

/// The person's own Ollama model, on this Mac (Settings › Intelligence). Off unless they turn it on.
///
/// The model only takes memory while something needs it: Ask from the first question until the chat closes, and a
/// "sort again" or "check again" while it runs. Then it's unloaded. Finances opens Ollama when it isn't running and
/// leaves it in the menu bar (it ignores a request to quit, and uses little memory without a model loaded).
/// Everything goes to 127.0.0.1 (`OllamaClient`), and models that run on Ollama's servers are never used.
@MainActor @Observable
final class OllamaRuntime {
    /// What needs the model right now.
    enum Holder: Hashable { case ask, sorting, cli }

    enum Status: Equatable {
        /// Not checked yet this launch.
        case unknown
        /// No Ollama app on this Mac and nothing answering at 127.0.0.1:11434.
        case notInstalled
        /// Installed but not running.
        case stopped
        case starting
        /// Running, with this version; no model loaded by Finances.
        case running(String)
        case loading(String)
        /// The model is in memory.
        case ready(String)
        case failed(String)
    }

    /// Only the Mac runs Ollama; on iPhone this stays off, and so does the sync test profile (Debug), which reaches
    /// nothing outside the app.
    static var isSupported: Bool {
        #if DEBUG
        // End-to-end runs of the command-line tool reach a local Ollama with made-up data: only the test profile, and
        // only when asked for at launch.
        if Device.isMac, AppProfile.isSyncTest, ProcessInfo.processInfo.arguments.contains("-testOllama") { return true }
        #endif
        return Device.isMac && !AppProfile.isSyncTest
    }
    static let appBundleID = "com.electron.ollama"
    static let downloadURL = URL(string: "https://ollama.com/download")!
    private static let enabledKey = "ollama.enabled", modelKey = "ollama.model", thinkKey = "ollama.think"

    var enabled: Bool {
        didSet {
            AppProfile.defaults.set(enabled, forKey: Self.enabledKey)
            if !enabled { holders.removeAll(); Task { await stop() } }
        }
    }

    /// The chosen model's name ("gemma4:26b").
    var model: String? {
        didSet {
            AppProfile.defaults.set(model, forKey: Self.modelKey)
            // A different model: free the old one now rather than when the chat closes.
            if let old = loadedByUs, old != model { Task { try? await client.unload(old) }; loadedByUs = nil }
        }
    }

    /// Let a model that can reason first do so before answering (slower).
    var think: Bool { didSet { AppProfile.defaults.set(think, forKey: Self.thinkKey) } }

    private(set) var status: Status = .unknown
    /// Every model installed in Ollama, cloud ones included (they're shown as not usable).
    private(set) var models: [OllamaModel] = []
    private(set) var holders: Set<Holder> = []
    /// The model Finances loaded (one that was already loaded is left as it was).
    private var loadedByUs: String?
    @ObservationIgnored private let client = OllamaClient()
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    init() {
        let d = AppProfile.defaults
        enabled = d.bool(forKey: Self.enabledKey)
        model = d.string(forKey: Self.modelKey)
        think = d.bool(forKey: Self.thinkKey)
        #if os(macOS)
        // Quitting Finances frees the model at once instead of leaving it in memory for Ollama's 20 minutes.
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopBeforeQuitting() }
        }
        #endif
    }

    /// True when questions go to Ollama.
    var usable: Bool { Self.isSupported && enabled && model != nil }

    /// Which engine answers and sorts.
    var engine: AIEngine { usable ? .ollama(model ?? "") : .apple }

    /// The chosen model as Ollama lists it, once listed.
    var current: OllamaModel? { models.first { $0.name == model } }

    /// Models Finances can use: on this Mac, and able to call tools.
    var choices: [OllamaModel] { models.filter { !$0.isRemote && $0.supportsTools } }

    /// What to send as `think`: only for models that can reason, and nil for the rest (Ollama refuses it there).
    func thinking(forAnswers: Bool) -> Bool? {
        guard current?.canThink == true else { return nil }
        return forAnswers ? think : false
    }

    /// Why a model can't be chosen, nil when it can.
    static func whyNot(_ m: OllamaModel) -> String? {
        if m.isRemote { return "runs on Ollama's servers" }
        if !m.supportsTools { return "can't use tools" }
        return nil
    }

    /// True when Ollama is on this Mac (the app), whether or not it's running.
    var installed: Bool {
        #if os(macOS)
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.appBundleID) != nil
        #else
        false
        #endif
    }

    // MARK: Status

    /// Checks whether Ollama is running and lists its models. Doesn't start anything.
    func refresh() async {
        guard Self.isSupported else { return }
        do {
            let version = try await client.version()
            models = try await client.models()
            if !isBusy { status = loadedByUs.map { .ready($0) } ?? .running(version) }
            // The first time, pick the biggest model that fits comfortably in this Mac's memory.
            if model == nil || !choices.contains(where: { $0.name == model }) { model = Self.pick(from: choices) ?? model }
        } catch {
            models = []
            if !isBusy { status = installed ? .stopped : .notInstalled }
        }
    }

    private var isBusy: Bool {
        switch status {
        case .starting, .loading: true
        default: false
        }
    }

    /// The largest model under 60% of memory, else the smallest.
    static func pick(from models: [OllamaModel]) -> String? {
        let budget = Int64(Double(ProcessInfo.processInfo.physicalMemory) * 0.6)
        let fits = models.filter { $0.sizeBytes <= budget }.max { $0.sizeBytes < $1.sizeBytes }
        return (fits ?? models.min { $0.sizeBytes < $1.sizeBytes })?.name
    }

    /// True when the model is big for this Mac's memory, so answers may be slow and other apps squeezed.
    var isLarge: Bool {
        guard let m = current else { return false }
        return Double(m.sizeBytes) > Double(ProcessInfo.processInfo.physicalMemory) * 0.6
    }

    // MARK: Start and stop

    /// Starts Ollama if needed and loads the model, for `holder`. Returns the model's name.
    /// Call `release` when done, whether this succeeded or not.
    @discardableResult
    func prepare(_ holder: Holder) async throws -> String {
        guard usable, let model else { throw OllamaError.notRunning }
        OllamaAsk.trace("prepare \(holder)")
        defer { OllamaAsk.trace("prepare done") }
        holders.insert(holder)
        try await startServer()
        if models.isEmpty || current == nil { models = (try? await client.models()) ?? models }
        guard let info = current else { throw OllamaError.modelMissing(model) }
        if info.isRemote { throw OllamaError.remoteModel(model) }
        let inMemory = (try? await client.loaded()) ?? []
        if !inMemory.contains(model) {
            let before = status
            status = .loading(model)
            do {
                try await client.load(model)
            } catch {
                if error is CancellationError || Task.isCancelled {
                    // Stopped while it loaded (Esc in `finances`): nothing failed, so the status is put back. Ollama
                    // may finish the load anyway, so the model counts as Finances' own and `release` unloads it.
                    status = before
                    loadedByUs = model
                } else {
                    status = .failed(error.localizedDescription)
                }
                throw error
            }
            loadedByUs = model
        }
        status = .ready(model)
        return model
    }

    /// `holder` is done with the model. When nothing else needs it, it's unloaded.
    func release(_ holder: Holder) {
        OllamaAsk.trace("release \(holder) (held: \(holders.map { "\($0)" }.sorted()))")
        guard holders.remove(holder) != nil, holders.isEmpty else { return }
        Task { await stop() }
    }

    /// Starts Ollama for Settings, so its models can be listed.
    func open() async {
        guard Self.isSupported else { return }
        try? await startServer()
        await refresh()
    }

    private func startServer() async throws {
        if let v = try? await client.version() {
            if case .unknown = status { status = .running(v) }
            return
        }
        #if os(macOS)
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.appBundleID) else {
            status = .notInstalled
            throw OllamaError.notRunning
        }
        let before = status
        status = .starting
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: config)
        for _ in 0..<60 {
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                // Stopped while Ollama started: the status is put back. Left "starting", `refresh` wouldn't update
                // it until the next question.
                status = before
                throw error
            }
            if let v = try? await client.version() {
                status = .running(v)
                return
            }
        }
        status = .failed("Ollama didn't start.")
        throw OllamaError.notRunning
        #else
        status = .notInstalled
        throw OllamaError.notRunning
        #endif
    }

    /// Unloads the model Finances loaded, unless something needs it again by then.
    private func stop() async {
        OllamaAsk.trace("stop: unloading \(loadedByUs ?? "nothing")")
        guard let m = loadedByUs, holders.isEmpty else { return }
        loadedByUs = nil
        try? await client.unload(m)
        if holders.isEmpty, case .ready = status { await refresh() }
    }

    /// Finances is quitting: unload now, waiting at most a second and a half.
    private func stopBeforeQuitting() {
        guard let m = loadedByUs else { return }
        var request = URLRequest(url: OllamaClient.baseURL.appendingPathComponent("api/generate"), timeoutInterval: 1.5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(JSONValue.object(["model": .string(m), "keep_alive": 0]).jsonText.utf8)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + 1.5)
    }
}

extension OllamaRuntime {
    /// The person's model for Ask, loaded on `holder`'s claim.
    func asker(_ holder: Holder) -> OllamaAskModel { OllamaAskModel(runtime: self, holder: holder) }
}

/// The person's Ollama model as Ask uses it (`AskEngine`).
struct OllamaAskModel: AskLocalModel {
    let runtime: OllamaRuntime
    let holder: OllamaRuntime.Holder

    var usable: Bool { runtime.usable }
    var name: String { runtime.engine.name }
    func prepare() async throws -> (model: String, think: Bool?) {
        (try await runtime.prepare(holder), runtime.thinking(forAnswers: true))
    }
    var client: any OllamaChatting { OllamaClient() }
}
