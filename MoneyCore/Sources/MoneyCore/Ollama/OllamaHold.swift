// The person's Ollama model as the Mac holds it: what needs it, whether Finances loaded it, and the status Settings and
// Ask show. The Mac app's `OllamaRuntime` starts Ollama and lists its models; this loads the model and unloads it, and
// keeps the status true when a start or a load is stopped. It lives here, not in the app, so a fake Ollama can test it.
import Foundation
import Observation

@MainActor @Observable
public final class OllamaHold {
    /// What needs the model right now.
    public enum Holder: Hashable, Sendable { case ask, sorting, cli }

    public enum Status: Equatable, Sendable {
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

        /// Starting Ollama or loading the model.
        public var isBusy: Bool {
            switch self {
            case .starting, .loading: true
            default: false
            }
        }
    }

    public var status: Status = .unknown
    public private(set) var holders: Set<Holder> = []
    /// The model Finances loaded (one that was already loaded is left as it was).
    public private(set) var loadedByUs: String?
    /// The model `stop` is unloading: Ollama lists it until the unload lands, but it's going.
    private var unloading: String?
    /// Run after the model Finances loaded is unloaded while it showed as ready: the runtime checks Ollama again.
    @ObservationIgnored public var afterUnload: @MainActor () async -> Void = {}
    @ObservationIgnored private let client: OllamaClient

    public init(client: OllamaClient = OllamaClient()) {
        self.client = client
    }

    /// `holder` needs the model from now on; `release` when done, whether the load worked or not.
    public func hold(_ holder: Holder) {
        holders.insert(holder)
    }

    /// `holder` is done with the model. When nothing else needs it, it's unloaded.
    public func release(_ holder: Holder) {
        OllamaAsk.trace("release \(holder) (held: \(holders.map { "\($0)" }.sorted()))")
        guard holders.remove(holder) != nil, holders.isEmpty else { return }
        Task { await stop() }
    }

    /// Nothing needs the model any more (Ollama was turned off): it's unloaded.
    public func releaseAll() {
        holders.removeAll()
        Task { await stop() }
    }

    /// The model Finances loaded isn't the chosen one any more: it's freed now rather than when the chat closes.
    public func unloadOther(than model: String?) {
        guard let old = loadedByUs, old != model else { return }
        loadedByUs = nil
        Task { [client] in try? await client.unload(old) }
    }

    /// Loads `model` unless it's already in memory (and not being unloaded), then shows it ready. A model that was
    /// already loaded isn't Finances' own, and is left as it was.
    public func load(_ model: String) async throws {
        let inMemory = (try? await client.loaded()) ?? []
        // Stopped while asking, the list came back empty: going on would load (and later unload) a model something
        // else may have loaded. Only a model Finances loaded itself is ever unloaded.
        try Task.checkCancellation()
        if !inMemory.contains(model) || model == unloading {
            do {
                try await whileBusy(.loading(model)) { [client] in try await client.load(model) }
            } catch {
                guard error is CancellationError || Task.isCancelled else {
                    status = .failed(error.localizedDescription)
                    throw error
                }
                // Stopped while it loaded (Esc in `finances`): nothing failed. Ollama may finish the load anyway, so
                // the model counts as Finances' own. If everything that needed it let go meanwhile (the chat closed
                // while it loaded), it's unloaded now: `release` found nothing to unload then, and nothing will use it.
                loadedByUs = model
                if holders.isEmpty { Task { await stop() } }
                throw error
            }
            // Finished: the caller is about to use the model, so it stays even if the chat closed meanwhile.
            loadedByUs = model
        }
        status = .ready(model)
    }

    /// Runs a start or a load of Ollama's with `busy` showing. Stopped (the task was cancelled), nothing failed: what
    /// showed before is put back, as long as `busy` still shows and what showed before wasn't another start or load
    /// (that one settles the status itself, and putting back its "busy" after it finished would leave it for good:
    /// `refresh` never replaces a busy status). Any other error is the caller's to show.
    public func whileBusy(_ busy: Status, _ work: () async throws -> Void) async throws {
        let before = status
        status = busy
        do {
            try await work()
        } catch {
            if error is CancellationError || Task.isCancelled, status == busy, !before.isBusy { status = before }
            throw error
        }
    }

    /// Unloads the model Finances loaded, unless something needs it again by then.
    public func stop() async {
        OllamaAsk.trace("stop: unloading \(loadedByUs ?? "nothing")")
        guard let m = loadedByUs, holders.isEmpty else { return }
        loadedByUs = nil
        unloading = m
        try? await client.unload(m)
        unloading = nil
        if holders.isEmpty, case .ready = status { await afterUnload() }
    }
}
