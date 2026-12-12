import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's launch steps, each from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// At launch, with sync on: with no apply cut short, nothing. A merge whose store was written but whose state
    /// wasn't saved leaves its journal: while no cycle may run (a locked iPhone) it stays, and the items it brought
    /// are given to count as received meanwhile; in a demo nothing is read; once a cycle may run it's settled, the
    /// journal goes and the merge is finished. A relaunch settles one the same way.
    @Test func settleAtLaunchFinishesAnApplyCutShortOrSaysWhatItBrought() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        #expect(await phone.core.settleAtLaunch() == nil)

        phone.core.queue(bundle)
        phone.failNextStateSave = true
        guard case .failed = await phone.core.mergeArrived() else { Issue.record("not failed"); return }
        #expect(phone.journal?.after.receivedItemIDs == ["import:1"] && phone.saved?.peerDeviceID == nil)
        _ = phone.takeFailures()
        phone.appMayRunCycle = false
        #expect(await phone.core.settleAtLaunch() == ["import:1"])
        #expect(phone.journal != nil)
        phone.isDemo = true
        #expect(await phone.core.settleAtLaunch() == nil)
        phone.isDemo = false
        phone.appMayRunCycle = true
        phone.heard = []
        #expect(await phone.core.settleAtLaunch() == nil)
        #expect(phone.journal == nil && phone.saved?.peerDeviceID == "sim-mac-a" && phone.takeFailures().isEmpty)
        #expect(await phone.core.gate.enter())
        phone.core.gate.leave()

        let (again, sent) = try await Self.bundleFromTheMac()
        again.core.queue(sent)
        again.failNextStateSave = true
        guard case .failed = await again.core.mergeArrived() else { Issue.record("not failed"); return }
        _ = again.takeFailures()
        try await again.relaunch()
        #expect(again.journal == nil && again.saved?.peerDeviceID == "sim-mac-a")
    }

    /// Sync on, at launch: the state is read, the keyring read again and the listener restarted, and a device that
    /// may lead with no group makes one; one that may not lead makes none. A group that can't be made is logged, and
    /// the rest has run. Off or in a demo, nothing is read.
    @Test func activateReadsTheStateAndKeyringAndStartsAGroup() async throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        #expect(!phone.core.activate() && phone.heard.isEmpty && phone.saved == nil)
        phone.setMode(.nearby)
        phone.isDemo = true
        #expect(!phone.core.activate() && phone.heard.isEmpty)
        phone.isDemo = false

        #expect(phone.core.activate())
        #expect(phone.saved != nil && phone.core.keyringIsRead)
        #expect(Array(phone.heard.prefix(4)) == [.stateSaved, .stateWasLoaded, .groupWasChanged, .listenerRestarted])
        let g = try #require(try phone.keyring.load()?.group)
        #expect(g.members.count == 1 && g.mainID == phone.core.keyring?.identity.deviceID)
        #expect(phone.takeFailures().isEmpty)

        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        mac.setMode(.nearby)
        #expect(mac.core.activate())
        #expect(try mac.saved != nil && mac.keyring.load()?.group == nil)

        let failing = try SimDevice(label: "iPhone B", role: .phone, deviceID: "sim-iphone-b", time: time)
        failing.setMode(.nearby)
        failing.keyring.failSaves = true
        #expect(failing.core.activate())
        #expect(failing.saved != nil && failing.heard.contains(.failed(.group)))
        #expect(failing.heard.last == .failed(.group) && failing.takeFailures().count == 1)
    }
}
