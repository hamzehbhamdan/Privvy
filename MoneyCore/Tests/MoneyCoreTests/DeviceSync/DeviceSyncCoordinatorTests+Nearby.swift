import Foundation
import Testing
@testable import MoneyCore

/// The coordinator's Nearby steps, each from a known state to the next.
extension DeviceSyncCoordinatorTests {
    /// The Mac takes the iPhone's bundle over Nearby only under the engine ID and role its hello names, from a member
    /// of its group, joined, and once bound only from that device. One that doesn't decode is dropped; one from a newer
    /// version is dropped and says to update. With sync off nothing is taken.
    @Test func receiveFromPhoneTakesOnlyTheBoundMembersBundle() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (world.phone, world.mac)
        let data = try await world.build(phone).data
        let hello = NearbySessionHello(deviceID: world.identity(phone), engineID: phone.deviceID, role: .phone)
        let bundle = try #require(await mac.core.receiveFromPhone(hello, data))
        #expect(bundle.deviceID == phone.deviceID && bundle.role == .phone)

        let otherEngine = NearbySessionHello(deviceID: world.identity(phone), engineID: "sim-iphone-b", role: .phone)
        #expect(await mac.core.receiveFromPhone(otherEngine, data) == nil)
        var stranger = bundle
        stranger.deviceID = "sim-iphone-b"
        #expect(!mac.core.takesNearbyBundle(stranger))

        #expect(await mac.core.receiveFromPhone(hello, Data("not a bundle".utf8)) == nil && mac.problem == nil)
        var newer = data
        newer[DeviceSyncCodec.magic.count] = 9
        #expect(await mac.core.receiveFromPhone(hello, newer) == nil && mac.problem == .unsupportedVersion(9))

