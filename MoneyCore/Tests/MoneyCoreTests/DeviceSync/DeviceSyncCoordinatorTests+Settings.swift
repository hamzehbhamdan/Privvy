import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's Settings steps, each from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// Turning on from off: the listener stops, the state is made, an undo copy left from before goes (the time it was
    /// kept stays), the mode is saved and kept for the next launch, the screen's notes go, the peer view is forgotten,
    /// the keyring is read again, and a device that may lead starts its group. Moving to the other transport keeps the
    /// records, the group and the undo copy; leaving iCloud takes this device's bundles down first. Records that can't
    /// be loaded (another role's) leave the mode as it was and write nothing.
    @Test func turnOnMakesTheStateAndAGroupOnlyFromOff() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        phone.setMode(.off)
        phone.setUndo(UndoCopy(payload: try await phone.export(), extras: [:], state: phone.loadState(), savedAt: .now))
        phone.setProblem(.connectionFailed)
        phone.peerView.sent(bundle)
        phone.heard = []

        let deletes = phone.undoCopyDeletes
        guard case .on(nil) = await phone.core.turnOn(.nearby) else { Issue.record("not turned on"); return }
        #expect(phone.mode == .nearby && phone.undo == nil && phone.problem == nil)
        #expect(phone.keptMode == .nearby && phone.undoCopyDeletes == deletes + [false])
        #expect(phone.peerView.needsSend(bundle))
        let g = try #require(try phone.keyring.load()?.group)
        #expect(g.members.map(\.engineID) == ["sim-iphone-a"])
        // The keyring read again, then saved twice: with the new identity, then with the group.
        #expect(phone.heard == [.listenerStopped, .syncWasTurnedOn] + Array(repeating: [.groupWasChanged,
                                                                                         .listenerRestarted], count: 3).joined())

        // To iCloud and back: the same records, group and undo copy; leaving iCloud takes the bundles down first.
        let session = phone.saved?.sessionID
        phone.setUndo(UndoCopy(payload: try await phone.export(), extras: [:], state: phone.loadState(), savedAt: .now))
        for (mode, left) in [(DeviceSyncMode.iCloud, false), (.nearby, true)] {
            phone.heard = []
            guard case .on(nil) = await phone.core.turnOn(mode) else { Issue.record("not moved"); return }
            #expect(phone.mode == mode && phone.undo != nil && phone.saved?.sessionID == session)
            #expect(try phone.keyring.load()?.group?.groupID == g.groupID)
            #expect(phone.heard.first == (left ? .leftICloud : .listenerStopped))
            #expect(phone.keptMode == mode)
        }
        #expect(phone.identities == 1 && phone.signers == 1 && phone.undoCopyDeletes == deletes + [false])
        try await phone.relaunch()
        #expect(phone.mode == .nearby)

        let other = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: SimTime())
        other.writeStateFile(DeviceSyncState(deviceID: "sim-mac-a", role: .phone))
        guard case .notReady = await other.core.turnOn(.nearby) else { Issue.record("turned on"); return }
        #expect(other.mode == .off && other.keptMode == .off && other.version(.state) == 1)
        #expect(try other.keyring.load() == nil)
    }

    /// Leaving iCloud when the main's recovery key can't be turned off: the device stays on iCloud, and in the
    /// two-device runs that stops the run, with what failed.
    @Test func stayingOnICloudStopsTheRun() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        _ = try await world.turnOnRecovery()
        let main = world.phone
        main.keyring.failSaves = true
        let error = await #expect(throws: SimViolation.self) { try await world.turnOn(main, .nearby) }
        #expect(error?.description.contains("its recovery key couldn't be turned off: [\"group: ") == true)
        #expect(main.mode == .iCloud && main.takeFailures().isEmpty)
    }

    /// Off on the main, on iCloud: no cycle is asked for, then the group step goes first (`leaveGroup`, while the mode
    /// still says iCloud: the close is published only when asked), then this device's iCloud bundles come down, then
    /// everything else starts over. The mode is off and kept for the next launch, the listener and the join codes
    /// stop, the Nearby gate, the inbox and the peer view are forgotten, and so is what the cycles learned (no retry
    /// waits, the backoffs start over, a sign-out from iCloud is forgotten); the records start over with the engine ID
    /// kept, and the undo copy goes with the time it was kept. Removing the synced banks deletes what came from the
    /// other device, here only. With the undo copy kept and no close published (an account switch), the copy and the
    /// banks stay, and the group step is told not to publish.
    @Test func turnOffLeavesTheGroupFirstThenStartsEverythingOver() async throws {
        for removing in [true, false] {
            let (phone, bundle) = try await Self.bundleFromTheMac()
            phone.core.queue(bundle)
            guard case .merged = await phone.core.mergeArrived() else { Issue.record("not merged"); return }
            phone.setMode(.off)
            guard case .on(nil) = await phone.core.turnOn(.iCloud) else { Issue.record("not turned on"); return }
            phone.setUndo(UndoCopy(payload: try await phone.export(), extras: [:], state: phone.loadState(), savedAt: .now))
            phone.setProblem(.connectionFailed)
            phone.core.queue(bundle)
            phone.peerView.sent(bundle)
            let held = phone.core.peerGate.admit("sim-iphone-b", boundPeer: nil, now: .now)
            let refused = !phone.core.peerGate.admit("sim-iphone-c", boundPeer: nil, now: .now)
            #expect(held && refused)
            phone.heard = []
            let deletes = phone.undoCopyDeletes
            let queue = Self.idleQueue(phone)
            _ = queue.exchangeFailed()
            queue.mergeFailed()
            phone.core.iCloudSignedOut = true

            await phone.core.turnOff(removeSyncedBanks: removing, keepUndo: !removing, publishClose: removing)
            #expect(phone.keptMode == .off && phone.undoCopyDeletes == deletes + (removing ? [true] : []))
            #expect(queue.failures == 0 && queue.mergeFailures == 0 && !phone.core.iCloudSignedOut)
            // This device has no iCloud to reach: a close asked for is tried, and fails.
            let close: [SimHeard] = removing ? [.failed(.group)] : []
            let first: [SimHeard] = close + [.groupWasChanged, .listenerRestarted, .leftICloud, .syncIsTurningOff,
                                             .listenerStopped, .joinsStopped]
            #expect(Array(phone.heard.prefix(first.count)) == first)
            #expect(phone.heard.last == .syncWasTurnedOff)
            #expect(phone.mode == .off && phone.problem == nil && phone.inbox.isEmpty && phone.listenerKeys == nil)
            #expect(phone.peerView.needsSend(bundle))
            let admitted = phone.core.peerGate.admit("sim-iphone-c", boundPeer: nil, now: .now)
            #expect(admitted)
            #expect(phone.saved?.deviceID == "sim-iphone-a" && phone.saved?.firstSyncAt == nil)
            #expect(phone.saved?.peerDeviceID == nil && phone.saved?.receivedItemIDs == ["import:1"])
            #expect((phone.undo != nil) == !removing)
            let items = try await phone.export().items.map(\.id)
            #expect(items.contains("item-1") && items.contains("import:1") == !removing)
        }
    }

    /// Off's group step. The main on Nearby with a member: the close is saved as its last record, then delivered (the
    /// member saves the notice), then the keyring goes and the listener moves; a Mac main delivers its close the same
    /// way, and the iPhone says sync was turned off on the Mac. A member: nothing is sent, the keyring goes. The main
    /// on iCloud with the recovery key on: its seals are owed (and deleted) first; the close goes into iCloud only when
    /// asked; the memory of the record seen there goes. A keyring that can't be deleted is saved with the identity
    /// alone, and if that fails too it's read again next time.
    @Test func leaveGroupClosesOnTheMainAndLeavesOnAMember() async throws {
        let nearby = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (nearby.phone, nearby.mac)
        phone.heard = []
        await phone.core.leaveGroup(publishClose: true)
        #expect(phone.heard == [.closeDelivered, .groupWasChanged, .listenerRestarted])
        #expect(mac.saved?.groupNotice == .closed)
        #expect(try phone.keyring.load() == nil && phone.core.keyringIsRead && phone.core.keyring == nil)
        #expect(phone.mode == .nearby && phone.listenerKeys == nil)
        mac.heard = []
        await mac.core.leaveGroup(publishClose: true)
        #expect(mac.heard == [.groupWasChanged, .listenerRestarted])
        #expect(try mac.keyring.load() == nil)

        let macLeads = try await DeviceSyncSimulationTests.groupWorld(.nearby, macLeads: true)
        macLeads.mac.heard = []
        await macLeads.mac.core.leaveGroup(publishClose: true)
        #expect(macLeads.mac.heard == [.closeDelivered, .groupWasChanged, .listenerRestarted])
        #expect(macLeads.phone.saved?.groupNotice == .closed)
        #expect(await macLeads.problemLine(macLeads.phone) == "Sync was turned off on your Mac.")

        for publishing in [false, true] {
            let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
            let main = world.phone
            _ = try await world.turnOnRecovery()
            let g = try #require(world.group(main))
            #expect(world.cloud.recovery(of: g.groupID) != nil)
            main.core.changeOutside { $0.epochSeenIn = ICloudRecords2.hex(g.groupID) }
            main.heard = []
            await main.core.leaveGroup(publishClose: publishing)
            // The seals are owed, then tried and confirmed at once: each a change to the state, saved.
            let owed: [SimHeard] = [.stateSaved, .stateWasChanged, .stateSaved, .stateWasChanged, .stateSaved,
                                    .stateWasChanged]
            #expect(main.heard == owed + [.stateSaved, .stateWasChanged, .groupWasChanged, .listenerRestarted])
            #expect(world.cloud.recovery(of: g.groupID) == nil && main.saved?.iCloudOwed.isEmpty == true)
            let record = try EpochRecord(decoding: try #require(world.cloud.epochRecord(of: g.groupID)))
            #expect((record.kind == .closed) == publishing)
            #expect(main.saved?.epochSeenIn == nil && main.core.state?.epochSeenIn == nil)
            #expect(try main.keyring.load() == nil)
        }

        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let main = world.phone
        let identity = try #require(main.core.keyring).identity.deviceID
        main.keyring.failDeletes = true
        main.heard = []
        await main.core.leaveGroup(publishClose: true)
        #expect(main.heard == [.closeDelivered, .failed(.group), .groupWasChanged, .listenerRestarted])
        let kept = try #require(try main.keyring.load())
        #expect(kept.identity.deviceID == identity && kept.group == nil && kept.signer == nil && kept.lastRecord == nil)
        #expect(main.core.keyring?.identity.deviceID == identity && main.core.keyring?.group == nil)
        #expect(main.takeFailures().count == 1)

        main.keyring.failSaves = true
        await main.core.leaveGroup(publishClose: true)
        #expect(main.core.keyringRead == nil && main.takeFailures().count == 1)
    }

    /// Undo first sync, from a first sync with its copy kept. A demo does nothing. A copy that can't be saved with its
    /// starting point changes nothing. A write that fails leaves sync off with the copy, its starting point and its
    /// note kept, and Settings still offers it; tried again with an edit landing before the write, it's worked out
    /// again and written: the copy's data is back and the copy goes with its clock. Past the 7 days the copy is gone:
    /// nothing is put back, and Settings no longer offers it and deletes the copy.
    @Test func undoFirstSyncPutsTheCopyBackFromTheSameStartingPoint() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let phone = world.phone
        let copy = try #require(phone.undo)
        let firstSync = try #require(phone.saved?.firstSyncAt)
        #expect(phone.core.undoOffered() && copy.stateBeforeUndo == nil)

        phone.isDemo = true
        phone.heard = []
        await phone.core.undoFirstSync()
        #expect(phone.heard.isEmpty && phone.mode == .nearby)
        phone.isDemo = false

        phone.failUndoSaves = true
        await phone.core.undoFirstSync()
        #expect(phone.heard == [.failed(.undo), .undoNotFinished(savesKeptLanding: false)])
        #expect(phone.mode == .nearby && phone.undo?.stateBeforeUndo == nil && phone.undoStartedFor == nil)
        #expect(phone.takeFailures().count == 2)
        phone.failUndoSaves = false

        let before = try #require(phone.core.state)
        phone.landEditBeforeNextWrite { _ in throw DeviceSyncError.filesUnavailable }
        phone.heard = []
        await phone.core.undoFirstSync()
        let kept = try #require(phone.undo?.stateBeforeUndo)
        let sorted = JSONEncoder()
        sorted.outputFormatting = .sortedKeys
        #expect(try sorted.encode(kept) == sorted.encode(before))
        #expect(phone.mode == .off && phone.undoStartedFor == firstSync)
        #expect(phone.heard.contains(.syncWasTurnedOff))
        #expect(Array(phone.heard.suffix(3)) == [.failed(.undo), .undoNotFinished(savesKeptLanding: false), .undoWasChanged])
        #expect(phone.takeFailures().count == 2)
        #expect(phone.core.undoOffered())

        let note = try #require(try await phone.export().transactions.first)
        phone.landEditBeforeNextWrite { store in try await store.setTransactionNote(id: note.id, note: "Test note") }
        let deletes = phone.undoCopyDeletes
        phone.heard = []
        await phone.core.undoFirstSync()
        #expect(phone.storeAccess.editBeforeWrite == nil && phone.takeFailures().isEmpty)
        #expect(phone.undo == nil && phone.undoStartedFor == nil && phone.undoClockKept == nil)
        #expect(phone.undoCopyDeletes == deletes + [true] && phone.heard.last == .undoWasChanged)
        #expect(Set(try await phone.export().rules.map(\.id)) == Set(copy.payload.rules.map(\.id)))
        #expect(!phone.core.undoOffered())

        let late = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let mac = late.mac
        #expect(mac.undo != nil && mac.core.undoOffered())
        late.advance(8 * 86_400)
        mac.heard = []
        await mac.core.undoFirstSync()
        #expect(mac.heard == [.undoCopyGone, .undoWasChanged] && mac.mode == .nearby && mac.undo != nil)
        #expect(mac.takeFailures().count == 1)
        let lateDeletes = mac.undoCopyDeletes
        #expect(!mac.core.undoOffered())
        #expect(mac.undo == nil && mac.undoCopyDeletes == lateDeletes + [true])
    }
}

