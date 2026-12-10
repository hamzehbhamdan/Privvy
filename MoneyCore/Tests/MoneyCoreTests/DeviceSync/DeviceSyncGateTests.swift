import Foundation
import Testing
@testable import MoneyCore

@MainActor
@Suite struct DeviceSyncGateTests {
    @MainActor final class Trace {
        var inside = 0
        var most = 0
        var order: [Int] = []
    }

    @Test func cyclesRunOneAtATimeInTurn() async {
        let gate = DeviceSyncSerialGate()
        let trace = Trace()
        // The first holds the gate while the others queue up behind it.
        #expect(await gate.enter())
        var waiters: [Task<Void, Never>] = []
        for i in 0..<5 {
            waiters.append(Task { @MainActor in
                guard await gate.enter() else { return }
                trace.inside += 1
                trace.most = max(trace.most, trace.inside)
                trace.order.append(i)
                try? await Task.sleep(for: .milliseconds(5))
                trace.inside -= 1
                gate.leave()
            })
            // Let each one reach the gate before the next starts, so the queue order is known.
            while gate.waitingCount < i + 1 { await Task.yield() }
        }
        gate.leave()
        for w in waiters { await w.value }
        #expect(trace.most == 1)
        #expect(trace.order == [0, 1, 2, 3, 4])
        #expect(!gate.isBusy)
    }

    @Test func aCancelledWaiterLeavesTheLine() async {
        let gate = DeviceSyncSerialGate()
        #expect(await gate.enter())
        let waiter = Task { @MainActor in await gate.enter() }
        while gate.waitingCount < 1 { await Task.yield() }
        waiter.cancel()
        // It gives up without ever holding the gate, and doesn't block the ones after it.
        #expect(await waiter.value == false)
        #expect(gate.waitingCount == 0)
        gate.leave()
        #expect(!gate.isBusy)
        #expect(await gate.enter())
        gate.leave()
    }

    @Test func anAlreadyCancelledTaskDoesNotEnter() async {
        let gate = DeviceSyncSerialGate()
        #expect(await gate.enter())
        let waiter = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await gate.enter()
        }
        #expect(await waiter.value == false)
        gate.leave()
        #expect(!gate.isBusy)
    }
}
