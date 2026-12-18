// One Finances per profile. From the first moment of launch, before the store opens, Finances takes its profile's
// instance lock (CLINames) in the group container and holds it for as long as it runs. A second copy on the same
// profile, however it was started, finds the lock held and quits before it touches anything. `finances` reads the same
// lock to tell "Finances is running but not answering" from "Finances isn't running". If the lock can't be taken for
// any other reason, Finances launches anyway.
import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "cli")

@MainActor
enum CLIInstanceLock {
    /// Held until the process ends; never released, and its file never deleted.
    private static var held: CLIFileLock?

    /// False only when another Finances on this profile holds the lock. It tries for half a second, so a `finances`
    /// that takes the lock for an instant to see whether it's held can't make a launch quit.
    static func take() -> Bool {
        guard held == nil else { return true }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: CLINames.group)
        else {
            log.error("instance lock skipped: no group container code=\(-1, privacy: .public)")
            return true
        }
        let name = CLINames.instanceLockName(testProfile: AppProfile.isSyncTest)
        switch CLIFileLock.acquire(path: CLINames.lockPath(container: container, name: name),
                                   waitingUntil: .now + .milliseconds(500)) {
        case .acquired(let lock):
            held = lock
            return true
        case .held:
            log.notice("another Finances runs this profile; quitting code=\(0, privacy: .public)")
            return false
        case .failed(let error):
            log.error("instance lock failed code=\(Int(error), privacy: .public)")
            return true
        }
    }
}
