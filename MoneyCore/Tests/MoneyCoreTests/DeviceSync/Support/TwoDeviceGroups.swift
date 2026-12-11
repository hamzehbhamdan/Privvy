import Foundation
@testable import MoneyCore

/// The group layer of the simulation (Task 13): keyrings, the join, epochs, the sealed iCloud copy, the Nearby inner
/// layer, Off and Leave, the recovery key and a restore with it. The controller (Tasks 15 and 16) follows these rules;
/// each is one function here, named in its comment. The engine underneath is unchanged (`TwoDeviceWorld.swift`).
extension SimWorld {
    // MARK: The keyring

    /// The keyring, made with a new identity the first time it's needed.
    func keyring(_ d: SimDevice) async -> SyncKeyring {
        if let k = try? d.keyring.load() { return k }
        let k = SyncKeyring(identity: SimKeys.identity("\(d.label)#\(await d.nextIdentity())"))
        try? d.keyring.save(k)
        return k
    }

    /// Saves the keyring. Its sync key joins the secrets the check looks for, and the Nearby listener moves to the
    /// group's keys of now (a listener keeps the keys it started with, so every epoch restarts it).
    func save(_ k: SyncKeyring, on d: SimDevice) async throws {
        try d.keyring.save(k)
        if let g = k.group { secrets.add(g.syncKey.withUnsafeBytes { Data($0) }, kind: "a sync key") }
        await d.restartListener()
    }

    func group(_ d: SimDevice) -> SyncGroup? { (try? d.keyring.load())?.group }

    func identityIfAny(_ d: SimDevice) -> SyncDeviceID? { (try? d.keyring.load())?.identity.deviceID }

    func identity(_ d: SimDevice) -> SyncDeviceID {
        guard let id = identityIfAny(d) else { preconditionFailure("\(d.label) has no keyring") }
        return id
    }

    func mayLead(_ d: SimDevice) async -> Bool { await d.mayLead() }

    /// The device that signs the group's epochs, if either does.
    func mainDevice() async -> SimDevice? {
        for d in [phone, mac] {
            if let k = try? d.keyring.load(), let g = k.group, k.signer != nil, g.mainID == k.identity.deviceID { return d }
        }
        return nil
    }

    /// `SyncGroupRules.status`, from the keyring, the legacy pairing, the state's notice and `mayLead`.
    func status(_ d: SimDevice) async -> SyncGroupStatus {
        let loaded = Result { try d.keyring.load() }
        let hasGroup = (try? loaded.get())?.group != nil
        let legacy = DeviceSyncUpgrade.isLegacy(state: await d.saved, hasLegacyPairing: await d.legacyPairing,
                                                hasGroup: hasGroup)
        return SyncGroupRules.status(mode: await d.mode, keyring: loaded, legacy: legacy, notice: await d.saved?.groupNotice,
                                     mayLead: await d.mayLead())
    }

    /// The problem line: a notice first (removed, or turned off on the other device), else the last problem.
    func problemLine(_ d: SimDevice) async -> String? {
        let this = d.role == .phone ? "iPhone" : "Mac", other = d.role == .phone ? "Mac" : "iPhone"
        let error: DeviceSyncError?
        switch await d.saved?.groupNotice {
        case .closed?: error = .groupClosed
        case .removed?: error = .notInGroup
        case nil: error = await d.problem
        }
        return error.map { DeviceSyncWording.problem(for: $0, during: .syncing, thisDevice: this, otherDevice: other) }
    }

    /// The Mac leads (it can hold the bank links), the iPhone doesn't: for `macMainGroup`.
    func swapLeads() async {
        for p in phones { await p.setCanHoldBankLinks(false) }
        for m in macs { await m.setCanHoldBankLinks(true) }
    }

    // MARK: Turning on

    /// **Turning on:** a device that may lead and has no group creates one (`SyncGroup.create`), as its only member
    /// and main. Any other waits to be added.
    func createGroupIfLeading(_ d: SimDevice) async throws {
        guard !oldWay, await d.mayLead() else { return }
        var k = await keyring(d)
        guard k.group == nil else { return }
        let signer = SimKeys.signer("\(d.label)#\(await d.nextSigner())")
        let me = SyncMember(deviceID: k.identity.deviceID, engineID: d.deviceID, name: d.label, role: d.role,
                            publicKey: k.identity.publicKey, joinedAt: now(d))
        let (g, record) = try SyncGroup.create(me: me, signer: signer, now: now(d))
        k.signer = signer
        k.recoveryMAC = nil
        k.group = g
        k.lastRecord = record.encoded()
        try await save(k, on: d)
        note("\(d.label) starts a group")
    }

    // MARK: Pairing

    /// Whether the code the device shows can still be scanned (not spent, not run out).
    func codeIsLive(_ d: SimDevice) async -> Bool {
        guard let offer = await d.offer, offer.code != nil else { return false }
        return offer.secondsLeft(uptime: uptime) > 0
    }

    /// Both in the same group, each listing the other, neither told it was removed or closed, neither on today's
    /// pairing. With either on Nearby, at the same epoch too (an epoch reaches a Nearby member only through a join).
    func joinedTogether() async -> Bool {
        guard let pg = group(phone), let mg = group(mac), pg.groupID == mg.groupID,
              let pi = identityIfAny(phone), let mi = identityIfAny(mac), pg.member(mi) != nil, mg.member(pi) != nil,
              await phone.saved?.groupNotice == nil, await mac.saved?.groupNotice == nil,
              await !phone.legacyPairing, await !mac.legacyPairing else { return false }
        let pm = await phone.mode, mm = await mac.mode
        if pm == .nearby || mm == .nearby { return pg.epoch == mg.epoch }
        return true
    }

