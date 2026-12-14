import Foundation
import Synchronization
import Testing
@testable import MoneyCore

/// A request the test lets through when it says so. Stopped while it waits, it throws as URLSession does.
private final class Gate: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() { (stream, continuation) = AsyncStream.makeStream() }

    func open() { continuation.finish() }

    func wait() async throws {
        for await _ in stream {}
        if Task.isCancelled { throw URLError(.cancelled) }
    }
}

/// Ollama as the test scripts it: `api/ps` lists `inMemory`; each load, and each unload, waits at the next gate for
/// it, if there is one.
private final class ScriptedOllama: HTTPTransport {
    private struct State {
        var inMemory: [String] = []
        var gates: [Gate] = []
        var unloadGates: [Gate] = []
        var sent: [String] = []
        var stopWhileListing = false
        var failLoads = false
    }
    private let state = Mutex(State())

    var sent: [String] { state.withLock { $0.sent } }
    func setInMemory(_ models: [String]) { state.withLock { $0.inMemory = models } }
    func addGate(_ gate: Gate) { state.withLock { $0.gates.append(gate) } }
    func addUnloadGate(_ gate: Gate) { state.withLock { $0.unloadGates.append(gate) } }
    /// The next `api/ps` is stopped, as Esc in `finances` stops the request it lands on.
    func stopWhileListing() { state.withLock { $0.stopWhileListing = true } }
    func failLoads() { state.withLock { $0.failLoads = true } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if Task.isCancelled { throw URLError(.cancelled) }
        let body = try? JSONDecoder().decode(JSONValue.self, from: request.body)
        let model = body?["model"]?.string ?? ""
        switch request.url.path {
        case "/api/ps":
            let (stop, models) = state.withLock { s in
                s.sent.append("ps")
                defer { s.stopWhileListing = false }
                return (s.stopWhileListing, s.inMemory)
            }
            if stop {
                withUnsafeCurrentTask { $0?.cancel() }
                throw URLError(.cancelled)
            }
            let list = models.map { "{\"name\":\"\($0)\"}" }.joined(separator: ",")
            return HTTPResponse(status: 200, data: Data("{\"models\":[\(list)]}".utf8))
        case "/api/generate" where body?["keep_alive"]?.number == 0:
            let gate = state.withLock { s in
                s.sent.append("unload \(model)")
                return s.unloadGates.isEmpty ? nil : s.unloadGates.removeFirst()
            }
            try await gate?.wait()
            return HTTPResponse(status: 200, data: Data("{}".utf8))
        default:
            let (gate, fail) = state.withLock { s in
                s.sent.append("load \(model)")
                return (s.gates.isEmpty ? nil : s.gates.removeFirst(), s.failLoads)
            }
            try await gate?.wait()
            if fail { return HTTPResponse(status: 500, data: Data("{\"error\":\"out of memory\"}".utf8)) }
            state.withLock { $0.inMemory.append(model) }
            return HTTPResponse(status: 200, data: Data("{}".utf8))
        }
    }
}

@MainActor
@Suite("Ollama hold")
struct OllamaHoldTests {
    private let ollama = ScriptedOllama()
    private let hold: OllamaHold

    init() {
        hold = OllamaHold(client: OllamaClient(transport: ollama))
        hold.status = .running("0.40.19")
    }

