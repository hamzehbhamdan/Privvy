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
}