    /// **Pairing:** `JoinDriver` over a pair of `MemoryJoinChannel`s, the Mac showing the code and whichever may lead
    /// leading (the leader saves its new epoch in `welcome` before answering). Before it, the person removes from a
    /// full group a device that stopped syncing (Leave, or Off on it): "Add a device…" shows only while there's room.
    /// After it, each side applies `SyncGroupRules.afterJoin`: the shower lets go of a binding to another device; the
    /// scanner starts its records over if the shower is another device than the one it synced with, then makes what
    /// it received from any other device its own. Both drop a notice and today's pairing.
    func join(scanner p: SimDevice, shower m: SimDevice, offer: JoinOffer, code: JoinCode) async throws -> Bool {
        try await createGroupIfLeading(p)
        try await createGroupIfLeading(m)
        let pk = await keyring(p), mk = await keyring(m)
        let pLeads = await p.mayLead(), mLeads = await m.mayLead()
        if pLeads != mLeads { try await removeStaleMembers(leader: pLeads ? p : m, keeping: pLeads ? mk : pk) }
        let (shown, scanned) = await Self.runJoin(shower: joinSide(m, mk, leads: mLeads), offer: offer, uptime: uptime,
                                                  scanner: joinSide(p, pk, leads: pLeads), code: code)
        guard case .success(let pOut) = scanned, case .success(let mOut) = shown else {
            let error = Self.failure(scanned) ?? Self.failure(shown)
            await p.setProblem(error as? DeviceSyncError ?? .malformed)
            note("the join failed: \(String(describing: error))")
            return false
        }
        for (d, out) in [(p, pOut), (m, mOut)] {
            await d.clearNotice()
            await d.setLegacyPairing(false)
            await d.setProblem(nil)
            var k = await keyring(d)
            if case .joined(let g) = out {
                k.group = g
                k.signer = nil
                k.recoveryMAC = nil
                k.lastRecord = nil
            }
            try await save(k, on: d)
        }
        let leader = pLeads ? p : m
        note("\(m.label) and \(p.label) joined (epoch \(group(leader)?.epoch ?? 0))")
        try await publishEpoch(leader)
        guard let g = group(p), let shower = g.member(mk.identity.deviceID), let scannerMember = g.member(pk.identity.deviceID)
        else { throw fail("the join left the two devices in different groups") }

        if SyncGroupRules.afterJoin(state: await m.loadState(), other: scannerMember, showed: true) == .letPeerGo {
            var s = await m.loadState()
            s.letPeerGo()
            await m.saveState(s)
            note("\(m.label) lets its last iPhone go")
        }
        if SyncGroupRules.afterJoin(state: await p.loadState(), other: shower, showed: false) == .startOver {
            await startOverRecords(p)
        }
        // What came from another Mac is this iPhone's own before its first bundle to this one.
        var s = await p.loadState()
        if s.releaseCopies(notFrom: shower.engineID) { await p.saveState(s) }
        await p.resetPeerView()
        return true
    }

    /// The leader's group is full with a device other than the one joining: the person removes it first.
    func removeStaleMembers(leader: SimDevice, keeping guest: SyncKeyring) async throws {
        guard var k = try? leader.keyring.load(), var g = k.group, let signer = k.signer else { return }
        let stale = g.members.filter { $0.deviceID != g.mainID && $0.deviceID != guest.identity.deviceID }
        guard !stale.isEmpty else { return }
        for m in stale {
            note("\(leader.label) removes \(m.name), which stopped syncing")
            let (next, record) = try g.removing(m.deviceID, signer: signer, now: now(leader))
            g = next
            k.lastRecord = record.encoded()
        }
        k.group = g
        try await save(k, on: leader)
        try await publishEpoch(leader)
    }

    func joinSide(_ d: SimDevice, _ k: SyncKeyring, leads: Bool) -> JoinSide {
        let me = SyncMember(deviceID: k.identity.deviceID, engineID: d.deviceID, name: d.label, role: d.role,
                            publicKey: k.identity.publicKey, joinedAt: SyncStamp.baselineDate)
        let store = d.keyring, at = now(d)
        // As the controller: the person says Add to anything the main doesn't refuse without asking.
        return JoinSide(identity: k.identity, me: me, mayLead: leads,
                        confirm: { member in
                            guard let g = try? store.load()?.group else { return false }
                            return SyncGroupRules.addRefusal(member, to: g) == nil
                        },
                        welcome: { member in try Self.welcome(member, store: store, now: at) })
    }

    /// On the leader, after Add: the group with the member in it, saved before the welcome goes. The refusals are
    /// checked again first, as the controller does.
    static func welcome(_ m: SyncMember, store: MemorySyncKeyringStore, now: Date) throws -> JoinWelcome {
        guard var k = try store.load(), let g = k.group, let signer = k.signer else { throw DeviceSyncError.notInGroup }
        guard SyncGroupRules.addRefusal(m, to: g) == nil else { throw DeviceSyncError.cancelled }
        let joined = SyncMember(deviceID: m.deviceID, engineID: m.engineID, name: m.name, role: m.role,
                                publicKey: m.publicKey, joinedAt: now)
        let (next, record) = try g.adding(joined, signer: signer, now: now)
        k.group = next
        k.lastRecord = record.encoded()
        try store.save(k)
        return JoinWelcome(mainKey: signer.publicKey, record: record)
    }

    /// Both ends at once; each closes its end when it's done, so the other never waits on a side that gave up.
    static func runJoin(shower: JoinSide, offer: JoinOffer, uptime: Duration, scanner: JoinSide,
                        code: JoinCode) async -> (shower: Result<JoinResult, any Error>, scanner: Result<JoinResult, any Error>) {
        let (a, b) = MemoryJoinChannel.pair()
        async let shown = ended(a) { try await JoinDriver.shower(shower, offer: offer, channel: a, uptime: { uptime }) }
        async let scanned = ended(b) { try await JoinDriver.scanner(scanner, code: code, channel: b) }
        return await (shown, scanned)
    }

