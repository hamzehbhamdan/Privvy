import BackgroundTasks
import Foundation

/// Light background sync (spec 12): `money.sync`, about a 25-second budget. iOS decides when it runs.
enum BackgroundSync {
    static let identifier = "money.sync"
    static let budget: TimeInterval = 25

    /// Call once at launch, before the app finishes launching.
    static func register(run: @escaping @Sendable (_ deadline: Date) async -> Bool) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            schedule()
            let deadline = Date().addingTimeInterval(budget)
            let work = Task {
                let ok = await run(deadline)
                task.setTaskCompleted(success: ok)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Ask for the next run no sooner than 4 hours from now.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date().addingTimeInterval(4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
}
