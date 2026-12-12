import Foundation

/// A cycle on this device: whether one may run, its steps in order, and the merge of what arrived.
extension DeviceSyncCoordinator {
    /// What a merge of the bundles that arrived came to.
    public enum MergeOutcome: Sendable {
        /// Nothing was merged: a cycle can't run now, the task was cancelled, the state can't be loaded, or no bundle
        /// counts (the arrived ones were let go).
        case nothing
        /// Merged and applied, from `remote`. The app has reloaded if the merge changed something, `remote` counts as
        /// received from the other device (`peerView`), and the first `taken` arrived bundles are let go, or held for
        /// the unlock if the merge met locked folders.
        case merged(DeviceSyncMerged, remote: DeviceSyncBundle, taken: Int)
        /// The merge failed: the bundles stay queued, and are tried again on the next cycle. If the store was written,
        /// the journal brings everything else in line first.
        case failed(Error)
        /// Something was saved here (an edit or an extra) while each of five tries was worked out: put off.
        case putOff
    }

    /// A cycle may run: the app lets it (`DeviceSyncCycleHost.appMayRunCycle`), it isn't the demo, the state file isn't
    /// damaged, and sync is on. A locked iPhone runs too: the place lists and statement formats are locked folders then
    /// (`DeviceSyncExtras.collect`), and sync's own files open once it's been unlocked since it started.
    public var canRun: Bool {
        guard let host, let cycleHost, cycleHost.appMayRunCycle, !stateDamaged,
              DeviceSyncPolicy.mayExchange(isDemo: host.isDemo, mode: mode) else { return false }
        return true
    }

    /// One cycle, with the gate held (the cycle queue runs it), while a cycle may run with the state loaded. A keyring
    /// that couldn't be read (a locked iPhone) is read again; an apply cut short (the app quit mid-merge) is settled
    /// before anything reads the stamps; once the files can be read, the bundles held for the unlock are queued again.
    /// Then, with an exchange or a send asked for, the transport's step: iCloud's (`sendThroughICloud` while this
    /// device may upload, then the deletes owed, at most once a minute), the iPhone's Nearby exchange with the Mac (its
    /// reply queued), or the Mac's listener (`listen`). Last, what arrived is merged, unless the cycle was cut short.
    @discardableResult
    public func runCycle(_ work: DeviceSyncWork) async -> MergeOutcome {
        guard canRun, loadState() != nil else { return .nothing }
        if !keyringIsRead {
            reloadKeyring()
            screen?.groupWasChanged()
            transports?.restartListener()
        }
        do {
            guard try await settle() else { return .nothing }
        } catch {
            screen?.failed(error, in: .merge)
            return .nothing
        }
        cycleHost?.requeueHeldForUnlock()
        if work.anyExchange || work.send {
            switch (mode, role) {
            case (.iCloud, _):
                // iCloud keeps a copy only in a group (alone or joined), never while waiting to join or to be set up
                // again; what it fetches merges only from a member (`takeICloudBundles`).
                if SyncGroupRules.mayUpload(groupStatus(), mode: .iCloud), let t = transports?.iCloud(evenIfOff: false),
                   await sendThroughICloud(t, work), work.anyExchange {
                    screen?.offerOldCopies()
                }
                await settleICloudDeletes(now: false)
            case (.nearby, .phone):
                switch await exchangeWithMac(anyExchange: work.anyExchange) {
                case .success(let reply?)?: cycleHost?.queueBundle(reply, header: nil)
                case .failure(let error)?: screen?.exchangeFailed(error, userStarted: work.userStarted)
                case .success(nil)?, nil: break
                }
            case (.nearby, .mac):
                if work.anyExchange { await listen() }
            default:
                break
            }
        }
        guard cycleHost?.arrivedBundles.isEmpty == false, !Task.isCancelled else { return .nothing }
        return await mergeArrived()
    }

