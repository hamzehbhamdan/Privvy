import Foundation

/// A cycle on this device: whether one may run.
extension DeviceSyncCoordinator {
    /// A cycle may run: the app lets it (`DeviceSyncCycleHost.appMayRunCycle`), it isn't the demo, the state file isn't
    /// damaged, and sync is on. A locked iPhone runs too: the place lists and statement formats are locked folders then
    /// (`DeviceSyncExtras.collect`), and sync's own files open once it's been unlocked since it started.
    public var canRun: Bool {
        guard let host, let cycleHost, cycleHost.appMayRunCycle, !host.isDemo, !stateDamaged,
              DeviceSyncPolicy.mayExchange(isDemo: host.isDemo, mode: mode) else { return false }
        return true
    }
}
