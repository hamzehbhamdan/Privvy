import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's join steps, each from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// On the main, after Add: the group with the member, joined now, is saved before the welcome is returned, and the
    /// screen and the listener hear of it. A device without a group can't welcome, a keyring that can't be saved
    /// changes nothing, and a member refused (here, a member's device ID with another key) is refused without
    /// asking and again at the welcome, which the screen hears; the group stays as it was.
    @Test func welcomeSavesTheGroupWithTheMemberBeforeItAnswers() async throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        phone.setMode(.nearby)
        mac.setMode(.nearby)
        let pk = try phone.core.prepareJoin(), mk = try mac.core.prepareJoin()
        let g = try #require(pk.group)
        #expect(mk.group == nil && g.mainID == pk.identity.deviceID)
        let side = mac.core.joinSide(mk, confirm: { _ in true })
        #expect(!side.mayLead && phone.core.joinSide(pk, confirm: { _ in true }).mayLead)
        let asking = side.me
        #expect(asking.deviceID == mk.identity.deviceID && asking.engineID == "sim-mac-a" && asking.role == .mac)
        #expect(mac.core.checkAdd(asking) == .noGroup && phone.core.checkAdd(asking) == .ask)
        #expect(throws: DeviceSyncError.notInGroup) { try mac.core.welcome(asking) }

        phone.keyring.failSaves = true
        #expect(throws: (any Error).self) { try phone.core.welcome(asking) }
        #expect(try phone.keyring.load()?.group == g && phone.core.keyring?.group == g)
        phone.keyring.failSaves = false

        phone.heard = []
        time.clock += 60
        let welcome = try phone.core.welcome(asking)
        let next = try #require(try phone.keyring.load()?.group)
        #expect(next.epoch == g.epoch + 1 && next.member(asking.deviceID)?.joinedAt == time.now("iPhone A"))
        #expect(try phone.keyring.load()?.lastRecord == welcome.record.encoded() && phone.core.keyring?.group == next)
        #expect(welcome.mainKey == pk.signer?.publicKey)
        #expect(phone.heard == [.groupWasChanged, .listenerRestarted])

        let other = try SimDevice(label: "Mac B", role: .mac, deviceID: "sim-mac-b", time: time)
        other.setMode(.nearby)
        let otherMember = other.core.joinSide(try other.core.prepareJoin(), confirm: { _ in true }).me
        let forged = SyncMember(deviceID: asking.deviceID, engineID: asking.engineID, name: asking.name,
                                role: asking.role, publicKey: otherMember.publicKey, joinedAt: asking.joinedAt)
        phone.heard = []
        #expect(phone.core.checkAdd(forged) == .refused(.forged))
        #expect(throws: DeviceSyncError.cancelled) { try phone.core.welcome(forged) }
        #expect(phone.heard == [.addRefused(.forged)] && phone.core.keyring?.group == next)
        #expect(try phone.keyring.load()?.group == next)
    }

    /// Before a join: sync on and not the demo, then the keyring with its group if this device may lead. After it,
    /// each side keeps the group first (one that joined drops its signer, recovery MAC and last record), then settles:
    /// the notice goes, and a bundle queued from outside the group; the shower lets go of another iPhone it synced
    /// with; the scanner starts its records over for another Mac than the one it synced with (leaving iCloud, the undo
    /// copy and its clock gone), or, for the same Mac, makes what it got from another device its own. The group stays.
    @Test func aJoinIsPreparedThenEachSideKeepsTheGroupAndSettles() async throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        #expect(throws: DeviceSyncCoordinator.JoinBlock.syncOff) { try phone.core.prepareJoin() }
        phone.setMode(.iCloud)
        mac.setMode(.nearby)
        phone.isDemo = true
        #expect(throws: DeviceSyncCoordinator.JoinBlock.demo) { try phone.core.prepareJoin() }
        phone.isDemo = false
        let pk = try phone.core.prepareJoin()
        var mk = try mac.core.prepareJoin()
        mk.signer = SimKeys.signer("Mac A#old")
        mk.lastRecord = Data([1])
        try mac.core.saveKeyring(mk)

        let showerSide = mac.core.joinSide(mk, confirm: { _ in true })
        _ = try phone.core.welcome(showerSide.me)
        let joined = try #require(phone.core.keyring?.group)
        let mKept = try mac.core.keepJoinedGroup(.joined(joined))
        #expect(mKept.group == joined && mKept.signer == nil && mKept.recoveryMAC == nil && mKept.lastRecord == nil)
        #expect(try mac.keyring.load()?.group == joined && mac.keyring.load()?.signer == nil)
        #expect(mac.core.keyring?.group == joined && mac.core.keyring?.lastRecord == nil)
        let pKept = try phone.core.keepJoinedGroup(.added(showerSide.me))
        #expect(pKept.group == joined && pKept.signer != nil && pKept.lastRecord != nil)

        mac.core.changeOutside {
            $0.peerDeviceID = "sim-iphone-old"
            $0.groupNotice = .closed
        }
        // The old iPhone's bundle a failed merge left queued goes, or the next merge would bind the Mac back to it; a
        // member's that arrived meanwhile stays.
        func bundle(from engine: String) -> DeviceSyncBundle {
            DeviceSyncBundle(deviceID: engine, role: .phone, createdAt: time.clock, owned: [:], bank: BankData(),
                             edits: [], removals: [])
        }
        mac.core.queue(bundle(from: "sim-iphone-old"))
        mac.core.queue(bundle(from: "sim-iphone-a"))
        await mac.core.settleJoin(mKept, other: pk.identity.deviceID, showed: true)
        #expect(mac.inbox.map(\.deviceID) == ["sim-iphone-a"])
        #expect(mac.core.state?.groupNotice == nil && mac.core.state?.peerDeviceID == nil)
        #expect(mac.core.state?.lastPeerDeviceID == "sim-iphone-old" && mac.saved?.peerDeviceID == nil)

        phone.core.changeOutside { $0.peerDeviceID = "sim-mac-old" }
        phone.heard = []
        let deletes = phone.undoCopyDeletes.count
        await phone.core.settleJoin(pKept, other: mk.identity.deviceID, showed: false)
        #expect(phone.heard.contains(.leftICloud) && phone.heard.contains(.strayDeviceForgotten))
        #expect(Array(phone.undoCopyDeletes.dropFirst(deletes)) == [true])
        #expect(phone.core.state?.peerDeviceID == nil && phone.core.state?.lastPeerDeviceID == nil)
        #expect(try phone.keyring.load()?.group == joined)

        phone.core.changeOutside {
            $0.peerDeviceID = "sim-mac-a"
            $0.receivedItemIDs = ["import:9"]
            $0.receivedFrom = "sim-mac-old"
        }
        phone.heard = []
        await phone.core.settleJoin(pKept, other: mk.identity.deviceID, showed: false)
        #expect(!phone.heard.contains(.leftICloud) && phone.core.state?.peerDeviceID == "sim-mac-a")
        #expect(phone.core.state?.receivedItemIDs.isEmpty == true && phone.saved?.receivedFrom == nil)
    }

    /// The join settles in turn behind a running cycle: nothing changes while it waits; then the problem line goes, the
    /// retries start over and the notice goes, and the gate is free again.
    @Test func settleJoinWaitsForTheGate() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let phone = world.phone
        let k = try #require(phone.core.keyring)
        let queue = Self.idleQueue(phone)
        _ = queue.exchangeFailed()
        phone.problem = .connectionFailed
        phone.core.changeOutside { $0.groupNotice = .closed }

        #expect(await phone.core.gate.enter())
        let settling = Task { await phone.core.settleJoin(k, other: nil, showed: false) }
        for _ in 0..<1000 where phone.core.gate.waitingCount == 0 { await Task.yield() }
        #expect(phone.core.gate.waitingCount == 1)
        #expect(phone.problem != nil && queue.failures == 1 && phone.core.state?.groupNotice == .closed)
        phone.core.gate.leave()
        await settling.value
        #expect(phone.problem == nil && queue.failures == 0 && phone.core.state?.groupNotice == nil)
        #expect(!phone.core.gate.isBusy)
    }
}