    static func ended(_ c: MemoryJoinChannel,
                      _ body: () async throws -> JoinResult) async -> Result<JoinResult, any Error> {
        let r: Result<JoinResult, any Error>
        do { r = .success(try await body()) } catch { r = .failure(error) }
        await c.close()
        return r
    }

    static func failure(_ r: Result<JoinResult, any Error>) -> (any Error)? {
        if case .failure(let e) = r { return e }
        return nil
    }

    /// The scanner's start-over before anything is exchanged with another device than the one it synced with:
    /// today's Off and On again, for the records only. The group, the keyring and the mode stay.
    func startOverRecords(_ d: SimDevice) async {
        note("\(d.label) starts over for another device")
        if await d.mode == .iCloud { await leaveICloud(d) }
        await d.resetGate()
        await d.dropInbox()
        await d.resetPeerView()
        await resetState(d)
        await d.setUndo(nil)
    }

    // MARK: Members

    /// The main removes the other device: a new epoch without it, published in iCloud; on Nearby it reaches no one.
    func removeOther(by main: SimDevice) async throws {
        guard var k = try? main.keyring.load(), let g = k.group, let signer = k.signer,
              let gone = identityIfAny(other(main)), g.member(gone) != nil else { return }
        note("\(main.label) removes \(other(main).label) from the group")
        let (next, record) = try g.removing(gone, signer: signer, now: now(main))
        k.group = next
        k.lastRecord = record.encoded()
        try await save(k, on: main)
        try await publishEpoch(main)
    }

    /// A full rekey on the main (same members, same recovery key), published unless `publish` is false (the main
    /// stopped right after saving it).
    func rekey(_ d: SimDevice, publish: Bool = true) async throws {
        try await rekey(d, recovery: .keep, publish: publish)
    }

    enum RecoveryChange {
        case keep, on(RecoveryKey), off
    }

    func rekey(_ d: SimDevice, recovery: RecoveryChange, publish: Bool) async throws {
        guard var k = try d.keyring.load(), let g = k.group, let signer = k.signer else { throw fail("\(d.label) isn't a main") }
        let key: Data?
        switch recovery {
        case .keep: key = g.recoveryKey
        case .on(let r):
            key = try r.publicKey()
            k.recoveryMAC = r.macKey()
        case .off:
            key = nil
            k.recoveryMAC = nil
        }
        let (next, record) = try g.rekeyed(recoveryKey: key, signer: signer, now: now(d))
        k.group = next
        k.lastRecord = record.encoded()
        try await save(k, on: d)
        note("\(d.label) rekeys the group to epoch \(next.epoch)")
        if case .off = recovery {
            let hex = ICloudRecords2.hex(next.groupID)
            await owe(d, .recoverySeals, hex)
        }
        if publish { try await publishEpoch(d) }
    }

    // MARK: Off and Leave

    /// **Off:** on the main, the group closes: `closing()` goes out as iCloud's epoch record, or on Nearby over an
    /// open connection to the other device if there is one. On a member it's Leave (its own records came down just
    /// before, with `leaveICloud`, while the keyring could still name them). Either way the keyring goes.
    func leaveGroup(_ d: SimDevice) async throws {
        guard let k = try? d.keyring.load() else { return }
        if let g = k.group, let signer = k.signer, g.mainID == k.identity.deviceID {
            // A closed group can't be restored: its recovery seals go, owed in their own step whatever the close does.
            if g.recoveryKey != nil { await owe(d, .recoverySeals, ICloudRecords2.hex(g.groupID)) }
            let record = try g.closing(signer: signer, now: now(d))
            note("\(d.label) closes the group")
            switch await d.mode {
            // Never into a group already stopped, nor one deleted from iCloud (it would put its record back).
            case .iCloud: if await groupStillInICloud(d) { cloud.publish(epoch: record.encoded(), group: g.groupID) }
            case .nearby: try await deliverClosing(record, from: d)
            case .off: break
            }
        } else if k.group != nil {
            note("\(d.label) leaves the group")
        }
        await d.setEpochPublishedIn(nil)
        try d.keyring.delete()
        await d.restartListener()
    }

    /// The close on Nearby: only over a connection that can be made now (both on Nearby, on the same keys).
    func deliverClosing(_ record: EpochRecord, from d: SimDevice) async throws {
        guard await nearbyReachable(phone, mac) else { note("the close reached no one"); return }
        var c = try await innerChannels(phone, mac)
        let body: Data
        if d === phone {
            body = try c.mac.open(c.phone.seal(kind: NearbyInner.Kind.epochRecord, record.encoded())).body
        } else {
            body = try c.phone.open(c.mac.seal(kind: NearbyInner.Kind.epochRecord, record.encoded())).body
        }
        try await applyEpoch(other(d), payload: body)
    }

    // MARK: Epochs

    /// One epoch record through `SyncGroup.accept`: a newer epoch is saved (and the inbox pruned to it); a close or a
    /// removal is saved as the notice and sync stops; a forgery is counted and dropped.
    @discardableResult
    func applyEpoch(_ d: SimDevice, payload: Data) async throws -> EpochOutcome {
        guard var k = try? d.keyring.load(), let current = k.group else { return .ignored }
        guard let record = try? EpochRecord(decoding: payload) else { return .ignored }
        let outcome = SyncGroup.accept(record, current: current, identity: k.identity)
        switch outcome {
        case .advanced(let g):
            k.group = g
            try await save(k, on: d)
            await d.prune(keeping: g.groupID, members: Set(g.members.map(\.deviceID)))
            note("\(d.label) follows the group to epoch \(g.epoch)")
        case .closed:
            await d.saveNotice(.closed)
            note("\(d.label) hears sync was turned off on the other device")
        case .removed:
            await d.saveNotice(.removed)
            note("\(d.label) hears it was removed")
        case .forged:
            forged += 1
            note("\(d.label) drops a forged epoch record")
        case .ignored:
            break
        }
        return outcome
    }

