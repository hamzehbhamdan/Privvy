// The per-profile locks beside the CLI's socket: one launch at a time from `finances`, and one Finances per profile.
// On real files in the temp folder. A lock file is made when missing and never deleted, by the code or by these tests.
#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI file lock", .timeLimit(.minutes(1)))
struct CLIFileLockTests {
    static func path() -> String {
        let hex = String(format: "%08x", UInt32.random(in: .min ... .max))
        return FileManager.default.temporaryDirectory.appendingPathComponent("fx-\(hex).lock").path
    }

    /// Runs `body` on a dispatch thread, off the Swift concurrency pool: a lock that waits blocks its thread.
    static func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: body()) } }
    }

    @Test func namesSitBesideTheSocket() {
        #expect(CLINames.launchLockName(testProfile: false) == "finances.launch.lock")
        #expect(CLINames.launchLockName(testProfile: true) == "finances-test.launch.lock")
        #expect(CLINames.instanceLockName(testProfile: false) == "finances.instance.lock")
        #expect(CLINames.instanceLockName(testProfile: true) == "finances-test.instance.lock")
        let container = URL(fileURLWithPath: "/Users/x/Library/Group Containers/\(CLINames.group)")
        #expect(CLINames.lockPath(container: container, name: CLINames.instanceLockName(testProfile: true))
            == "/Users/x/Library/Group Containers/\(CLINames.group)/finances-test.instance.lock")
        #expect(URL(fileURLWithPath: CLINames.lockPath(container: container, name: "a.lock")).deletingLastPathComponent()
            == URL(fileURLWithPath: CLINames.socketPath(container: container, testProfile: false)!).deletingLastPathComponent())
    }

    @Test func takesAFreeLockAndMakesAnOwnerOnlyFile() throws {
        let path = Self.path()
        #expect(!FileManager.default.fileExists(atPath: path))
        guard case .acquired(let lock) = CLIFileLock.acquire(path: path) else {
            Issue.record("a free lock wasn't taken")
            return
        }
        #expect(FileManager.default.fileExists(atPath: path))
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        lock.release()
        lock.release()   // again: nothing happens
        #expect(FileManager.default.fileExists(atPath: path), "the file is never deleted")
    }

    @Test func aHeldLockIsHeldForEveryoneElse() {
        let path = Self.path()
        guard case .acquired(let first) = CLIFileLock.acquire(path: path) else {
            Issue.record("first")
            return
        }
        // Another open of the same file, as another process would make: the lock belongs to the open file.
        if case .held = CLIFileLock.acquire(path: path) {} else { Issue.record("a second taker should find it held") }
        #expect(CLIFileLock.isHeld(path: path))
        #expect(CLIFileLock.isHeld(path: path), "asking doesn't take it")
        first.release()
        #expect(!CLIFileLock.isHeld(path: path))
        guard case .acquired(let again) = CLIFileLock.acquire(path: path) else {
            Issue.record("free again after release")
            return
        }
        again.release()
    }

    @Test func endsWithItsOwner() {
        let path = Self.path()
        do {
            guard case .acquired = CLIFileLock.acquire(path: path) else {
                Issue.record("first")
                return
            }
        }
        // The lock object is gone, and with it the open file: the lock is free.
        #expect(!CLIFileLock.isHeld(path: path))
    }

    @Test func askingNeverMakesTheFile() {
        let path = Self.path()
        #expect(!CLIFileLock.isHeld(path: path))
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func waitsForTheHolderUntilItsDeadline() async {
        let path = Self.path()
        guard case .acquired(let first) = CLIFileLock.acquire(path: path) else {
            Issue.record("first")
            return
        }
        let timedOut = await Self.offPool { () -> (held: Bool, waited: Duration) in
            let start = ContinuousClock.now
            let outcome = CLIFileLock.acquire(path: path, waitingUntil: .now + .milliseconds(300))
            if case .held = outcome { return (true, start.duration(to: .now)) }
            return (false, start.duration(to: .now))
        }
        #expect(timedOut.held)
        #expect(timedOut.waited >= .milliseconds(250) && timedOut.waited < .seconds(5))

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { first.release() }
        let got = await Self.offPool { () -> Bool in
            if case .acquired(let lock) = CLIFileLock.acquire(path: path, waitingUntil: .now + .seconds(10)) {
                lock.release()
                return true
            }
            return false
        }
        #expect(got, "taken once the holder let go")
    }

    /// Anything but "held" is a failure, which callers treat as "go on without the lock".
    @Test func otherFailuresAreNotHeld() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("fx-missing-\(UUID().uuidString)").appendingPathComponent("a.lock").path
        if case .failed(let error) = CLIFileLock.acquire(path: missing) {
            #expect(error == ENOENT)
        } else {
            Issue.record("a lock in a folder that isn't there should fail")
        }
        #expect(!CLIFileLock.isHeld(path: missing))

        // A link at the name is never followed, so nothing is made where it points.
        let target = Self.path()
        let link = Self.path()
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        if case .failed(let error) = CLIFileLock.acquire(path: link) {
            #expect(error == ELOOP)
        } else {
            Issue.record("a link should be refused")
        }
        #expect(!CLIFileLock.isHeld(path: link))
        #expect(!FileManager.default.fileExists(atPath: target))
    }
}
#endif