    /// Waits up to two seconds for `condition`, which the hold's own tasks make true.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 2000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return condition()
    }

    @Test func aModelFinancesLoadedIsUnloadedWhenNothingNeedsIt() async throws {
        hold.hold(.sorting)
        hold.hold(.lists)
        try await hold.load("m")
        #expect(hold.status == .ready("m") && hold.loadedByUs == "m")
        #expect(ollama.sent == ["ps", "load m"])
        hold.release(.sorting)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!ollama.sent.contains("unload m") && hold.loadedByUs == "m")
        hold.release(.lists)
        #expect(await eventually { ollama.sent.last == "unload m" && hold.loadedByUs == nil })
    }

    @Test func aModelSomethingElseLoadedIsLeftAsItWas() async throws {
        ollama.setInMemory(["m"])
        hold.hold(.sorting)
        try await hold.load("m")
        #expect(hold.status == .ready("m") && hold.loadedByUs == nil)
        hold.release(.sorting)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(ollama.sent == ["ps"])
    }

    @Test func aFailedLoadSaysWhy() async {
        ollama.failLoads()
        hold.hold(.sorting)
        await #expect(throws: OllamaError.self) { try await hold.load("m") }
        guard case .failed = hold.status else { Issue.record("\(hold.status)"); return }
        #expect(hold.loadedByUs == nil)
    }

    /// Stopped while it asks what's in memory: the empty answer it got isn't taken as "not loaded", so a model
    /// something else loaded is never loaded again, counted as Finances' own, and unloaded when Finances lets go.
    @Test func aStopWhileListingNeverClaimsAModel() async {
        ollama.setInMemory(["m"])
        ollama.stopWhileListing()
        hold.hold(.lists)
        let load = Task { try await hold.load("m") }
        await #expect(throws: CancellationError.self) { try await load.value }
        #expect(hold.loadedByUs == nil && hold.status == .running("0.40.19"))
        #expect(ollama.sent == ["ps"])
        hold.release(.lists)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(ollama.sent == ["ps"])
    }

    /// Two prepares at once (Ask and `finances`): the second puts up "loading" over the first's. The first finishes;
    /// then the second is stopped. The status stays the true one, ready, instead of going back to the first's
    /// "loading", which `refresh` would never clear.
    @Test func overlappingLoadsEndReady() async throws {
        let first = Gate(), second = Gate()
        ollama.addGate(first)
        ollama.addGate(second)
        hold.hold(.sorting)
        hold.hold(.lists)
        let a = Task { try await hold.load("m") }
        #expect(await eventually { ollama.sent.filter { $0 == "load m" }.count == 1 })
        let b = Task { try await hold.load("m") }
        #expect(await eventually { ollama.sent.filter { $0 == "load m" }.count == 2 })
        first.open()
        try await a.value
        #expect(hold.status == .ready("m"))
        b.cancel()
        await #expect(throws: CancellationError.self) { try await b.value }
        #expect(hold.status == .ready("m"))
        #expect(!hold.status.isBusy)
    }

    /// The same for starting Ollama: a second start stopped after the first finished leaves the status as it is.
    @Test func overlappingStartsEndRunning() async throws {
        let first = Gate(), second = Gate()
        hold.status = .stopped
        let a = Task { try await hold.whileBusy(.starting) { try await first.wait(); hold.status = .running("0.40.19") } }
        #expect(await eventually { hold.status == .starting })
        let b = Task { try await hold.whileBusy(.starting) { try await second.wait() } }
        try? await Task.sleep(for: .milliseconds(5))
        first.open()
        try await a.value
        b.cancel()
        _ = try? await b.value
        #expect(hold.status == .running("0.40.19"))
    }

    /// The chat closed while the model loaded, then the load was stopped: the model Ollama may still finish loading
    /// is unloaded, rather than staying in memory for Ollama's 20 minutes.
    @Test func aLoadStoppedAfterTheChatClosedIsUnloaded() async {
        let gate = Gate()
        ollama.addGate(gate)
        hold.hold(.lists)
        let load = Task { try await hold.load("m") }
        #expect(await eventually { hold.status == .loading("m") })
        hold.release(.lists)
        try? await Task.sleep(for: .milliseconds(5))
        load.cancel()
        _ = try? await load.value
        #expect(await eventually { ollama.sent.last == "unload m" && hold.loadedByUs == nil })
    }

    /// The chat closed while the model loaded, but the load finished: its question is about to use the model, so it
    /// stays, as Finances' own, and the next release unloads it (unloading it now would make the question load it
    /// again, with no owner to unload it after).
    @Test func aLoadThatFinishesAfterTheChatClosedStaysForItsQuestion() async throws {
        let gate = Gate()
        ollama.addGate(gate)
        hold.hold(.sorting)
        let load = Task { try await hold.load("m") }
        #expect(await eventually { hold.status == .loading("m") })
        hold.release(.sorting)
        try? await Task.sleep(for: .milliseconds(5))
        gate.open()
        try await load.value
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!ollama.sent.contains("unload m"))
        #expect(hold.status == .ready("m") && hold.loadedByUs == "m")
        hold.hold(.sorting)
        hold.release(.sorting)
        #expect(await eventually { ollama.sent.last == "unload m" && hold.loadedByUs == nil })
    }

    /// A question starts while the model Finances loaded is being unloaded (the chat closed and opened again). Ollama
    /// still lists the model, but it's going: it's loaded again, as Finances' own, so the next release unloads it
    /// rather than leaving the question's reload in memory for Ollama's 20 minutes.
    @Test func aLoadDuringTheUnloadIsFinancesOwn() async throws {
        let unload = Gate()
        ollama.addUnloadGate(unload)
        hold.hold(.sorting)
        try await hold.load("m")
        hold.release(.sorting)
        #expect(await eventually { ollama.sent.last == "unload m" })
        hold.hold(.sorting)
        try await hold.load("m")
        unload.open()
        #expect(hold.loadedByUs == "m" && hold.status == .ready("m"))
        #expect(ollama.sent == ["ps", "load m", "unload m", "ps", "load m"])
        hold.release(.sorting)
        #expect(await eventually { ollama.sent.count == 6 && ollama.sent.last == "unload m" })
    }

    /// Stopped while it loads: nothing failed, so what showed before is put back; Ollama may finish the load, so the
    /// model counts as Finances' own.
    @Test func aLoadStoppedPutsTheStatusBack() async {
        let gate = Gate()
        ollama.addGate(gate)
        hold.hold(.lists)
        let load = Task { try await hold.load("m") }
        #expect(await eventually { hold.status == .loading("m") })
        load.cancel()
        await #expect(throws: CancellationError.self) { try await load.value }
        #expect(hold.status == .running("0.40.19") && hold.loadedByUs == "m")
    }
}