    /// **iCloud, step 1:** the changes since the last fetch into the inbox, then its epoch records first. False when
    /// sync stopped: the group closed or removed this device, or its epoch record is gone from iCloud ("delete old
    /// copy" after a restore elsewhere; seen before anything is republished, so a closed group isn't brought back).
    /// Gone means deleted since the last fetch, or, on a full fetch (which reports no deletions: a first fetch, an
    /// expired token, or back from Nearby), not there although this device published it.
    func fetchEpochs(_ d: SimDevice) async throws -> Bool {
        guard let g = group(d) else { return false }
        let token = await d.changeToken
        let ch = cloud.changes(since: token)
        await d.receive(ch.pieces, deleted: ch.deleted, token: ch.token)
        let hex = ICloudRecords2.hex(g.groupID)
        let name = "\(ICloudRecords2.epochPrefix)\(hex)"
        let published = await d.epochPublishedIn == hex
        let missing = token == 0 && published && !ch.pieces.contains { $0.recordName == name }
        if ch.deleted.contains(name) || missing {
            await d.saveNotice(.closed)
            note("\(d.label)'s group is gone from iCloud")
            return false
        }
        await d.prune(keeping: g.groupID, members: Set(g.members.map(\.deviceID)))
        for case .epoch(let payload) in await d.inbox2.ready(group: hex) {
            switch try await applyEpoch(d, payload: payload) {
            case .closed, .removed: return false
            default: break
            }
        }
        return true
    }

    /// **Republishing:** at the start of each cycle the main publishes its newest epoch record again if iCloud's (as
    /// its inbox last saw it) is older: it saved the epoch, then stopped before publishing it. A missing record goes
    /// up only if this device hasn't put it there (it made the group, then stopped, or made it on Nearby). One it put
    /// there that's gone was deleted with the group, and `fetchEpochs` stopped sync: it never comes back.
    func republish(_ d: SimDevice) async throws {
        guard let k = try? d.keyring.load(), let g = k.group, k.signer != nil, g.mainID == k.identity.deviceID else { return }
        let hex = ICloudRecords2.hex(g.groupID)
        if case .epoch(_, let held)? = await d.inbox2.pieces["\(ICloudRecords2.epochPrefix)\(hex)"] {
            if let r = try? EpochRecord(decoding: held), r.epoch >= g.epoch { return }
        } else if await d.epochPublishedIn == hex {
            return
        }
        note("\(d.label) republishes epoch \(g.epoch)")
        try await publishEpoch(d)
    }

    /// Turning iCloud on, the main publishes through the same check as a cycle: a fetch of the epoch records first
    /// (from the start, so a group deleted while this device was away is seen as closed), then `republish`.
    func publishOnTurningOn(_ d: SimDevice) async throws {
        guard await d.saved?.groupNotice == nil, let k = try? d.keyring.load(), let g = k.group, k.signer != nil,
              g.mainID == k.identity.deviceID else { return }
        guard try await fetchEpochs(d) else { return }
        try await republish(d)
    }

    /// The main's epoch record to iCloud (only in iCloud mode, and never once sync stopped), and with the recovery key
    /// on, the recovery seals of this epoch: the sync key's, and the bank logins'. It remembers the group it published.
    func publishEpoch(_ d: SimDevice) async throws {
        guard await d.mode == .iCloud, await d.saved?.groupNotice == nil, let k = try? d.keyring.load(), let g = k.group,
              k.signer != nil, g.mainID == k.identity.deviceID, let last = k.lastRecord else { return }
        guard await groupStillInICloud(d) else { return }
        cloud.publish(epoch: last, group: g.groupID)
        let hex = ICloudRecords2.hex(g.groupID)
        await d.heardEpoch(of: hex)
        await d.setEpochPublishedIn(hex)
        guard let mac = k.recoveryMAC, let key = g.recoveryKey else { return }
        // The key is on again: a delete still owed for this group's seals would take the new ones.
        if var s = await d.saved, s.iCloudOwed.recoverySeals.contains(hex) {
            s.iCloudOwed.withdraw(sealsOf: hex, in: Self.account)
            await d.saveState(s)
        }
        cloud.put(.recovery(group: hex, payload: try SyncRecoverySeal.seal(g, macKey: mac)))
        let logins = try RecoveryBankLogins.current(vault: d.vault, items: try await d.export().items)
        cloud.put(.recoveryBanks(group: hex, payload: try RecoveryBankLogins.seal(logins, groupID: g.groupID, epoch: g.epoch,
                                                                                    to: key, macKey: mac)))
    }

    /// Bundles in iCloud are cut this small, so even the simulation's bundles take a few chunks.
    static let simChunkBytes = 4096

