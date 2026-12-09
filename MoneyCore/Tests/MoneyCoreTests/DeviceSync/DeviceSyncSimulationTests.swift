import Foundation
import Testing
@testable import MoneyCore

/// Two devices, one transport that loses, repeats, delays, reorders and replays bundles, and a person who edits,
/// links banks, imports statements, turns sync off and on, pairs other devices, undoes, restores and deletes, all from
/// a seed (`TwoDeviceHarness.swift`, `TwoDeviceWorld.swift`, `TwoDeviceOps.swift`). After every step nothing secret
/// travels and the Mac never takes a bank; once things go quiet both devices hold the same data, no edit is lost, and
/// neither started over more than once for anything the person did.
@Suite struct DeviceSyncSimulationTests {
    /// Seeds for the random runs: `count` by default, 20 times that with `DEVICESYNC_SOAK=1`, the first n with
    /// `DEVICESYNC_SEEDS=n`, or just the one a failure names with `DEVICESYNC_SEED=<seed>` (to replay it).
    /// `DEVICESYNC_SEED_FROM=k` skips the first k of those, so a long soak can run in several processes: each new
    /// in-memory store leaves classes behind in the Objective-C runtime, and one process slows down after a few
    /// thousand runs.
    static func seeds(_ count: Int, salt: UInt64) -> [UInt64] {
        let env = ProcessInfo.processInfo.environment
        if let one = env["DEVICESYNC_SEED"].flatMap(UInt64.init) { return [one] }
        let soak = env["DEVICESYNC_SOAK"] == "1"
        let n = env["DEVICESYNC_SEEDS"].flatMap(Int.init) ?? (soak ? count * 20 : count)
        let from = min(max(env["DEVICESYNC_SEED_FROM"].flatMap(Int.init) ?? 0, 0), n)
        return (UInt64(from)..<UInt64(n)).map { $0 &* 0x9E37_79B9 &+ salt }
    }

    /// One seeded run; a broken invariant is recorded with the seed, the step and the last operations. At most
    /// `SimSlots.limit` runs at once (`DEVICESYNC_PARALLEL`, 4 by default), so a few thousand seeds don't hold a few
    /// thousand stores at once and the rest of the suite (its timing tests) keeps some cores.
    static func run(_ seed: UInt64, steps: Int, faults: SimWorld.Faults = SimWorld.Faults(),
                    mode: DeviceSyncMode? = nil) async throws {
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        let world = try await SimWorld(seed: seed, faults: faults)
        do {
            try await world.run(steps: steps, mode: mode)
        } catch let v as SimViolation {
            Issue.record(Comment(rawValue: v.description))
        } catch {
            Issue.record(Comment(rawValue: world.fail("threw \(error)").description))
        }
    }

    @Test(arguments: seeds(300, salt: 1))
    func randomEditsConvergeAfterQuiescence(seed: UInt64) async throws {
        try await Self.run(seed, steps: 40)
    }
}