    /// An apply that was cut short (the app stopped in the middle of a merge) is finished or taken back, whichever
    /// matches the store, through `DeviceSyncApply.recover` on a snapshot, before anything reads the stamps. Without a
    /// journal nothing changes. False when there's no snapshot (sync's records can't be read) or no cycle host. Throws
    /// what `recover` throws: a damaged journal, or files that can't be read until an unlock.
    public func settle() async throws -> Bool {
        guard let cycleHost, let (snapshot, seq) = takeSnapshot() else { return false }
        _ = try await DeviceSyncApply.recover(snapshot, io: cycleHost.io(since: seq))
        return true
    }

    /// This device's bundle, from `snapshot` (`takeSnapshot`): exports, collects the extras, claims new imports and
    /// observes the stamps (settling a cut-short apply first), then makes and encodes the bundle, through
    /// `DeviceSyncApply.prepare`. Its state is committed with the changes made outside since `seq` on top (`commit`).
    /// One that fails commits nothing. With no cycle host (the app is gone), it throws.
    func build(_ snapshot: DeviceSyncState, seq: Int) async throws -> DeviceSyncPrepared {
        guard let cycleHost else { throw CancellationError() }
        let prepared = try await DeviceSyncApply.prepare(snapshot, io: cycleHost.io(since: seq), now: environment.now())
        commit(prepared.state, since: seq)
        return prepared
    }

    /// A cycle's bundle (`build`) from a snapshot taken now, then what the app does with one
    /// (`DeviceSyncCycleHost.bundleWasBuilt`). Nil with no snapshot, or when it couldn't be made
    /// (`DeviceSyncScreen.failed`, in `.build`).
    public func buildBundle() async -> DeviceSyncPrepared? {
        guard let (snapshot, seq) = takeSnapshot() else { return nil }
        do {
            let prepared = try await build(snapshot, seq: seq)
            cycleHost?.bundleWasBuilt(prepared)
            return prepared
        } catch {
            screen?.failed(error, in: .build)
            return nil
        }
    }

    /// Merges the one bundle that counts (the bound device's newest; before binding, the newest or first) and applies
    /// it, through `DeviceSyncApply` (undo copy, journal, store, state, extras, in that order). Worked out again from a
    /// fresh export if something was saved here meanwhile (an edit or an extra), so it's never overwritten. With no
    /// bundle that counts, the arrived ones are let go. Merged, the app reloads first if the merge changed something;
    /// only then does the bundle count as received and are the bundles taken let go (`finishInbox`), or, if the merge
    /// met locked folders (a locked iPhone), held for a merge again after the unlock (`holdForUnlock`). Unless nothing
    /// was merged, the screen hears how it ended.
    @discardableResult
    public func mergeArrived() async -> MergeOutcome {
        let outcome = await mergeOnce()
        if case .nothing = outcome { return outcome }
        await screen?.mergeEnded(outcome)
        return outcome
    }

    private func mergeOnce() async -> MergeOutcome {
        for _ in 1...5 {
            guard canRun, !Task.isCancelled, let cycleHost, let (snapshot, seq) = takeSnapshot() else { return .nothing }
            let arrived = cycleHost.arrivedBundles
            let taken = arrived.count
            guard let remote = DeviceSyncPolicy.pickBundle(arrived, state: snapshot, newestWhenUnbound: mode == .iCloud)
            else {
                cycleHost.finishInbox(upTo: taken)
                return .nothing
            }
            let result: DeviceSyncApplyResult
            do {
                try await cycleHost.mergeWillTry()
                result = try await DeviceSyncApply.mergeAndApply(remote, state: snapshot, io: cycleHost.io(since: seq),
                                                                 now: environment.now())
            } catch {
                return .failed(error)
            }
            // `.retry`: worked out again from a fresh export.
            guard case .merged(let merged) = result else { continue }
            if merged.changed { await host?.reloadAfterSync() }
            peerView.received(remote)
            if merged.lockedFolders.isEmpty {
                cycleHost.finishInbox(upTo: taken)
            } else {
                cycleHost.holdForUnlock(upTo: taken)
            }
            return .merged(merged, remote: remote, taken: taken)
        }
        return .putOff
    }
}