    /// **iCloud, step 3 (`sendThroughICloud`):** the bundle, sealed for the group's current epoch with the next
    /// generation from iCloud, if the other device lacks something or the epoch moved since the last upload. The first
    /// new upload takes today's record under this engine ID away.
    func upload(_ d: SimDevice) async throws {
        guard SyncGroupRules.mayUpload(await status(d), mode: await d.mode), let k = try? d.keyring.load(),
              let g = k.group else { return }
        let mine = try await build(d)
        let epoch = "\(ICloudRecords2.hex(g.groupID))-\(g.epoch)"
        let moved = await d.uploadedIn != epoch
        guard await d.needsSend(mine.bundle) || moved else { return }
        guard await groupStillInICloud(d) else { return }
        await d.uploading()
        let delayed = rng.chance(faults.delayUpload)
        let chunk = mine.data.count <= 64 * Self.simChunkBytes ? Self.simChunkBytes : BundleSeal.chunkBytes
        let sealed = try BundleSeal.seal(mine.data, group: g, me: k.identity.deviceID, role: d.role,
                                         generation: cloud.nextGeneration(k.identity.deviceID), chunkBytes: chunk)
        cloud.upload(sealed, delayed: delayed)
        await d.sent(mine.bundle)
        await d.setUploadedIn(epoch)
        note("\(d.label) uploads\(delayed ? " (late)" : "") at epoch \(g.epoch)")
        if cloud.legacy[d.deviceID] != nil {
            await owe(d, .legacyRecords, d.deviceID)
            if cloud.legacy[d.deviceID] == nil { note("\(d.label)'s record from before the update goes") }
        }
    }

    // MARK: Deletes still owed in iCloud (Task 16, fix round 1)

    /// `oweRecoverySeals` and `oweLegacyRecords`: saved as owed in the state first, in the one account both devices
    /// use, then tried at once.
    func owe(_ d: SimDevice, _ kind: ICloudOwedDeletes.Item.Kind, _ id: String) async {
        var s = await d.loadState()
        s.iCloudOwed.owe(kind, id, in: Self.account)
        await d.saveState(s)
        await settleOwed(d)
    }

    /// `settleICloudDeletes`, on a launch, an activation, a cycle or a sign-in, with sync off too: every delete owed in
    /// this account is tried, and each goes from the list only once iCloud confirms it there. While deletes fail
    /// (`SimCloud.failingDeletes`), they stay owed and the try is counted.
    func settleOwed(_ d: SimDevice) async {
        guard var s = await d.saved, !s.iCloudOwed.isEmpty else { return }
        let items = s.iCloudOwed.toTry(in: Self.account)
        if cloud.failingDeletes {
            if !items.isEmpty { s.iCloudOwed.tryFailed() }
            note("\(d.label)'s iCloud deletes fail: still owed")
        } else {
            for item in items {
                let found: Bool
                switch item.kind {
                case .recoverySeals:
                    let names = [ICloudRecords2.recoveryPrefix, ICloudRecords2.recoveryBanksPrefix].map { $0 + item.id }
                    found = names.contains { cloud.names.contains($0) }
                    for name in names { cloud.delete(name) }
                case .legacyRecords:
                    found = cloud.legacy.removeValue(forKey: item.id) != nil
                case .ownBundles:
                    // A device's own bundles left when leaving iCloud failed (final review, minor 1).
                    let names = cloud.names.filter { name in
                        switch ICloudRecords2.parse(name: name) {
                        case .manifest(_, let d)?, .chunk(_, let d, _)?: d == item.id
                        default: false
                        }
                    }
                    found = !names.isEmpty
                    for name in names { cloud.delete(name) }
                }
                if ICloudOwedDeletes.confirms(item, in: Self.account, found: found) {
                    s.iCloudOwed.confirmed(item, in: Self.account)
                }
            }
        }
        await d.saveState(s)
    }

    /// The one iCloud account both devices are signed in to.
    static let account = "the simulation's account"

    /// **Before anything goes into the group in iCloud** (`groupStillInICloud`, Task 16's pre-review fix): an epoch
    /// record this device published, or holds from a fetch, that no fetch, publish or look-up reported since the last
    /// fetch began or its last upload is looked up by ID. CKSyncEngine refetches from the start on its own when its
    /// change token expires, reporting no deletions, so a group deleted meanwhile would go unreported. Gone closes it.
    func groupStillInICloud(_ d: SimDevice) async -> Bool {
        guard await d.saved?.groupNotice == nil, let g = group(d) else { return false }
        let hex = ICloudRecords2.hex(g.groupID)
        let published = await d.epochPublishedIn == hex
        let held = await d.inbox2.pieces["\(ICloudRecords2.epochPrefix)\(hex)"] != nil
        let heard = await d.epochHeard[hex]
        switch SyncGroupRules.beforeWriting(heard: heard, record: published || held ? .there : .absent, seenIn: nil,
                                            groupHex: hex) {
        case .write:
            return true
        case .lookUp where cloud.epochRecord(of: g.groupID) != nil:
            await d.heardEpoch(of: hex)
            return true
        case .lookUp, .closed:
            await d.saveNotice(.closed)
            note("\(d.label) looks its group up: gone from iCloud")
            return false
        }
    }

    /// CKSyncEngine's own refetch after its change token expired: the zone's records from the start and no deletions,
    /// in what the device takes for an ordinary fetch (it can't tell).
    func refetchFromScratchUnnoticed(_ d: SimDevice) async {
        let ch = cloud.changes(since: 0)
        await d.receive(ch.pieces, deleted: [], token: ch.token)
        note("\(d.label)'s change token expired: iCloud refetched from the start, reporting no deletions")
    }

    /// The bundle is this device's own (its group device ID): skipped, never opened or consumed.
    func isOwnBundle(_ h: BundleHeader, identity: DeviceIdentity) -> Bool { h.deviceID == identity.deviceID }

