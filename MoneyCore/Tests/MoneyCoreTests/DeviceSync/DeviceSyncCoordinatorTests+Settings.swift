import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's Settings steps, each from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// Turning on from off: the listener stops, the state is made, an undo copy left from before goes, the mode is
    /// saved, the screen's notes go, the peer view is forgotten, the keyring is read again, and a device that may lead
    /// starts its group. Moving to the other transport keeps the records, the group and the undo copy; leaving iCloud
    /// takes this device's bundles down first. Records that can't be loaded (another role's) leave the mode as it was
    /// and write nothing.
    @Test func turnOnMakesTheStateAndAGroupOnlyFromOff() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        phone.setMode(.off)
        phone.setUndo(UndoCopy(payload: try await phone.export(), extras: [:], state: phone.loadState(), savedAt: .now))
        phone.setProblem(.connectionFailed)
        phone.peerView.sent(bundle)
        phone.heard = []

        guard case .on(nil) = await phone.core.turnOn(.nearby) else { Issue.record("not turned on"); return }
        #expect(phone.mode == .nearby && phone.undo == nil && phone.problem == nil)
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
        }
        #expect(phone.identities == 1 && phone.signers == 1)

        let other = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: SimTime())
        other.writeStateFile(DeviceSyncState(deviceID: "sim-mac-a", role: .phone))
        guard case .notReady = await other.core.turnOn(.nearby) else { Issue.record("turned on"); return }
        #expect(other.mode == .off && other.version(.state) == 1)
        #expect(try other.keyring.load() == nil)
    }

    /// Off on the main, on iCloud: no cycle is asked for, then the group step goes first (`leaveGroup`, the
    /// transports' own, while the mode still says iCloud), then this device's iCloud bundles come down, then everything
    /// else starts over. The mode is off, the listener and the join codes stop, the Nearby gate, the inbox and the peer
    /// view are forgotten, the records start over with the engine ID kept, and the undo copy goes. Removing the synced
    /// banks deletes what came from the other device, here only. With the undo copy kept and no close published (an
    /// account switch), the copy and the banks stay, and the group step is told not to publish.
    @Test func turnOffLeavesTheGroupFirstThenStartsEverythingOver() async throws {
        for removing in [true, false] {
            let (phone, bundle) = try await Self.bundleFromTheMac()
            phone.enqueue(bundle)
            guard case .merged = await phone.core.mergeArrived() else { Issue.record("not merged"); return }
            phone.setMode(.off)
            guard case .on(nil) = await phone.core.turnOn(.iCloud) else { Issue.record("not turned on"); return }
            phone.setUndo(UndoCopy(payload: try await phone.export(), extras: [:], state: phone.loadState(), savedAt: .now))
            phone.setProblem(.connectionFailed)
            phone.enqueue(bundle)
            phone.peerView.sent(bundle)
            let held = phone.core.peerGate.admit("sim-iphone-b", boundPeer: nil, now: .now)
            let refused = !phone.core.peerGate.admit("sim-iphone-c", boundPeer: nil, now: .now)
            #expect(held && refused)
            phone.heard = []

            await phone.core.turnOff(removeSyncedBanks: removing, keepUndo: !removing, publishClose: removing)
            let first: [SimHeard] = [.leftGroup(publishClose: removing), .leftICloud, .syncIsTurningOff, .listenerStopped,
                                     .joinsStopped]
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
}