        let bound = mac.core.state?.peerDeviceID
        #expect(bound == phone.deviceID)
        mac.core.changeOutside { $0.peerDeviceID = "sim-iphone-b" }
        #expect(!mac.core.takesNearbyBundle(bundle))
        mac.core.changeOutside { $0.peerDeviceID = bound }
        #expect(mac.core.takesNearbyBundle(bundle))
        mac.setMode(.off)
        #expect(!mac.core.takesNearbyBundle(bundle))
        // Turned away before anything reads the saved state.
        mac.core.state = nil
        #expect(!mac.core.takesNearbyBundle(bundle) && mac.core.state == nil)
    }

    /// The Mac lets in the iPhone it's bound to at once, without the gate, and turns away any other, and any device
    /// that isn't an iPhone. Let go by a new code (and no iPhone holding its place), another iPhone is decided behind
    /// the gate: one that bound the Mac while it waited turns it away. With nothing in its way, its binding is decided
    /// before the reply: the records start over for it, saved.
    @Test func admitPhoneLetsInTheBoundPhoneAndDecidesAnotherBehindTheGate() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (world.phone, world.mac)
        let id = world.identity(phone)
        let bound = NearbySessionHello(deviceID: id, engineID: phone.deviceID, role: .phone)
        let other = NearbySessionHello(deviceID: id, engineID: "sim-iphone-b", role: .phone)
        let session = mac.core.state?.sessionID
        #expect(await mac.core.admitPhone(bound))
        #expect(!(await mac.core.admitPhone(other)))
        #expect(!(await mac.core.admitPhone(NearbySessionHello(deviceID: id, engineID: phone.deviceID, role: .mac))))
        #expect(mac.core.state?.sessionID == session && !mac.core.gate.isBusy)

        mac.core.changeOutside { $0.peerDeviceID = nil }
        mac.core.peerGate.reset()
        #expect(await mac.core.gate.enter())
        let waiting = Task { await mac.core.admitPhone(other) }
        for _ in 0..<1000 where mac.core.gate.waitingCount == 0 { await Task.yield() }
        #expect(mac.core.gate.waitingCount == 1)
        mac.core.changeOutside { $0.peerDeviceID = phone.deviceID }
        mac.core.gate.leave()
        #expect(!(await waiting.value))
        #expect(mac.core.state?.peerDeviceID == phone.deviceID && mac.core.state?.sessionID == session)

        mac.core.changeOutside { $0.peerDeviceID = nil }
        mac.core.peerGate.reset()
        #expect(await mac.core.admitPhone(other))
        #expect(mac.core.state?.sessionID != session && !mac.core.gate.isBusy)
        #expect(same(mac.core.state, mac.saved))
    }

    /// The Mac's reply is its bundle, made in turn behind a running cycle, with its state committed (memory and file
    /// alike) and the bundle handed to the cycle host. A session cancelled while it waits, or sync off, makes nothing.
    @Test func macOutgoingMakesTheReplyInTurnWithTheCycles() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let mac = world.mac
        #expect(await mac.core.gate.enter())
        let reply = Task { await mac.core.macOutgoing() }
        for _ in 0..<1000 where mac.core.gate.waitingCount == 0 { await Task.yield() }
        #expect(mac.core.gate.waitingCount == 1)
        let writes = mac.version(.state)
        mac.core.gate.leave()
        let data = await reply.value
        #expect(try DeviceSyncCodec.decode(data).deviceID == mac.deviceID)
        #expect(mac.version(.state) > writes && same(mac.core.state, mac.saved) && !mac.core.gate.isBusy)
        #expect(world.built[mac.deviceID]?.last == data)

        #expect(await mac.core.gate.enter())
        let cancelled = Task { await mac.core.macOutgoing() }
        for _ in 0..<1000 where mac.core.gate.waitingCount == 0 { await Task.yield() }
        cancelled.cancel()
        #expect(await cancelled.value.isEmpty)
        mac.core.gate.leave()

        mac.setMode(.off)
        let before = mac.version(.state)
        #expect(await mac.core.macOutgoing().isEmpty && mac.version(.state) == before)
    }

    /// The iPhone's exchange. Gone through: its bundle counts as sent, the retries start over and the problem goes, the
    /// Mac takes the iPhone's bundle and the Mac's comes back. With nothing new and no exchange asked for, nothing goes
    /// out. Not gone through (the Mac stopped listening): the failure comes back, and the new bundle doesn't count as
    /// sent. Not joined (removed): nothing is tried.
    @Test func exchangeWithMacSwapsBundlesOnlyWhenJoinedAndSomethingIsNew() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (world.phone, world.mac)
        world.reaching = mac
        phone.setProblem(.connectionFailed)
        let queue = Self.idleQueue(phone)
        _ = queue.exchangeFailed()
        guard case .success(let reply?)? = await phone.core.exchangeWithMac(anyExchange: true) else {
            Issue.record("not exchanged")
            return
        }
        #expect(reply.deviceID == mac.deviceID && reply.role == .mac)
        #expect(phone.problem == nil && queue.failures == 0 && mac.inbox.map(\.deviceID) == [phone.deviceID])
        mac.core.dropInbox(except: [])

        let quiet = await phone.core.exchangeWithMac(anyExchange: false)
        #expect(quiet == nil && mac.inbox.isEmpty)

        try await world.editNote(phone)
        mac.stopListener()
        phone.setProblem(.connectionFailed)
        guard case .failure(let error)? = await phone.core.exchangeWithMac(anyExchange: false) else {
            Issue.record("the exchange went through")
            return
        }
        #expect(error is SimDropped && phone.problem == .connectionFailed)
        let unsent = try DeviceSyncCodec.decode(try #require(world.built[phone.deviceID]?.last))
        #expect(phone.peerView.needsSend(unsent) && mac.inbox.isEmpty)

        phone.core.saveNotice(.removed)
        let built = world.built[phone.deviceID]?.count
        let removed = await phone.core.exchangeWithMac(anyExchange: true)
        #expect(removed == nil && world.built[phone.deviceID]?.count == built)
        world.reaching = nil
    }

    /// The Mac's Nearby cycle starts its listener on the group's keys of now; with nothing to listen for (removed) one
    /// running stops. Only on a Mac, on Nearby, while a cycle may run.
    @Test func listenStartsTheMacsListenerOnTheGroupsKeysOrStopsIt() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (world.phone, world.mac)
        let keys = NearbySessionKeys(group: try #require(world.group(mac)))
        mac.stopListener()
        await mac.core.listen()
        #expect(mac.listenerKeys?.psk == keys.psk && mac.listenerKeys?.serviceName == keys.serviceName)
        let me = try #require(mac.listenerHello)
        #expect(me.deviceID == world.identity(mac) && me.engineID == mac.deviceID && me.role == .mac)

        mac.stopListener()
        mac.appMayRunCycle = false
        await mac.core.listen()
        #expect(mac.listenerKeys == nil)
        mac.appMayRunCycle = true

        let phoneKeys = phone.listenerKeys?.psk
        await phone.core.listen()
        #expect(phone.listenerKeys?.psk == phoneKeys)

        await mac.core.listen()
        mac.core.changeOutside { $0.groupNotice = .removed }
        await mac.core.listen()
        #expect(mac.listenerKeys == nil)
    }

    /// A member's bundle opened from iCloud goes to the merge from the device this one is bound to. Another device of
    /// the other kind is a stray, turned away and called out; this device's own is turned away without a word, and with
    /// sync off nothing is taken.
    @Test func takesICloudBundleTakesThePeersAndCallsAStrayOut() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.iCloud)
        let (phone, mac) = (world.phone, world.mac)
        let bundle = try await world.build(phone).bundle
        #expect(mac.core.state?.peerDeviceID == phone.deviceID && mac.core.takesICloudBundle(bundle))

        var stray = bundle
        stray.deviceID = "sim-iphone-b"
        #expect(!mac.core.takesICloudBundle(stray))
        #expect(mac.heard.last == .strayBundleIgnored && world.strays == 1)

        let own = try await world.build(mac).bundle
        #expect(!mac.core.takesICloudBundle(own) && world.strays == 1)
        mac.setMode(.off)
        #expect(!mac.core.takesICloudBundle(bundle))
    }

    /// The main's close over Nearby is applied in turn with the cycles: it waits while one holds the gate, then the
    /// notice is saved and sync stops, the keyring kept to name who closed it.
    @Test func receiveEpochAppliesTheCloseInTurnWithTheCycles() async throws {
        let world = try await DeviceSyncSimulationTests.groupWorld(.nearby)
        let (phone, mac) = (world.phone, world.mac)
        let k = try #require(phone.core.keyring), g = try #require(k.group)
        let close = try g.closing(signer: try #require(k.signer), now: world.now(phone))
        #expect(await mac.core.gate.enter())
        let received = Task { await mac.core.receiveEpoch(close.encoded()) }
        for _ in 0..<1000 where mac.core.gate.waitingCount == 0 { await Task.yield() }
        #expect(mac.core.gate.waitingCount == 1 && mac.saved?.groupNotice == nil)
        mac.core.gate.leave()
        await received.value
        #expect(mac.saved?.groupNotice == .closed && !mac.core.gate.isBusy)
        #expect(mac.core.keyring?.group?.groupID == g.groupID)
    }
}