    /// **iCloud, step 4:** each whole bundle of this group in the inbox: this device's own skipped; one of a newer
    /// epoch than this device's held for its record (never counted, never consumed); the rest opened with
    /// `BundleSeal.open(after:)` the mark held for its sender. Opened, its engine ID and role must be the member's
    /// (else forged). Every one opened or refused is consumed; the marks rise only after the merge.
    func fetchBundles(_ d: SimDevice) async throws {
        guard let k = try? d.keyring.load(), let g = k.group else { return }
        let hex = ICloudRecords2.hex(g.groupID)
        var taken: [BundleHeader] = []
        for case .bundle(let manifest, let chunks) in await d.inbox2.ready(group: hex) {
            guard let header = try? BundleSeal.header(ofManifest: manifest) else { continue }
            if isOwnBundle(header, identity: k.identity) { continue }
            if header.epoch > g.epoch { continue }
            let names = [ICloudRecords2.manifestName(group: hex, device: header.deviceID.hex)]
                + (0..<header.chunkCount).map { ICloudRecords2.chunkName(group: hex, device: header.deviceID.hex, index: $0) }
            let mark = await d.inbox2.mark(for: header)
            do {
                let opened = try BundleSeal.open(manifest: manifest, chunks: chunks, group: g, after: mark)
                guard let b = try? DeviceSyncCodec.decode(opened.plaintext) else {
                    note("\(d.label) can't read a bundle")
                    await d.consume(names)
                    continue
                }
                guard let member = g.member(opened.header.deviceID), b.deviceID == member.engineID, b.role == member.role else {
                    forged += 1
                    note("\(d.label) drops a bundle that isn't its member's")
                    await d.consume(names)
                    continue
                }
                await receiveFromICloud(d, b)
                taken.append(opened.header)
            } catch DeviceSyncError.forged {
                forged += 1
                note("\(d.label) drops a forged bundle")
            } catch {
                note("\(d.label) skips a bundle: \(error)")
            }
            await d.consume(names)
        }
        try await mergeArrived(d)
        for h in taken { await d.accept(h) }
        await noteNewerVersion(d, group: hex)
    }

    /// A manifest of this group in a newer format: the problem line asks to update both devices. (`ICloudInbox2.ready`
    /// leaves such a manifest out without a word; the controller looks for it as this does.)
    func noteNewerVersion(_ d: SimDevice, group: String) async {
        for case .manifest(group, _, let payload) in await d.inbox2.pieces.values {
            do {
                _ = try BundleSeal.header(ofManifest: payload)
            } catch DeviceSyncError.unsupportedVersion(let v) {
                await d.setProblem(.unsupportedVersion(v))
                note("\(d.label) finds a bundle of format \(v)")
                return
            } catch {}
        }
    }

    // MARK: Nearby

    /// The iPhone reaches the Mac's listener: both on Nearby, the iPhone joined, and its group's keys the same as the
    /// ones the listener answers to (service name and PSK: TLS goes through only then).
    func nearbyReachable(_ p: SimDevice, _ m: SimDevice) async -> Bool {
        guard await p.mode == .nearby, await m.mode == .nearby, let g = group(p), let lk = await m.listenerKeys else {
            return false
        }
        let pk = NearbySessionKeys(group: g)
        return pk.serviceName == lk.serviceName && pk.psk == lk.psk
    }

    /// The inner layer over the TLS session: the Mac's offer, the iPhone's reply, a random exporter both read.
    func innerChannels(_ p: SimDevice, _ m: SimDevice) async throws -> (phone: NearbyInnerChannel, mac: NearbyInnerChannel) {
        guard let pg = group(p), let lk = await m.listenerKeys else { throw DeviceSyncError.connectionFailed }
        let exporter = SyncCrypto.randomBytes(NearbyTLS.exporterByteCount)
        let offer = try NearbyInner.Offer(me: identity(m))
        let (reply, phoneChannel) = try NearbyInner.connect(offer: offer.message, me: identity(p),
                                                            keys: NearbySessionKeys(group: pg), exporter: exporter)
        return (phoneChannel, try offer.accept(reply, keys: lk, exporter: exporter))
    }

    /// The hellos, sealed both ways: each must be a member of the other's group with its engine ID and role, from the
    /// device the channel was keyed with. Nil when either isn't.
    func swapHellos(_ p: SimDevice, _ m: SimDevice,
                    _ c: inout (phone: NearbyInnerChannel, mac: NearbyInnerChannel)) async throws -> (SyncMember, SyncMember)? {
        guard let pg = group(p), let lk = await m.listenerKeys else { return nil }
        let mine = NearbySessionHello(deviceID: identity(p), engineID: p.deviceID, role: p.role)
        let theirs = NearbySessionHello(deviceID: identity(m), engineID: m.deviceID, role: m.role)
        let heard = try NearbySessionHello(decoding: c.mac.open(c.phone.seal(kind: NearbyInner.Kind.hello, mine.encoded())).body)
        let answer = try NearbySessionHello(decoding: c.phone.open(c.mac.seal(kind: NearbyInner.Kind.hello, theirs.encoded())).body)
        guard heard.matches(lk.group), heard.deviceID == c.mac.peer, let phoneMember = lk.group.member(heard.deviceID),
              answer.matches(pg), answer.deviceID == c.phone.peer, let macMember = pg.member(answer.deviceID) else {
            forged += 1
            return nil
        }
        return (phoneMember, macMember)
    }

    // MARK: The recovery key (iCloud only)

    /// Turning the recovery key on: a full rekey with its public key, and the seals of the new epoch published.
    func turnOnRecovery() async throws -> RecoveryKey {
        guard let main = await mainDevice() else { throw fail("no main to turn the recovery key on") }
        let key = try RecoveryKey.make()
        secrets.add(key.seed, kind: "a recovery seed")
        try await rekey(main, recovery: .on(key), publish: true)
        return key
    }

