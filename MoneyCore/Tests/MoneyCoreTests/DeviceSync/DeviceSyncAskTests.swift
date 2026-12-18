import Foundation
import Testing
@testable import MoneyCore

/// Ask conversations, learned wordings and "How did I do?" rejections between an iPhone and a Mac (Ask chat Task 13),
/// through the real `DeviceSyncApply`, `DeviceSyncMerge`, `DeviceSyncBundle` and the extras codec. Each device keeps its
/// Ask store as the app does (`AskConversations`), reads it as the app's `collect` does (every value, with the
/// conversations outside the last 90 days or the newest 100 kept back) and writes what a merge settles as the app's
/// `apply` does. The switch "Sync Ask conversations" is per device: off, the folder is unknown to sync.
@Suite struct DeviceSyncAskTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let day: TimeInterval = 86_400

    static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }

    static func person(_ n: Int, _ text: String, at seconds: TimeInterval) -> AskChatMessage {
        AskChatMessage(id: id(n), from: .person, at: at(seconds), text: text, turn: "person")
    }

    static func answer(_ n: Int, _ text: String, at seconds: TimeInterval, asks: Bool = false) -> AskChatMessage {
        AskChatMessage(id: id(n), from: .app, at: at(seconds), text: text, turn: "answer", kindID: "spendTotal",
                       sentence: "How much did I spend last month?", asksHowDidIDo: asks, askedWords: "spend last month")
    }

    /// Two devices that have synced once: whatever each held before is on both.
    static func paired(phone: AskConversations = AskConversations(), mac: AskConversations = AskConversations())
        async throws -> (AskSyncDevice, AskSyncDevice) {
        let p = AskSyncDevice(id: "phone-1", role: .phone, ask: phone)
        let m = AskSyncDevice(id: "mac-1", role: .mac, ask: mac)
        try await exchange(p, m, at: at(60))
        return (p, m)
    }

    /// `from` makes its bundle and `to` merges it.
    static func send(_ from: AskSyncDevice, to: AskSyncDevice, at now: Date) async throws -> DeviceSyncBundle {
        let bundle = try await from.prepare(now: now)
        try await to.merge(bundle, now: now.addingTimeInterval(1))
        return bundle
    }

    /// Both ways, twice, so whatever either sends back after a merge has arrived too.
    static func exchange(_ a: AskSyncDevice, _ b: AskSyncDevice, at now: Date) async throws {
        _ = try await send(a, to: b, at: now)
        _ = try await send(b, to: a, at: now.addingTimeInterval(2))
        _ = try await send(a, to: b, at: now.addingTimeInterval(4))
        _ = try await send(b, to: a, at: now.addingTimeInterval(6))
    }

    /// Both devices hold the same Ask data, as sync carries it (the order conversations were added in aside).
    static func same(_ a: AskSyncDevice, _ b: AskSyncDevice) async -> Bool {
        let x = await a.ask, y = await b.ask
        return DeviceSyncExtrasCodec.encode(.init(ask: x)) == DeviceSyncExtrasCodec.encode(.init(ask: y))
            && Set(x.all.map(\.id)) == Set(y.all.map(\.id))
    }

    static func askKeys(_ b: DeviceSyncBundle) -> [EditRecord] {
        b.edits.filter { $0.key.hasPrefix(DeviceSyncExtrasCodec.askPrefix) }
    }

    /// A conversation the person started at `seconds` with one question and its answer.
    static func conversation(_ n: Int, at seconds: TimeInterval, question: String = "How much did I spend last month?")
        -> (UUID, [AskChatMessage]) {
        (id(900_000 + n), [person(n * 100 + 1, question, at: seconds), answer(n * 100 + 2, "$1,240.", at: seconds + 1)])
    }

    static func store(_ conversations: [(UUID, [AskChatMessage])]) -> AskConversations {
        var a = AskConversations()
        for (cid, messages) in conversations { for m in messages { a.append(m, to: cid) } }
        return a
    }

    // MARK: Conversations

    @Test func bothDevicesAddingMessagesToOneConversationKeepBoth() async throws {
        let (cid, first) = Self.conversation(1, at: 0)
        let (phone, mac) = try await Self.paired(phone: Self.store([(cid, first)]))
        #expect(await mac.ask.live(cid)?.messages.count == 2)

        // Each device adds to it before hearing from the other.
        await phone.change { $0.append(Self.person(11, "and in November?", at: 100), to: cid) }
        await mac.change { $0.append(Self.person(12, "what about groceries?", at: 101), to: cid) }
        try await Self.exchange(phone, mac, at: Self.at(200))

        let ids = [Self.id(101), Self.id(102), Self.id(11), Self.id(12)]
        #expect(await phone.ask.live(cid)?.messages.map(\.id) == ids)
        #expect(await mac.ask.live(cid)?.messages.map(\.id) == ids)
        #expect(await Self.same(phone, mac))
    }

    @Test func aDeletionWinsOverAnOlderCopy() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (c2, m2) = Self.conversation(2, at: 10)
        let (phone, mac) = try await Self.paired(phone: Self.store([(c1, m1), (c2, m2)]))

        await phone.change { $0.delete(c1, at: Self.at(300)) }
        try await Self.exchange(phone, mac, at: Self.at(400))

        // The Mac's copy was older: it goes, and nothing of it comes back to the iPhone.
        #expect(await mac.ask.live(c1) == nil)
        #expect(await mac.ask.all.first { $0.id == c1 }?.deleted == true)
        #expect(await mac.ask.all.first { $0.id == c1 }?.messages.isEmpty == true)
        #expect(await phone.ask.live(c1) == nil)
        #expect(await mac.ask.live(c2) != nil)
        #expect(await Self.same(phone, mac))
        // The Mac's next bundle carries the tombstone and the messages' deletions, never the old words.
        let back = try await mac.prepare(now: Self.at(500))
        let gone = Self.askKeys(back).filter { $0.key.contains(c1.uuidString) }
        #expect(gone.count == 3)
        #expect(gone.filter { $0.value != nil }.count == 1)
        let carried = String(decoding: try JSONEncoder().encode(gone), as: UTF8.self)
        #expect(!carried.contains("spend"))
    }

    @Test func deleteAllConversationsReachesTheOtherDevice() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (c2, m2) = Self.conversation(2, at: 10)
        let (phone, mac) = try await Self.paired(phone: Self.store([(c1, m1)]), mac: Self.store([(c2, m2)]))
        #expect(await phone.ask.live(c2) != nil)

        await mac.change { $0.deleteAll(at: Self.at(300)) }
        try await Self.exchange(phone, mac, at: Self.at(400))
        #expect(await phone.ask.all.allSatisfy(\.deleted))
        #expect(await mac.ask.all.allSatisfy(\.deleted))
    }

    @Test func aMessageEditedInPlaceArrivesWithTheNewerEdit() async throws {
        let (cid, messages) = Self.conversation(1, at: 0)
        var asking = messages
        asking[1].asksHowDidIDo = true
        let (phone, mac) = try await Self.paired(phone: Self.store([(cid, asking)]))
        #expect(await mac.ask.live(cid)?.messages[1].asksHowDidIDo == true)

        // The friendly line arrives, and the person answers the row.
        await phone.change {
            $0.update(Self.id(102), in: cid) { m in
                m.line = "That's a little more than usual."
                m.asksHowDidIDo = false
            }
        }
        try await Self.exchange(phone, mac, at: Self.at(200))
        let edited = try #require(await mac.ask.live(cid)?.messages[1])
        #expect(edited.line == "That's a little more than usual.")
        #expect(!edited.asksHowDidIDo)

        // Then the Mac re-answers it from a tapped blank: the newer edit wins on both.
        await mac.change { $0.update(Self.id(102), in: cid) { m in m.text = "$980." } }
        try await Self.exchange(phone, mac, at: Self.at(300))
        #expect(await phone.ask.live(cid)?.messages[1].text == "$980.")
        #expect(await Self.same(phone, mac))
    }

    // MARK: Learned wordings and rejections

    @Test func aForgottenWordingStaysForgottenAfterARoundTrip() async throws {
        var learned = AskConversations()
        learned.learned.learn("greenleaf since halloween", kind: try #require(QuestionKind.named("spendOn")), at: Self.at(0))
        learned.learned.reject("coffee last month", kind: try #require(QuestionKind.named("spendTotal")), at: Self.at(1))
        let (phone, mac) = try await Self.paired(phone: learned)
        #expect(await mac.ask.learned == learned.learned)

        await phone.change { $0.learned = LearnedWordings() }
        try await Self.exchange(phone, mac, at: Self.at(200))
        #expect(await mac.ask.learned.isEmpty)
        #expect(await phone.ask.learned.isEmpty)

        // Stamped deletions: the Mac's next bundles say so, and another round brings nothing back.
        let back = try await mac.prepare(now: Self.at(300))
        #expect(!Self.askKeys(back).isEmpty)
        #expect(Self.askKeys(back).allSatisfy { $0.value == nil && $0.stamp.deleted })
        try await Self.exchange(phone, mac, at: Self.at(400))
        #expect(await phone.ask.learned.isEmpty)
        #expect(await mac.ask.learned.isEmpty)
    }

    @Test func aRejectionReachesTheOtherDeviceAndBothDevicesRejectionsSurvive() async throws {
        let (phone, mac) = try await Self.paired()
        let words = "coffee last month"
        let spendTotal = try #require(QuestionKind.named("spendTotal"))
        let spendOn = try #require(QuestionKind.named("spendOn"))
        let topStores = try #require(QuestionKind.named("topStores"))

        await phone.change { $0.learned.reject(words, kind: spendTotal, at: Self.at(100)) }
        try await Self.exchange(phone, mac, at: Self.at(200))
        #expect(await mac.ask.learned.isRejected(words, kind: spendTotal))

        // The same words said No to on both devices, for different questions, before either hears of the other's.
        await phone.change { $0.learned.reject(words, kind: spendOn, at: Self.at(300)) }
        await mac.change { $0.learned.reject(words, kind: topStores, at: Self.at(301)) }
        try await Self.exchange(phone, mac, at: Self.at(400))
        for device in [phone, mac] {
            #expect(await device.ask.learned.rejectedKinds(words) == ["spendTotal", "spendOn", "topStores"])
        }
    }

    @Test func aWordingLearnedOnBothDevicesKeepsTheNewer() async throws {
        let (phone, mac) = try await Self.paired()
        await phone.change { $0.learned.learn("my coffee", kind: QuestionKind.named("spendOn")!, at: Self.at(100)) }
        try await Self.exchange(phone, mac, at: Self.at(200))
        await mac.change { $0.learned.learn("my coffee", kind: QuestionKind.named("topStores")!, at: Self.at(300)) }
        try await Self.exchange(phone, mac, at: Self.at(400))
        #expect(await phone.ask.learned.kind(for: "my coffee")?.id == "topStores")
        #expect(await phone.ask.learned == mac.ask.learned)
    }

    // MARK: The switch

    @Test func theSwitchOffSendsTakesAndDeletesNothingAndOnBringsTheOtherDevicesCopiesBack() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        var start = Self.store([(c1, m1)])
        start.learned.learn("greenleaf since halloween", kind: QuestionKind.named("spendOn")!, at: Self.at(2))
        let (phone, mac) = try await Self.paired(phone: start)
        #expect(await mac.ask.live(c1) != nil)

        await mac.setSwitch(false)
        // Off, the Mac sends nothing of Ask.
        let fromMac = try await Self.send(mac, to: phone, at: Self.at(100))
        #expect(Self.askKeys(fromMac).isEmpty)

        // The iPhone carries on; the Mac takes none of it.
        let (c2, m2) = Self.conversation(2, at: 150)
        await phone.change { a in
            a.append(Self.person(11, "and in November?", at: 140), to: c1)
            for m in m2 { a.append(m, to: c2) }
        }
        let macBefore = await mac.ask
        _ = try await Self.send(phone, to: mac, at: Self.at(200))
        #expect(await mac.ask == macBefore)

        // Off, the Mac deletes a conversation and forgets its wordings: nothing is marked deleted, nothing sent, and the
        // iPhone keeps all of it.
        await mac.change { a in
            a.delete(c1, at: Self.at(250))
            a.learned = LearnedWordings()
        }
        let quiet = try await Self.send(mac, to: phone, at: Self.at(300))
        #expect(Self.askKeys(quiet).isEmpty)
        #expect(!(await mac.state.stamps.stamps.keys.contains { $0.hasPrefix(DeviceSyncExtrasCodec.askPrefix) }))
        #expect(await phone.ask.live(c1)?.messages.count == 3)
        #expect(await phone.ask.learned.kind(for: "greenleaf since halloween") != nil)

        // On again: the iPhone's copies come back, the deleted conversation and the forgotten wording included.
        await mac.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(400))
        #expect(await mac.ask.live(c1)?.messages.count == 3)
        #expect(await mac.ask.live(c2) != nil)
        #expect(await mac.ask.learned.kind(for: "greenleaf since halloween")?.id == "spendOn")
        #expect(await Self.same(phone, mac))
    }

    /// Turned on again, a device's Ask values are new to sync, not new edits: what the other device changed or deleted
    /// meanwhile wins, so nothing it deleted comes back to it.
    @Test func whatTheOtherDeviceDeletedWhileTheSwitchWasOffStaysDeleted() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (c2, m2) = Self.conversation(2, at: 10)
        var start = Self.store([(c1, m1), (c2, m2)])
        start.learned.learn("greenleaf since halloween", kind: QuestionKind.named("spendOn")!, at: Self.at(2))
        let (phone, mac) = try await Self.paired(phone: start)

        await mac.setSwitch(false)
        _ = try await Self.send(mac, to: phone, at: Self.at(100))
        await phone.change { a in
            a.delete(c1, at: Self.at(150))
            a.learned = LearnedWordings()
            a.update(Self.id(202), in: c2) { m in m.line = "A bit less than last month." }
        }
        try await Self.exchange(phone, mac, at: Self.at(200))
        // The Mac, off, still has everything.
        #expect(await mac.ask.live(c1) != nil)

        await mac.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(300))
        #expect(await phone.ask.live(c1) == nil)
        #expect(await mac.ask.live(c1) == nil)
        #expect(await phone.ask.learned.isEmpty)
        #expect(await mac.ask.learned.isEmpty)
        #expect(await mac.ask.live(c2)?.messages[1].line == "A bit less than last month.")
        #expect(await Self.same(phone, mac))
    }

    /// The switch turned off and on again with no sync in between (a burst of changes, a bank refresh holding the
    /// send): what was deleted and forgotten here meanwhile still doesn't reach the other device, and comes back.
    @Test func deletesMadeWhileOffStayHereEvenWithNoSyncBeforeItsOnAgain() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (c2, m2) = Self.conversation(2, at: 10)
        var start = Self.store([(c1, m1), (c2, m2)])
        start.learned.learn("greenleaf since halloween", kind: QuestionKind.named("spendOn")!, at: Self.at(2))
        start.learned.reject("coffee last month", kind: QuestionKind.named("spendTotal")!, at: Self.at(3))
        let (phone, mac) = try await Self.paired(phone: start)

        await mac.setSwitch(false)
        await mac.change { a in
            a.delete(c1, at: Self.at(100))
            a.learned = LearnedWordings()
        }
        await mac.setSwitch(true)

        // The Mac looks first: nothing of Ask goes, not even a deletion.
        let first = try await Self.send(mac, to: phone, at: Self.at(200))
        #expect(Self.askKeys(first).isEmpty)
        try await Self.exchange(mac, phone, at: Self.at(300))
        #expect(await phone.ask.live(c1)?.messages.count == 2)
        #expect(await phone.ask.learned.kind(for: "greenleaf since halloween")?.id == "spendOn")
        #expect(await phone.ask.learned.rejectedKinds("coffee last month") == ["spendTotal"])
        // And the iPhone's copies come back to the Mac.
        #expect(await mac.ask.live(c1)?.messages.count == 2)
        #expect(await mac.ask.learned.kind(for: "greenleaf since halloween")?.id == "spendOn")
        #expect(await Self.same(phone, mac))
    }

    /// Conversations both devices have held since the first sync carry baseline stamps on both. Deleted on the device
    /// whose switch is off, they stay on the other device, and once the switch is on again they come back here: the
    /// returning device's stamps lose every tie, whichever device made the conversations and whichever switch went off.
    @Test func offOnTheIPhoneItsDeletesOfConversationsFromBeforeTheFirstSyncStayThere() async throws {
        try await Self.deletesWhileOffOfConversationsFromTheFirstSync(madeOnPhone: true, phoneOff: true)
    }

    @Test func offOnTheMacItsDeletesOfConversationsFromBeforeTheFirstSyncStayThere() async throws {
        try await Self.deletesWhileOffOfConversationsFromTheFirstSync(madeOnPhone: false, phoneOff: false)
    }

    @Test func offOnTheIPhoneItsDeletesOfTheMacsConversationsFromBeforeTheFirstSyncStayThere() async throws {
        try await Self.deletesWhileOffOfConversationsFromTheFirstSync(madeOnPhone: false, phoneOff: true)
    }

    /// Eight conversations, so a tie settled by hash would lose some of them.
    static func deletesWhileOffOfConversationsFromTheFirstSync(madeOnPhone: Bool, phoneOff: Bool) async throws {
        var list: [(UUID, [AskChatMessage])] = []
        for n in 1...8 { list.append(conversation(n, at: Double(n) * 10)) }
        let ids = list.map(\.0)
        let (phone, mac): (AskSyncDevice, AskSyncDevice)
        if madeOnPhone { (phone, mac) = try await paired(phone: store(list)) } else { (phone, mac) = try await paired(mac: store(list)) }
        let (off, other) = phoneOff ? (phone, mac) : (mac, phone)

        await off.setSwitch(false)
        _ = try await send(off, to: other, at: at(100))
        await off.change { a in for c in ids { a.delete(c, at: Self.at(150)) } }
        try await exchange(phone, mac, at: at(200))
        for c in ids { #expect(await other.ask.live(c) != nil) }

        await off.setSwitch(true)
        try await exchange(phone, mac, at: at(300))
        for c in ids {
            #expect(await other.ask.live(c)?.messages.count == 2)
            #expect(await off.ask.live(c)?.messages.count == 2)
        }
        #expect(await same(phone, mac))
    }

    /// What Settings' Delete all conversations and Forget learned wordings promise (`AskSyncSwitch.carriesDeletes`):
    /// turned on again, a delete here reaches the other device only once sync has read Ask here again. Until then it
    /// counts as made while off, so the dialogs say it stays here and the other device's copy comes back.
    @Test func deletesReachTheOtherDeviceOnlyOnceSyncHasReadAskAgain() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (c2, m2) = Self.conversation(2, at: 10)
        let (c3, m3) = Self.conversation(3, at: 20)
        let (phone, mac) = try await Self.paired(phone: Self.store([(c1, m1), (c2, m2), (c3, m3)]))
        #expect(await mac.carriesDeletes())

        await mac.setSwitch(false)
        #expect(!(await mac.carriesDeletes()))
        await mac.setSwitch(true)
        #expect(!(await mac.carriesDeletes()))
        await mac.change { a in a.delete(c1, at: Self.at(50)) }

        // The look that lets go of the time it was off doesn't read Ask.
        _ = try await Self.send(mac, to: phone, at: Self.at(100))
        #expect(!(await mac.carriesDeletes()))
        await mac.change { a in a.delete(c2, at: Self.at(150)) }

        // The next one does: from then on a delete here reaches the iPhone.
        _ = try await Self.send(mac, to: phone, at: Self.at(200))
        #expect(await mac.carriesDeletes())
        await mac.change { a in a.delete(c3, at: Self.at(250)) }
        try await Self.exchange(mac, phone, at: Self.at(300))
        #expect(await phone.ask.live(c1)?.messages.count == 2)
        #expect(await phone.ask.live(c2)?.messages.count == 2)
        #expect(await phone.ask.live(c3) == nil)
        #expect(await mac.ask.live(c1)?.messages.count == 2)
        #expect(await mac.ask.live(c2)?.messages.count == 2)
        #expect(await mac.ask.live(c3) == nil)
        #expect(await Self.same(phone, mac))
    }

    /// Conversations made while the switch was off go once it's on, with this device's return stamps. Off again and
    /// deleted, they still stay on the other device: a later return loses to an earlier one's stamps too.
    @Test func aConversationMadeWhileOffThenDeletedWhileOffAgainStaysOnTheOtherDevice() async throws {
        let (phone, mac) = try await Self.paired()
        await phone.setSwitch(false)
        _ = try await Self.send(phone, to: mac, at: Self.at(100))
        var ids: [UUID] = []
        for n in 1...8 {
            let (c, ms) = Self.conversation(n, at: 110 + Double(n))
            ids.append(c)
            await phone.change { a in for m in ms { a.append(m, to: c) } }
        }
        await phone.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(200))
        for c in ids { #expect(await mac.ask.live(c) != nil) }

        await phone.setSwitch(false)
        _ = try await Self.send(phone, to: mac, at: Self.at(300))
        await phone.change { a in for c in ids { a.delete(c, at: Self.at(350)) } }
        await phone.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(400))
        for c in ids {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c)?.messages.count == 2)
        }
        #expect(await Self.same(phone, mac))
    }

    /// Sync starts over (turned off and on) after the look that let go of the time the switch was off, before one that
    /// reads Ask: the next look is a first sync, and still a return, so what was deleted here meanwhile stays here and
    /// comes back from the Mac.
    @Test func aStartOverBeforeAskIsReadAgainKeepsDeletesMadeWhileOffHere() async throws {
        var list: [(UUID, [AskChatMessage])] = []
        for n in 1...8 { list.append(Self.conversation(n, at: Double(n) * 10)) }
        let ids = list.map(\.0)
        let (phone, mac) = try await Self.paired(mac: Self.store(list))
        await phone.setSwitch(false)
        _ = try await Self.send(phone, to: mac, at: Self.at(100))
        await phone.change { a in for c in ids { a.delete(c, at: Self.at(150)) } }
        await phone.startOver()
        await phone.setSwitch(true)
        #expect(!(await phone.carriesDeletes()))
        try await Self.exchange(phone, mac, at: Self.at(300))
        for c in ids {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c)?.messages.count == 2)
        }
        #expect(await Self.same(phone, mac))
    }

    // MARK: Size

    @Test func aConversationAgingOutOnOneDeviceIsNotDeletedOnTheOther() async throws {
        let (old, mOld) = Self.conversation(1, at: 0)
        let (phone, mac) = try await Self.paired(phone: Self.store([(old, mOld)]))
        #expect(await mac.ask.live(old) != nil)

        // 91 days on, by the iPhone's clock: the conversation is outside its window. The Mac's clock is a day behind.
        let later = Self.at(91 * Self.day)
        await phone.setClock(later)
        await mac.setClock(Self.at(89.5 * Self.day))
        let fromPhone = try await Self.send(phone, to: mac, at: later)
        #expect(!Self.askKeys(fromPhone).contains { $0.key.contains(old.uuidString) })
        #expect(!(await phone.state.stamps.stamps.contains { $0.value.deleted }))
        #expect(await mac.ask.live(old)?.messages.count == 2)

        // The Mac still sends it; the iPhone keeps its copy as it was.
        _ = try await Self.send(mac, to: phone, at: later.addingTimeInterval(10))
        #expect(await phone.ask.live(old)?.messages.count == 2)

        // Both past 90 days: each keeps its copy, and nothing about it travels.
        await mac.setClock(later)
        try await Self.exchange(phone, mac, at: later.addingTimeInterval(20))
        #expect(await phone.ask.live(old) != nil)
        #expect(await mac.ask.live(old) != nil)

        // Picked up again on the iPhone: it syncs again, its earlier messages with it.
        await phone.change { $0.append(Self.person(9, "and in November?", at: 91 * Self.day + 30), to: old) }
        try await Self.exchange(phone, mac, at: later.addingTimeInterval(60))
        #expect(await mac.ask.live(old)?.messages.count == 3)
    }

    /// Conversations both devices hold from more than 90 days ago are kept back on both: no stamp anywhere. Deleted on
    /// the iPhone while its switch is off, their tombstones travel once it's on, with return stamps, and those never
    /// take the place of a copy the Mac holds: the Mac keeps all eight. They stay deleted on the iPhone (the Mac doesn't
    /// send what it keeps back) until the Mac picks one up again. A conversation made on the iPhone while off is new to
    /// the Mac, so it still goes.
    @Test func deletesWhileOffOfConversationsOlderThan90DaysStayOnTheOtherDevice() async throws {
        var list: [(UUID, [AskChatMessage])] = []
        for n in 1...8 { list.append(Self.conversation(n, at: Double(n) * 10)) }
        let ids = list.map(\.0)
        let (phone, mac) = try await Self.paired(phone: Self.store(list))
        let later = Self.at(100 * Self.day)
        await phone.setClock(later)
        await mac.setClock(later)
        try await Self.exchange(phone, mac, at: later)

        await phone.setSwitch(false)
        _ = try await Self.send(phone, to: mac, at: later.addingTimeInterval(100))
        let (c9, m9) = Self.conversation(9, at: 100 * Self.day + 160)
        await phone.change { a in
            for c in ids { a.delete(c, at: later.addingTimeInterval(150)) }
            for m in m9 { a.append(m, to: c9) }
        }
        try await Self.exchange(phone, mac, at: later.addingTimeInterval(200))
        await phone.setSwitch(true)
        try await Self.exchange(phone, mac, at: later.addingTimeInterval(300))
        for c in ids {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c) == nil)
        }
        #expect(await mac.ask.live(c9)?.messages.count == 2)
        #expect(await phone.ask.live(c9)?.messages.count == 2)

        // Picked up again on the Mac: it syncs again, and comes back to the iPhone with its earlier messages.
        await mac.change { $0.append(Self.person(7, "and in November?", at: 100 * Self.day + 400), to: ids[0]) }
        try await Self.exchange(mac, phone, at: later.addingTimeInterval(500))
        #expect(await phone.ask.live(ids[0])?.messages.count == 3)
    }

    /// The same with the newest 100 instead of the 90 days: a conversation beyond both devices' newest 100, deleted on
    /// the iPhone while off, stays on the Mac.
    @Test func aDeleteWhileOffOfAConversationBeyondTheHundredStaysOnTheOtherDevice() async throws {
        let (first, mFirst) = Self.conversation(1, at: 10)
        let (phone, mac) = try await Self.paired(phone: Self.store([(first, mFirst)]))
        await phone.change { a in
            for n in 2...101 {
                let (c, ms) = Self.conversation(n, at: Double(n) * 10)
                for m in ms { a.append(m, to: c) }
            }
        }
        await phone.setClock(Self.at(5_000))
        await mac.setClock(Self.at(5_000))
        try await Self.exchange(phone, mac, at: Self.at(5_000))
        #expect(await mac.ask.all.count == 101)

        await phone.setSwitch(false)
        _ = try await Self.send(phone, to: mac, at: Self.at(5_100))
        await phone.change { a in a.delete(first, at: Self.at(5_150)) }
        await phone.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(5_300))
        #expect(await mac.ask.live(first)?.messages.count == 2)
    }

    /// A return stamp never takes the place of a value held here, stamped or kept back, but still fills a key never
    /// seen here. Any other stamp meeting a kept-back copy is taken as before (a real delete reaches it).
    @Test func aReturnStampTakesNoValueHeldHereButFillsAKeyNeverSeen() {
        let back = SyncStamp(editedAt: DeviceSyncApply.returnDate(Self.at(100)), deviceID: "phone-1", valueHash: "b")
        let real = SyncStamp(editedAt: Self.at(100), deviceID: "phone-1", deleted: true, valueHash: "")
        let base = SyncStamp(editedAt: SyncStamp.baselineDate, deviceID: "mac-1", valueHash: "a")
        let w = { (local: SyncStamp?, localHash: String?, remote: SyncStamp, remoteHash: String?) in
            DeviceSyncMerge.winner(local: local, localHash: localHash, localTombstone: nil,
                                   remote: remote, remoteHash: remoteHash, remoteTombstone: nil, phoneDeviceID: "phone-1")
        }
        #expect(w(nil, "a", back, "b") == .local)
        #expect(w(nil, nil, back, "b") == .remote)
        #expect(w(base, "a", back, "b") == .local)
        #expect(w(nil, "a", real, nil) == .remote)
    }

    /// Two return stamps: an Ask conversation kept beats its tombstone, whichever return is dated later. Otherwise
    /// (both kept, both tombstones, or not a conversation's own key) the dates decide, and any stamp that isn't a return
    /// is decided as before, whatever the values hold.
    @Test func whenTwoReturnStampsMeetAConversationKeptBeatsItsTombstone() {
        let earlier = SyncStamp(editedAt: DeviceSyncApply.returnDate(Self.at(300)), deviceID: "mac-1", valueHash: "m")
        let later = SyncStamp(editedAt: DeviceSyncApply.returnDate(Self.at(200)), deviceID: "phone-1", valueHash: "p")
        let real = SyncStamp(editedAt: Self.at(250), deviceID: "phone-1", valueHash: "p")
        let base = SyncStamp(editedAt: SyncStamp.baselineDate, deviceID: "phone-1", valueHash: "p")
        let w = { (local: SyncStamp, localTombstone: Bool?, remote: SyncStamp, remoteTombstone: Bool?) in
            DeviceSyncMerge.winner(local: local, localHash: local.valueHash, localTombstone: localTombstone,
                                   remote: remote, remoteHash: remote.valueHash, remoteTombstone: remoteTombstone,
                                   phoneDeviceID: "phone-1")
        }
        // Kept here, the tombstone's return dated later: kept. And the same pair seen from the other side.
        #expect(w(earlier, false, later, true) == .local)
        #expect(w(later, true, earlier, false) == .remote)
        // Kept here dated later: kept, as by date.
        #expect(w(later, false, earlier, true) == .local)
        // Both kept, both tombstones, or not a conversation's own key: the later return wins.
        #expect(w(earlier, false, later, false) == .remote)
        #expect(w(earlier, true, later, true) == .remote)
        #expect(w(earlier, nil, later, nil) == .remote)
        // A real or baseline tombstone beats a conversation kept with a return stamp, as before.
        #expect(w(earlier, false, real, true) == .remote)
        #expect(w(earlier, false, base, true) == .remote)
    }

    /// The set-up of `deletesWhileOffOfConversationsOlderThan90DaysStayOnTheOtherDevice`, less the new conversation:
    /// eight conversations both devices hold from more than 90 days ago (kept back on both), deleted on the iPhone while
    /// its switch is off, then on again. The Mac keeps all eight; the iPhone's tombstones carry return stamps.
    static func keptBackOnTheMacDeletedWhileOffOnTheIPhone() async throws
        -> (phone: AskSyncDevice, mac: AskSyncDevice, ids: [UUID], later: Date) {
        var list: [(UUID, [AskChatMessage])] = []
        for n in 1...8 { list.append(conversation(n, at: Double(n) * 10)) }
        let ids = list.map(\.0)
        let (phone, mac) = try await paired(phone: store(list))
        let later = at(100 * day)
        await phone.setClock(later)
        await mac.setClock(later)
        try await exchange(phone, mac, at: later)
        await phone.setSwitch(false)
        _ = try await send(phone, to: mac, at: later.addingTimeInterval(100))
        await phone.change { a in for c in ids { a.delete(c, at: later.addingTimeInterval(150)) } }
        try await exchange(phone, mac, at: later.addingTimeInterval(200))
        await phone.setSwitch(true)
        try await exchange(phone, mac, at: later.addingTimeInterval(300))
        for c in ids { #expect(await mac.ask.live(c)?.messages.count == 2) }
        return (phone, mac, ids, later)
    }

    /// The iPhone still holds each tombstone with a return stamp, and the Mac holds no stamp for it.
    static func tombstonesStillYield(_ phone: AskSyncDevice, _ mac: AskSyncDevice, _ ids: [UUID]) async {
        for c in ids {
            let key = DeviceSyncExtrasCodec.askConversationPrefix + c.uuidString
            #expect(await phone.state.stamps.stamps[key].map { $0.editedAt < SyncStamp.baselineDate } == true)
            #expect(await mac.state.stamps.stamps[key] == nil)
        }
    }

    /// After an exchange, neither device has anything new for the other: each one's next bundle holds only stamps the
    /// other already sent or received (`DeviceSyncPeerView.needsSend`), so nothing goes back and forth.
    static func settles(_ a: AskSyncDevice, _ b: AskSyncDevice, at now: Date) async throws {
        let fromA = try await send(a, to: b, at: now)
        let fromB = try await send(b, to: a, at: now.addingTimeInterval(2))
        var viewA = DeviceSyncPeerView(), viewB = DeviceSyncPeerView()
        viewA.sent(fromA)
        viewA.received(fromB)
        viewB.sent(fromB)
        viewB.received(fromA)
        let nextA = try await a.prepare(now: now.addingTimeInterval(4))
        let nextB = try await b.prepare(now: now.addingTimeInterval(6))
        #expect(!viewA.needsSend(nextA))
        #expect(!viewB.needsSend(nextB))
    }

    /// Days after the return, sync starts over on the iPhone (turned off and on, or a rescan). Its tombstones are still
    /// dated as returns, so the Mac still keeps all eight and the two settle. A reply on the Mac still brings one back.
    @Test func aStartOverOnTheIPhoneAfterItsReturnKeepsWhatTheMacKeepsBack() async throws {
        let (phone, mac, ids, later) = try await Self.keptBackOnTheMacDeletedWhileOffOnTheIPhone()
        let then = later.addingTimeInterval(5 * Self.day)
        await phone.setClock(then)
        await mac.setClock(then)
        await phone.startOver()
        try await Self.exchange(phone, mac, at: then)
        for c in ids {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c) == nil)
        }
        await Self.tombstonesStillYield(phone, mac, ids)
        try await Self.settles(phone, mac, at: then.addingTimeInterval(100))

        await mac.change { $0.append(Self.person(7, "and in November?", at: 105 * Self.day + 400), to: ids[0]) }
        try await Self.exchange(mac, phone, at: then.addingTimeInterval(500))
        #expect(await phone.ask.live(ids[0])?.messages.count == 3)
        #expect(await mac.ask.live(ids[1])?.messages.count == 2)
        #expect(await phone.ask.live(ids[1]) == nil)
    }

    /// The same with the Mac starting over: the iPhone starts over with it, and its tombstones still yield.
    @Test func aStartOverOnTheMacAfterTheIPhonesReturnKeepsWhatTheMacKeepsBack() async throws {
        let (phone, mac, ids, later) = try await Self.keptBackOnTheMacDeletedWhileOffOnTheIPhone()
        let then = later.addingTimeInterval(5 * Self.day)
        await phone.setClock(then)
        await mac.setClock(then)
        await mac.startOver()
        try await Self.exchange(mac, phone, at: then)
        for c in ids {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c) == nil)
        }
        await Self.tombstonesStillYield(phone, mac, ids)
        try await Self.settles(mac, phone, at: then.addingTimeInterval(100))

        // A start-over on each side in turn changes nothing either.
        await phone.startOver()
        try await Self.exchange(phone, mac, at: then.addingTimeInterval(200))
        await mac.startOver()
        try await Self.exchange(mac, phone, at: then.addingTimeInterval(300))
        for c in ids { #expect(await mac.ask.live(c)?.messages.count == 2) }
        await Self.tombstonesStillYield(phone, mac, ids)
    }

    /// Both devices hold the same stamp for every key of these conversations (their own key and their messages'), so
    /// the merge settled on one value for each.
    static func sameStamps(_ a: AskSyncDevice, _ b: AskSyncDevice, for ids: [UUID]) async {
        let x = await a.state.stamps.stamps, y = await b.state.stamps.stamps
        for c in ids {
            let conversation = DeviceSyncExtrasCodec.askConversationPrefix + c.uuidString
            let messages = DeviceSyncExtrasCodec.askMessagePrefix + c.uuidString + "/"
            for key in Set(x.keys).union(y.keys) where key == conversation || key.hasPrefix(messages) {
                #expect(x[key] == y[key])
            }
        }
    }

    /// After the iPhone's return the Mac keeps all eight. Then the Mac's switch goes off, it replies in one, and comes
    /// back: two return stamps meet there, the iPhone's tombstone and the Mac's conversation, and the conversation wins.
    /// The Mac keeps it with the reply and the iPhone gets it back; the other seven stay as they were.
    @Test func aReplyWhileOffOnTheMacKeepsAConversationTheIPhoneDeletedWhileOff() async throws {
        let (phone, mac, ids, later) = try await Self.keptBackOnTheMacDeletedWhileOffOnTheIPhone()
        let then = later.addingTimeInterval(5 * Self.day)
        await phone.setClock(then)
        await mac.setClock(then)
        await mac.setSwitch(false)
        _ = try await Self.send(mac, to: phone, at: then)
        await mac.change { $0.append(Self.person(7, "and in November?", at: 105 * Self.day + 400), to: ids[0]) }
        await mac.setSwitch(true)
        try await Self.exchange(mac, phone, at: then.addingTimeInterval(500))
        #expect(await mac.ask.live(ids[0])?.messages.count == 3)
        #expect(await phone.ask.live(ids[0])?.messages.count == 3)
        for c in ids.dropFirst() {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c) == nil)
        }
        await Self.tombstonesStillYield(phone, mac, Array(ids.dropFirst()))
        await Self.sameStamps(phone, mac, for: [ids[0]])
        try await Self.settles(mac, phone, at: then.addingTimeInterval(1_000))
    }

    /// A conversation beyond the newest 100 on both devices, deleted on the iPhone while off: the Mac keeps it. Later the
    /// Mac, off, deletes its newest, which moves the old one into its 100, and comes back: the old one's return stamp
    /// there meets the iPhone's tombstone, and the conversation wins. Nothing is lost, and the newest comes back too.
    @Test func aConversationMovingIntoTheMacsHundredWhileOffIsntLostToTheIPhonesDelete() async throws {
        var list: [(UUID, [AskChatMessage])] = []
        for n in 1...101 { list.append(Self.conversation(n, at: Double(n) * 10)) }
        let ids = list.map(\.0)
        let oldest = ids[0], newest = ids[100]
        let (phone, mac) = try await Self.paired(phone: Self.store(list), mac: Self.store(list))
        await phone.setSwitch(false)
        _ = try await Self.send(phone, to: mac, at: Self.at(2_000))
        await phone.change { $0.delete(oldest, at: Self.at(2_100)) }
        await phone.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(2_200))
        #expect(await mac.ask.live(oldest)?.messages.count == 2)
        #expect(await phone.ask.live(oldest) == nil)

        await mac.setSwitch(false)
        _ = try await Self.send(mac, to: phone, at: Self.at(3_000))
        await mac.change { $0.delete(newest, at: Self.at(3_100)) }
        await mac.setSwitch(true)
        try await Self.exchange(mac, phone, at: Self.at(3_200))
        for c in [oldest, newest] {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c)?.messages.count == 2)
        }
        #expect(await Self.same(phone, mac))
        await Self.sameStamps(phone, mac, for: ids)
        try await Self.settles(mac, phone, at: Self.at(4_000))
    }

    /// Both switches off at once: the iPhone deletes eight conversations and comes back first, then the Mac. For each,
    /// two return stamps meet and the conversation beats its tombstone: the Mac keeps all eight and the iPhone gets them
    /// back, as when only the iPhone's switch was off.
    @Test func withBothSwitchesOffAtOnceDeletesMadeWhileOffStillComeBack() async throws {
        var list: [(UUID, [AskChatMessage])] = []
        for n in 1...8 { list.append(Self.conversation(n, at: Double(n) * 10)) }
        let ids = list.map(\.0)
        let (phone, mac) = try await Self.paired(phone: Self.store(list))
        await mac.setSwitch(false)
        await phone.setSwitch(false)
        try await Self.exchange(phone, mac, at: Self.at(100))
        await phone.change { a in for c in ids { a.delete(c, at: Self.at(150)) } }
        await phone.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(200))
        await mac.setSwitch(true)
        try await Self.exchange(phone, mac, at: Self.at(300))
        for c in ids {
            #expect(await mac.ask.live(c)?.messages.count == 2)
            #expect(await phone.ask.live(c)?.messages.count == 2)
        }
        #expect(await Self.same(phone, mac))
        await Self.sameStamps(phone, mac, for: ids)
        try await Self.settles(phone, mac, at: Self.at(400))
    }

    /// A start-over keeps Ask's stamps dated as returns, and only those, for the next look: there a value still as it
    /// was is dated as a return again, while one changed or gone meanwhile isn't. A second start-over before that look
    /// keeps them too. Once a real edit replaces one, a later start-over doesn't keep it.
    @Test func aStartOverKeepsReturnStampsOnlyForAskValuesStillAsTheyWere() {
        let a = Data("a".utf8), b = Data("b".utf8), b2 = Data("b2".utf8), d = Data("d".utf8), p = Data("p".utf8)
        let returned = DeviceSyncApply.returnDate(Self.at(100))
        let kept = "ask/conv/A", changed = "ask/conv/B", gone = "ask/conv/C", real = "ask/conv/D", other = "placelist/x"
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        state.firstSyncAt = Self.at(60)
        state.stamps.stamps = [
            kept: SyncStamp(editedAt: returned, deviceID: "phone-1", valueHash: EditKeys.hash(a)),
            changed: SyncStamp(editedAt: returned, deviceID: "phone-1", valueHash: EditKeys.hash(b)),
            gone: SyncStamp(editedAt: returned, deviceID: "phone-1", valueHash: EditKeys.hash(d)),
            real: SyncStamp(editedAt: Self.at(100), deviceID: "mac-1", valueHash: EditKeys.hash(d)),
            other: SyncStamp(editedAt: returned, deviceID: "phone-1", valueHash: EditKeys.hash(p)),
        ]
        let payload = BackupPayload(exportedAt: Self.t0)

        var s = state.startingOver().startingOver()
        #expect(s.stamps.stamps.isEmpty)
        #expect(s.firstSyncAt == nil)
        DeviceSyncApply.observe(&s, payload: payload, extras: [kept: a, changed: b2, real: d, other: p], now: Self.at(200))
        #expect(s.stamps.stamps[kept] == state.stamps.stamps[kept])
        #expect(s.stamps.stamps[changed]?.isBaseline == true)
        #expect(s.stamps.stamps[gone] == nil)
        #expect(s.stamps.stamps[real]?.isBaseline == true)
        #expect(s.stamps.stamps[other]?.isBaseline == true)

        // Edited here: a real stamp replaces the return stamp, and the next start-over keeps nothing of it.
        s.firstSyncAt = Self.at(250)
        DeviceSyncApply.observe(&s, payload: payload, extras: [kept: b, changed: b2, real: d, other: p], now: Self.at(300))
        #expect(s.stamps.stamps[kept]?.editedAt == Self.at(300))
        var again = s.startingOver()
        DeviceSyncApply.observe(&again, payload: payload, extras: [kept: b, changed: b2, real: d, other: p],
                                now: Self.at(400))
        #expect(again.stamps.stamps[kept]?.isBaseline == true)
    }

    @Test func onlyTheNewestHundredConversationsTravel() async throws {
        var many: [(UUID, [AskChatMessage])] = []
        for n in 1...101 { many.append(Self.conversation(n, at: Double(n) * 10)) }
        let phone = AskSyncDevice(id: "phone-1", role: .phone, ask: Self.store(many))
        let sent = try await phone.prepare(now: Self.at(5_000))
        let conversationKeys = Self.askKeys(sent).filter { $0.key.hasPrefix(DeviceSyncExtrasCodec.askConversationPrefix) }
        #expect(conversationKeys.count == 100)
        // The oldest is the one left out.
        #expect(!conversationKeys.contains { $0.key.hasSuffix(Self.id(900_001).uuidString) })
    }

    /// A deleted conversation's tombstone always travels, however old: a delete reaches a device that syncs more than
    /// 90 days later, whether the conversation was inside the window when it was deleted or already outside it.
    @Test func aDeleteReachesADeviceThatSyncsMoreThan90DaysLater() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (c2, m2) = Self.conversation(2, at: 10)
        let (phone, mac) = try await Self.paired(phone: Self.store([(c1, m1), (c2, m2)]))

        // Deleted while recent; the iPhone's bundle never reaches the Mac (closed, or not opened).
        await phone.change { $0.delete(c1, at: Self.at(100)) }
        _ = try await phone.prepare(now: Self.at(200))
        // Deleted once already outside the window.
        await phone.setClock(Self.at(91 * Self.day))
        await phone.change { $0.delete(c2, at: Self.at(91 * Self.day)) }
        _ = try await phone.prepare(now: Self.at(91 * Self.day))

        let later = Self.at(182 * Self.day)
        await phone.setClock(later)
        await mac.setClock(later)
        try await Self.exchange(phone, mac, at: later)
        for c in [c1, c2] {
            #expect(await mac.ask.live(c) == nil)
            #expect(await mac.ask.all.first { $0.id == c }?.deleted == true)
            #expect(await phone.ask.live(c) == nil)
        }
    }

    /// A device whose switch was off for more than 90 days, and that carried on in a conversation the other device
    /// deleted meanwhile, can't bring it back when it's turned on.
    @Test func aDeviceOffForMoreThan90DaysCantBringADeletedConversationBack() async throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (phone, mac) = try await Self.paired(phone: Self.store([(c1, m1)]))
        await mac.setSwitch(false)
        _ = try await Self.send(mac, to: phone, at: Self.at(50))
        await phone.change { $0.delete(c1, at: Self.at(100)) }
        try await Self.exchange(phone, mac, at: Self.at(200))
        #expect(await mac.ask.live(c1) != nil)

        let back = Self.at(120 * Self.day)
        await mac.change { $0.append(Self.person(11, "and in November?", at: 119 * Self.day), to: c1) }
        await phone.setClock(back)
        await mac.setClock(back)
        await mac.setSwitch(true)
        try await Self.exchange(phone, mac, at: back)
        #expect(await phone.ask.live(c1) == nil)
        #expect(await mac.ask.live(c1) == nil)
        #expect(await Self.same(phone, mac))
    }

    /// Tombstones go however old, and the 100 counts only conversations not deleted. The recent tombstone is the
    /// newest conversation of all, so a 100 that counted it would leave out the second-oldest live one too.
    @Test func tombstonesTravelAndArentCountedInTheHundred() async throws {
        var many: [(UUID, [AskChatMessage])] = []
        for n in 1...101 { many.append(Self.conversation(n, at: Double(n) * 10)) }
        var a = Self.store(many)
        let (old, mOld) = Self.conversation(200, at: -100 * Self.day)
        let (recent, mRecent) = Self.conversation(201, at: 1)
        for m in mOld { a.append(m, to: old) }
        for m in mRecent { a.append(m, to: recent) }
        a.delete(old, at: Self.at(-95 * Self.day))
        a.delete(recent, at: Self.at(2_000))

        let back = DeviceSyncExtrasCodec.askKeptBack(a, now: Self.at(5_000))
        #expect(!back.contains { $0.contains(old.uuidString) || $0.contains(recent.uuidString) })
        let phone = AskSyncDevice(id: "phone-1", role: .phone, ask: a)
        await phone.setClock(Self.at(5_000))
        let sent = try await phone.prepare(now: Self.at(5_000))
        let conversationKeys = Self.askKeys(sent).filter { $0.key.hasPrefix(DeviceSyncExtrasCodec.askConversationPrefix) }
        #expect(conversationKeys.count == 102)
        #expect(conversationKeys.contains { $0.key.hasSuffix(old.uuidString) })
        #expect(conversationKeys.contains { $0.key.hasSuffix(recent.uuidString) })
        #expect(!conversationKeys.contains { $0.key.hasSuffix(Self.id(900_001).uuidString) })
        #expect(conversationKeys.contains { $0.key.hasSuffix(Self.id(900_002).uuidString) })
    }

    // MARK: The codec

    @Test func theAskCodecGivesBackTheBytesItMade() throws {
        let (c1, m1) = Self.conversation(1, at: 0)
        var a = Self.store([(c1, m1)])
        a.update(Self.id(102), in: c1) { $0.line = "Friendly." }
        a.learned.learn("greenleaf since halloween", kind: QuestionKind.named("spendOn")!, at: Self.at(2))
        a.learned.reject("coffee last month", kind: QuestionKind.named("spendTotal")!, at: Self.at(3))
        let (c2, m2) = Self.conversation(2, at: 10)
        for m in m2 { a.append(m, to: c2) }
        a.delete(c2, at: Self.at(20))

        let encoded = DeviceSyncExtrasCodec.encode(.init(ask: a))
        #expect(encoded.keys.allSatisfy(EditKeys.isAllowedExtra))
        let decoded = DeviceSyncExtrasCodec.decode(encoded)
        #expect(DeviceSyncExtrasCodec.encode(decoded) == encoded)
        #expect(decoded.ask.live(c1) == a.live(c1))
        #expect(decoded.ask.learned == a.learned)
        // The tombstone travels as one key with no words in it.
        let tomb = try #require(encoded[DeviceSyncExtrasCodec.askConversationPrefix + c2.uuidString])
        #expect(!String(decoding: tomb, as: UTF8.self).contains("spend"))
        #expect(!encoded.keys.contains { $0.contains(c2.uuidString) && $0.hasPrefix(DeviceSyncExtrasCodec.askMessagePrefix) })
    }

    @Test func theAskCodecLeavesOutWhatItCantRead() {
        let (c1, m1) = Self.conversation(1, at: 0)
        var extras = DeviceSyncExtrasCodec.encode(.init(ask: Self.store([(c1, m1)])))
        let good = extras
        // A message filed under another id, words not as a lookup would find them, broken JSON, unknown kinds of key.
        extras[DeviceSyncExtrasCodec.askMessagePrefix + c1.uuidString + "/" + Self.id(5).uuidString] =
            extras[DeviceSyncExtrasCodec.askMessagePrefix + c1.uuidString + "/" + Self.id(101).uuidString]
        extras[DeviceSyncExtrasCodec.askWordingPrefix + "My Coffee!"] = Data(#"{"kindID":"spendOn","learned":0,"uses":1}"#.utf8)
        extras[DeviceSyncExtrasCodec.askWordingPrefix + "broken"] = Data("{".utf8)
        extras[DeviceSyncExtrasCodec.askRejectedPrefix + "spendOn"] = Data("0".utf8)
        extras[DeviceSyncExtrasCodec.askPrefix + "other/thing"] = Data("1".utf8)
        let decoded = DeviceSyncExtrasCodec.decode(extras).ask
        #expect(decoded.learned.isEmpty)
        #expect(DeviceSyncExtrasCodec.encode(.init(ask: decoded)) == good)
    }

    /// The app's write after a merge: what the merge settled goes in, and what was said here after the read stays.
    @Test func applyingKeepsWhatWasSaidAfterTheRead() throws {
        let (cid, first) = Self.conversation(1, at: 0)
        let local = Self.store([(cid, first)])
        let collected = DeviceSyncExtrasCodec.encode(.init(ask: local))
        // The other device added a message and learned a wording; the merge settled on that.
        var theirs = local
        theirs.append(Self.person(11, "and in November?", at: 100), to: cid)
        theirs.learned.learn("my coffee", kind: try #require(QuestionKind.named("spendOn")), at: Self.at(100))
        let merged = DeviceSyncExtrasCodec.encode(.init(ask: theirs))
        // Meanwhile, a reply landed here, and the friendly line on the first answer.
        var now = local
        now.append(Self.answer(12, "$310.", at: 101), to: cid)
        now.update(Self.id(102), in: cid) { $0.line = "Friendly." }

        let out = DeviceSyncExtrasCodec.askApplied(merged, collected: collected, to: now)
        let messages = try #require(out.live(cid)?.messages)
        #expect(messages.map(\.id) == [Self.id(101), Self.id(102), Self.id(11), Self.id(12)])
        #expect(messages[1].line == "Friendly.")
        #expect(out.learned.kind(for: "my coffee")?.id == "spendOn")
        // Nothing collected (no read yet): what's here now is what was read.
        #expect(DeviceSyncExtrasCodec.askApplied(merged, collected: nil, to: local).live(cid)?.messages.count == 3)
    }

    /// Undo first sync's copy, or a restore's values, are added to what's here: nothing said since is lost, and nothing
    /// here is taken for deleted.
    @Test func puttingBackAddsToWhatsHere() {
        let (c1, m1) = Self.conversation(1, at: 0)
        let (c2, m2) = Self.conversation(2, at: 10)
        let copy = DeviceSyncExtrasCodec.encode(.init(ask: Self.store([(c1, m1)])))
        let out = DeviceSyncExtrasCodec.askPutBack(copy, to: Self.store([(c2, m2)]))
        #expect(out.live(c1) != nil)
        #expect(out.live(c2) != nil)
    }

    @Test func oldSavedAskFilesWithoutSyncFieldsStillDecode() throws {
        // A file from before any field was added: no turn, choices, flag, deleted, title, learned or uses.
        let old = """
        {"all":[{"id":"\(Self.id(1).uuidString)","created":0,"updated":5,
          "messages":[{"id":"\(Self.id(2).uuidString)","from":"person","at":0,"text":"how much did I spend"},
                      {"id":"\(Self.id(3).uuidString)","from":"app","at":5,"text":"$1,240."}]}],
         "learned":{"entries":{"my coffee":{"kindID":"spendOn","learned":1}}}}
        """
        let a = try JSONDecoder().decode(AskConversations.self, from: Data(old.utf8))
        #expect(a.all.count == 1)
        #expect(a.learned.entries["my coffee"]?.uses == 1)
        // It goes to sync and comes back the same.
        let encoded = DeviceSyncExtrasCodec.encode(.init(ask: a))
        let back = DeviceSyncExtrasCodec.decode(encoded).ask
        #expect(back.live(Self.id(1))?.messages.map(\.text) == ["how much did I spend", "$1,240."])
        #expect(back.learned == a.learned)
        #expect(DeviceSyncExtrasCodec.encode(.init(ask: back)) == encoded)
    }
}

// MARK: - A device with an Ask store

/// One device: an empty bank store, its Ask store, its own switch and clock, and sync's files in memory.
actor AskSyncDevice {
    let deviceID: String
    private(set) var ask: AskConversations
    private(set) var state: DeviceSyncState
    /// The switch as the app keeps it (`AskChatStore.syncSwitch`): turning it off is remembered until sync lets go.
    private var sw = AskSyncSwitch()
    private var clock = DeviceSyncAskTests.t0
    private var store = BackupPayload(exportedAt: DeviceSyncAskTests.t0)
    private var saves: UInt64 = 0
    private var undo: UndoCopy?
    private var journal: DeviceSyncJournal?
    /// The Ask values the last read handed over, as the app keeps them for its write.
    private var collected: [String: Data]?

    init(id: String, role: DeviceRole, ask: AskConversations) {
        deviceID = id
        self.ask = ask
        state = DeviceSyncState(deviceID: id, role: role)
    }

    func change(_ edit: (inout AskConversations) -> Void) { edit(&ask) }
    func setSwitch(_ on: Bool) { sw.set(on) }
    func setClock(_ now: Date) { clock = now }
    /// Sync turned off and on here: fresh records, as the app makes them.
    func startOver() { state = state.startingOver() }
    /// What this device's Settings would say a delete made now reaches.
    func carriesDeletes() -> Bool { sw.carriesDeletes(after: state) }

    /// As the app: once the bundle's state is saved, sync may let go of a time the switch was off.
    func prepare(now: Date) async throws -> DeviceSyncBundle {
        let prepared = try await DeviceSyncApply.prepare(state, io: io, now: now)
        state = prepared.state
        _ = sw.letGo(after: state)
        return prepared.bundle
    }

    func merge(_ bundle: DeviceSyncBundle, now: Date) async throws {
        for _ in 0..<3 {
            if case .merged(let merged) = try await DeviceSyncApply.mergeAndApply(bundle, state: state, io: io, now: now) {
                _ = sw.letGo(after: merged.state)
                return
            }
        }
        Issue.record("the merge kept retrying")
    }

    private func readExtras() -> SyncExtras {
        guard sw.readsAsk else { return SyncExtras([:], unknownFolders: [DeviceSyncExtrasCodec.askPrefix]) }
        let values = DeviceSyncExtrasCodec.encode(.init(ask: ask))
        collected = values
        return SyncExtras(values, keptBack: DeviceSyncExtrasCodec.askKeptBack(ask, now: clock))
    }

    private func writeExtras(_ e: SyncExtras) {
        guard sw.on, !e.unknownFolders.contains(DeviceSyncExtrasCodec.askPrefix) else { return }
        ask = DeviceSyncExtrasCodec.askApplied(e.values, collected: collected, to: ask)
    }

    private func writeStore(_ p: BackupPayload, _ mark: UInt64) -> Bool {
        guard mark == saves else { return false }
        store = p
        saves += 1
        return true
    }

    private func saveState(_ s: DeviceSyncState) { state = s }
    private func saveUndo(_ c: UndoCopy) { undo = c }
    private func deleteUndo() { undo = nil }
    private func saveJournal(_ j: DeviceSyncJournal) { journal = j }
    private func deleteJournal() { journal = nil }
    private func exportStore() -> (BackupPayload, UInt64) { (store, saves) }

    nonisolated var io: DeviceSyncIO {
        DeviceSyncIO(
            exportStore: { await self.exportStore() },
            writeStore: { await self.writeStore($0, $1) },
            readExtras: { await self.readExtras() },
            writeExtras: { await self.writeExtras($0) },
            saveState: { await self.saveState($0) },
            undoExists: { await self.undo != nil },
            loadUndo: { await self.undo },
            saveUndo: { await self.saveUndo($0) },
            deleteUndo: { await self.deleteUndo() },
            readJournal: { await self.journal },
            saveJournal: { await self.saveJournal($0) },
            deleteJournal: { await self.deleteJournal() })
    }
}
