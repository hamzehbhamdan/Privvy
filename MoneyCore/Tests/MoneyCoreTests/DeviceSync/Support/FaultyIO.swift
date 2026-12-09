import Foundation
@testable import MoneyCore

// Fault injection for the apply sequence (Task 10b): a wrapper over any `DeviceSyncIO` that can throw, or "crash" (the
// app is killed: this call and everything after it does nothing until `relaunch()`), just before or just after each
// step of an apply, and that can behave as a locked iPhone (files unreadable before the first unlock).

/// The writes of an apply, in the order it makes them.
enum ApplyStep: String, CaseIterable, Sendable, CustomStringConvertible {
    case saveUndo, saveJournal, writeStore, saveState, writeExtras, deleteJournal
    var description: String { rawValue }
}

enum FaultSide: String, CaseIterable, Sendable {
    case before, after
}

enum FaultKind: Sendable {
    /// The app is killed: the call stops and nothing else runs until `relaunch()`. After a step, the step's effect stays.
    case crash
    /// The call throws and the app carries on (a disk that's full).
    case fail
}

struct FaultPoint: Sendable, Hashable, CustomStringConvertible {
    var step: ApplyStep
    var side: FaultSide

    var description: String { "\(side.rawValue) \(step.rawValue)" }

    /// Both sides of every step.
    static var all: [FaultPoint] {
        ApplyStep.allCases.flatMap { step in FaultSide.allCases.map { FaultPoint(step: step, side: $0) } }
    }
}

struct FaultyIOCrash: Error {}
struct FaultyIOWriteFailed: Error {}

actor FaultyIO {
    private let inner: DeviceSyncIO
    private var armed: (point: FaultPoint, kind: FaultKind)?
    private var dead = false
    private var locked = false
    /// True once the armed fault went off.
    private(set) var fired = false

    init(_ inner: DeviceSyncIO) { self.inner = inner }

    func arm(_ point: FaultPoint, _ kind: FaultKind = .crash) {
        armed = (point, kind)
        fired = false
    }

    /// The app opens again: nothing is armed, the files are as the crash left them.
    func relaunch() {
        dead = false
        armed = nil
    }

    /// An iPhone that hasn't been unlocked since it started: sync's files and the store can't be read (`on`), until
    /// it's unlocked (`off`).
    func lock(_ on: Bool) { locked = on }

    private func gate(_ step: ApplyStep, _ side: FaultSide) throws {
        if dead { throw FaultyIOCrash() }
        guard let armed, armed.point == FaultPoint(step: step, side: side), !fired else { return }
        fired = true
        switch armed.kind {
        case .crash:
            dead = true
            throw FaultyIOCrash()
        case .fail:
            throw FaultyIOWriteFailed()
        }
    }

    private func readGate() throws {
        if dead { throw FaultyIOCrash() }
        if locked { throw DeviceSyncError.filesUnavailable }
    }

    private func step<T>(_ step: ApplyStep, _ work: () async throws -> T) async throws -> T {
        try gate(step, .before)
        let result = try await work()
        try gate(step, .after)
        return result
    }

    nonisolated var io: DeviceSyncIO {
        DeviceSyncIO(
            exportStore: { try await self.read { try await self.inner.exportStore() } },
            writeStore: { payload, mark in try await self.step(.writeStore) { try await self.inner.writeStore(payload, mark) } },
            readExtras: { try await self.read { try await self.inner.readExtras() } },
            writeExtras: { extras in try await self.step(.writeExtras) { try await self.inner.writeExtras(extras) } },
            saveState: { state in try await self.step(.saveState) { try await self.inner.saveState(state) } },
            undoExists: {
                guard await self.isReadable else { return false }
                return await self.inner.undoExists()
            },
            loadUndo: {
                guard await self.isReadable else { return nil }
                return await self.inner.loadUndo()
            },
            saveUndo: { copy in try await self.step(.saveUndo) { try await self.inner.saveUndo(copy) } },
            deleteUndo: { if await self.isAlive { await self.inner.deleteUndo() } },
            readJournal: { try await self.read { try await self.inner.readJournal() } },
            saveJournal: { journal in try await self.step(.saveJournal) { try await self.inner.saveJournal(journal) } },
            deleteJournal: { try await self.step(.deleteJournal) { try await self.inner.deleteJournal() } })
    }

    private func read<T>(_ work: () async throws -> T) async throws -> T {
        try readGate()
        return try await work()
    }

    private var isAlive: Bool { !dead }
    private var isReadable: Bool { !dead && !locked }
}