    /// `bankLoginsChanged`: a bank linked or unlinked on the main, with the recovery key on, seals the logins again.
    func bankLoginsChanged(_ d: SimDevice) async throws {
        guard await d.mode == .iCloud, let k = try? d.keyring.load(), let g = k.group, k.signer != nil,
              g.mainID == k.identity.deviceID, let mac = k.recoveryMAC, let key = g.recoveryKey else { return }
        let logins = try RecoveryBankLogins.current(vault: d.vault, items: try await d.export().items)
        cloud.put(.recoveryBanks(group: ICloudRecords2.hex(g.groupID),
                                 payload: try RecoveryBankLogins.seal(logins, groupID: g.groupID, epoch: g.epoch, to: key,
                                                                      macKey: mac)))
    }

    /// A new key: the same as turning it on again.
    func newRecoveryKey() async throws -> RecoveryKey { try await turnOnRecovery() }

    /// Off: a full rekey without it, and both recovery records go.
    func turnOffRecovery() async throws {
        guard let main = await mainDevice() else { throw fail("no main to turn the recovery key off") }
        try await rekey(main, recovery: .off, publish: true)
    }

    /// A new iPhone restores with the recovery key (design §8):
    /// 1. it reads everything in iCloud and opens the one recovery seal there with the key, then the old group's
    ///    roster from its epoch record;
    /// 2. it opens the old main's bundle, and any other member's;
    /// 3. `RecoveryRestore.apply` puts the old main's data on it, its banks kept linked (tokens to its vault);
    /// 4. its records carry on the old main's engine ID and session, with the stamps the restore made: the other
    ///    members are bound to that engine and session, so joining them again is no new peer and no second first sync;
    /// 5. any other member's bundle merges as a normal first sync;
    /// 6. it starts a new group, as its main.
    /// The old group stays in iCloud until the person deletes the old copy (`deleteOldCopy`). Returns the plan.
    func restoreOnNewPhone(typed: String) async throws -> RestorePlan {
        let key = try RecoveryKey(typed: typed)
        let all = cloud.changes(since: 0).pieces
        let seals = all.compactMap { p -> Data? in if case .recovery(_, let d) = p { return d }; return nil }
        guard seals.count == 1 else { throw fail("\(seals.count) recovery seals in iCloud") }
        let recovered = try SyncRecoverySeal.open(seals[0], key: key)
        guard let epochRecord = cloud.epochRecord(of: recovered.groupID) else { throw fail("no epoch record for the restore") }
        let members = try DeviceSyncRestore.roster(epochPayload: epochRecord, recovered: recovered)
        let readable = SyncGroup(groupID: recovered.groupID, syncKey: recovered.syncKey, epoch: recovered.epoch,
                                 members: members, mainID: recovered.mainID, mainKey: recovered.mainKey, recoveryKey: nil,
                                 serviceName: "0000RESTORE0")
        var mainBundle: DeviceSyncBundle?
        var others: [DeviceSyncBundle] = []
        for b in cloud.bundles(of: recovered.groupID) {
            guard let opened = try? BundleSeal.open(manifest: b.manifest, chunks: b.chunks, group: readable, after: nil),
                  let member = readable.member(opened.header.deviceID),
                  let bundle = try? DeviceSyncCodec.decode(opened.plaintext),
                  bundle.deviceID == member.engineID, bundle.role == member.role else { continue }
            if member.deviceID == recovered.mainID { mainBundle = bundle } else { others.append(bundle) }
        }
        guard let mainBundle else { throw fail("no bundle from the old main to restore") }

        let letters = ["A", "B", "C", "D", "E", "F"]
        let device = try SimDevice(label: "iPhone \(letters[min(phones.count, letters.count - 1)])", role: .phone,
                                   deviceID: mainBundle.deviceID)
        try await device.bootstrap()
        phones.append(device)
        phone = device
        await markEvent()
        note("\(device.label) restores with the recovery key")
        let t = now(device)
        let banks = cloud.recoveryBanks(of: recovered.groupID)
        let plan = try await RecoveryRestore.apply(banksPayload: banks, groupID: recovered.groupID, key: key,
                                                   vault: device.vault, store: device.store) { linked in
            DeviceSyncRestore.plan(mainBundle: mainBundle, linkedItemIDs: linked, now: t)
        }
        await device.saveState(Self.continuing(DeviceSyncRestore.initialState(fromMainBundle: mainBundle, now: t),
                                               from: mainBundle))
        await device.setMode(.iCloud)
        for b in others { await deliver(b, to: device) }
        try await mergeArrived(device)
        try await createGroupIfLeading(device)
        try await publishEpoch(device)
        try await afterStep()
        return plan
    }

    /// The restore's state, carrying on the old main's engine ID and session: the stamps the restore gave the fresh
    /// engine ID (values the bundle didn't stamp) are this engine's.
    static func continuing(_ s: DeviceSyncState, from b: DeviceSyncBundle) -> DeviceSyncState {
        var out = s
        out.deviceID = b.deviceID
        out.sessionID = b.sessionID
        for (key, stamp) in s.stamps.stamps where stamp.deviceID == s.deviceID {
            var moved = stamp
            moved.deviceID = b.deviceID
            out.stamps.stamps[key] = moved
        }
        return out
    }

    /// "Delete old copy": the old group's records, by its group ID.
    func deleteOldCopy(_ group: Data) {
        note("the person deletes the old copy")
        cloud.removeGroup(group)
    }

    /// New transactions at one of `d`'s banks (a refresh on that device).
    func refreshBanks(on d: SimDevice) async throws {
        let p = try await d.export()
        let banks = Set(bankIDs(p))
        guard let a = sorted(p.accounts.filter { banks.contains($0.itemID) && $0.kind != .investment }, by: \.id).first else { return }
        note("\(d.label) refreshes \(a.itemID)")
        try await d.store.applyTransactionSync(itemID: a.itemID, added: [plaidTxn(account: a.id)], modified: [], removedIDs: [],
                                               nextCursor: SimSecrets.cursor(nextSeq()))
    }

