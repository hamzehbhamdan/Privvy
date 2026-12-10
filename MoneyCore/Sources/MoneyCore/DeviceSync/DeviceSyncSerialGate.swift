import Foundation

/// Lets one sync cycle run at a time; the rest wait their turn, first come first served. A waiter whose task is
/// cancelled leaves the line without ever holding the gate.
@MainActor
public final class DeviceSyncSerialGate {
    private var busy = false
    private var waiters: [(id: UInt64, resume: CheckedContinuation<Bool, Never>)] = []
    private var nextID: UInt64 = 0

    public init() {}

    public var isBusy: Bool { busy }
    public var waitingCount: Int { waiters.count }

    /// Waits for the gate. True once held (call `leave()` when done); false if the task was cancelled first.
    public func enter() async -> Bool {
        if Task.isCancelled { return false }
        if !busy {
            busy = true
            return true
        }
        let id = nextID
        nextID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                waiters.append((id, c))
            }
        } onCancel: {
            Task { @MainActor in self.drop(id) }
        }
    }

    /// Hands the gate to the next waiter, or frees it.
    public func leave() {
        guard !waiters.isEmpty else {
            busy = false
            return
        }
        waiters.removeFirst().resume.resume(returning: true)
    }

    private func drop(_ id: UInt64) {
        guard let i = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: i).resume.resume(returning: false)
    }
}