    // MARK: Before the update (for `upgradeKeepsEngineID`)

    /// The update: format 2 from here on. The keyrings start empty, today's pairing stays (the legacy flag), and
    /// today's records stay in iCloud until each device's first new upload.
    func update() async {
        note("both devices update")
        oldWay = false
        for d in phones + macs { await d.restartListener() }
    }

    /// Today's Nearby pairing: a new code on the Mac (it lets its iPhone go), scanned by the iPhone.
    func pairUpTheOldWay() async throws -> Bool {
        guard await phone.mode == .nearby, await mac.mode == .nearby, await !phone.legacyPairing else { return false }
        await markEvent()
        await newCode(mac)
        return try await scanTheOldWay(phone, mac)
    }

    /// Today's `pair(qrString:)`: another Mac than the one it synced with starts sync over first.
    func scanTheOldWay(_ p: SimDevice, _ m: SimDevice) async throws -> Bool {
        note("\(p.label) scans \(m.label)'s code (today's pairing)")
        if await p.mode != .nearby { try await turnOn(p, .nearby) }
        if DeviceSyncPolicy.startsOverBeforePairing(await p.loadState(), with: m.deviceID) {
            try await turnOff(p, removeSyncedBanks: false)
            try await turnOn(p, .nearby)
        }
        var s = await p.loadState()
        if s.releaseCopies(notFrom: m.deviceID) { await p.saveState(s) }
        await p.setLegacyPairing(true)
        await m.setLegacyPairing(true)
        await p.resetPeerView()
        return true
    }

    /// Today's iCloud cycle: the bundle as it is (format 1) under the engine ID, then the other device's.
    func iCloudCycleTheOldWay(_ d: SimDevice, fetch: Bool) async throws {
        let mine = try await build(d)
        if await d.needsSend(mine.bundle) {
            _ = rng.chance(faults.delayUpload)
            cloud.legacy[d.deviceID] = mine.data
            await d.sent(mine.bundle)
            note("\(d.label) uploads (today's format)")
        }
        guard fetch else { return }
        for (engine, data) in cloud.legacy.sorted(by: { $0.key < $1.key }) where engine != d.deviceID {
            if let b = try? DeviceSyncCodec.decode(data) { await receiveFromICloud(d, b) }
        }
        try await mergeArrived(d)
    }

    // MARK: The secrets check

    /// No sync key, join secret or recovery seed in any of sync's files on any device or in anything in iCloud (held
    /// or waiting), and no Plaid token either. Each file is read again only once it changed, or for secrets made since.
    func checkGroupSecrets() async throws {
        for d in phones + macs {
            for f in SimFile.allCases {
                let key = "\(d.label) \(f)"
                let version = await d.version(f)
                let held = scanned[key]
                if let held, held.version == version, held.secrets == secrets.count { continue }
                let from = held.map { $0.version == version ? $0.secrets : 0 } ?? 0
                if let data = await d.file(f) {
                    if let kind = secrets.find(in: data, from: from) { throw fail("\(d.label)'s \(f) file holds \(kind)") }
                    if from == 0, SimSecrets.containsToken(data) { throw fail("\(d.label)'s \(f) file holds a Plaid token") }
                }
                scanned[key] = (version, secrets.count)
            }
        }
        for payload in cloud.payloads(after: cloudScanned.seq) + cloud.pendingPayloads {
            if let kind = secrets.find(in: payload) { throw fail("iCloud holds \(kind)") }
            if SimSecrets.containsToken(payload) { throw fail("iCloud holds a Plaid token") }
        }
        if secrets.count > cloudScanned.secrets {
            for payload in cloud.payloads(after: 0) {
                if let kind = secrets.find(in: payload, from: cloudScanned.secrets) { throw fail("iCloud holds \(kind)") }
            }
        }
        for data in cloud.legacy.values {
            let json = SimSecrets.bundleJSON(data)
            if let kind = secrets.find(in: json) { throw fail("today's record in iCloud holds \(kind)") }
            if SimSecrets.containsToken(json) { throw fail("today's record in iCloud holds a Plaid token") }
        }
        cloudScanned = (cloud.seq, secrets.count)
    }

    enum PlantedSecret: CaseIterable {
        case syncKey, joinSecret, recoverySeed, tokenMarker
    }

    /// One secret where it must never be, for the check's own test: the sync key (base64) in the Mac's state, the
    /// join secret (hex) in the other iPhone's, the recovery seed (raw) in an iCloud record, a token in the other
    /// Mac's state.
    func plant(_ kind: PlantedSecret) async throws {
        func last(_ k: String) throws -> Data {
            guard let v = secrets.values.last(where: { $0.kind == k })?.value else { throw fail("no \(k) to plant") }
            return v
        }
        switch kind {
        case .syncKey:
            var s = await mac.loadState()
            s.undoCopyID = try last("a sync key").base64EncodedString()
            await mac.saveState(s)
        case .joinSecret:
            var s = await phones[1].loadState()
            s.undoCopyID = try last("a join secret").map { String(format: "%02x", $0) }.joined()
            await phones[1].saveState(s)
        case .recoverySeed:
            guard let g = group(phone) else { throw fail("no group") }
            cloud.put(.recoveryBanks(group: ICloudRecords2.hex(g.groupID),
                                     payload: Data(repeating: 7, count: 9) + (try last("a recovery seed")) + Data(count: 3)))
        case .tokenMarker:
            var s = await macs[1].loadState()
            s.undoCopyID = SimSecrets.token(99)
            await macs[1].saveState(s)
        }
    }
}
