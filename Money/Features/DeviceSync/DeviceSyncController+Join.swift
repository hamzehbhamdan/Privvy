import Foundation
import MoneyCore
import Network
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Joining (design §4), in either sync mode, over its own direct connection: one device shows a code
/// (`showJoinCode`), the other scans it (`scanned`). Whichever may lead is the main: it asks "Add '<name>'?"
/// (`pendingAdd`, `answerAdd`) and saves the group with the new member before it answers. The code and its secret live
/// only in memory, in the offer, and go once it's spent or runs out.
extension DeviceSyncController {
    /// How the main said no to a join. The guest hears only "cancelled" and says "Your … didn't add this …"; the main
    /// says its own reason instead.
    enum AddRefused: Equatable {
        /// Without asking, or again just before the welcome (`SyncGroupRules.addRefusal`): what to do first.
        case refused(line: String)
        /// The person chose Cancel, or the ask ended unanswered: no line.
        case declined
    }

    /// This device's monotonic clock: the one an offer judges its expiry by, never the wall clock.
    nonisolated static func uptime() -> Duration {
        .nanoseconds(clock_gettime_nsec_np(CLOCK_MONOTONIC))
    }

    // MARK: Showing a code

    /// Shows a code for the other device to scan (the Mac, or a device without a camera): a new offer, its listener
    /// on Bonjour, and a countdown. A code shown before is taken down first.
    func showJoinCode() async {
        endJoin()
        joinProblem = nil
        addRefused = nil
        guard let k = prepareJoin() else { return }
        let offer = JoinOffer(deviceID: k.identity.deviceID, now: Date(), uptime: Self.uptime())
        let token = UUID()
        let listener = JoinListener(offer: offer, side: joinSide(k), uptime: { Self.uptime() }, onResult: { [weak self] result in
            Task { @MainActor in await self?.joinEnded(result, token: token) }
        })
        joinOffer = offer
        joinListener = listener
        joinToken = token
        tickJoinCode()
        joinTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.tickJoinCode()
            }
        }
        do {
            _ = try await listener.start(advertise: true)
        } catch {
            // A start that threw never reports: nothing waits for it.
            guard joinToken == token else { return }
            endJoin()
            joinProblem = Self.sentence(for: error, during: .pairing)
        }
    }

    /// The countdown: the code while it can be scanned; nil once it's taken or ran out. Taken (gone with time left),
    /// it waits for the main until the join ends, past the code's expiry if need be: that session runs to its end.
    private func tickJoinCode() {
        guard let offer = joinOffer else { return }
        let left = offer.secondsLeft(uptime: Self.uptime())
        let shown = offer.code.map { (text: $0.text, secondsLeft: left) }
        if shown?.text != joinCode?.text || shown?.secondsLeft != joinCode?.secondsLeft { joinCode = shown }
        if shown == nil, left > 0, !joinWaiting { joinWaiting = true }
    }

    /// Takes down the code shown, its listener and countdown, and an "Add?" still asked. Nothing it ends reports.
    func endJoin() {
        joinToken = nil
        joinTicker?.cancel()
        joinTicker = nil
        let listener = joinListener
        joinListener = nil
        joinOffer = nil
        joinCode = nil
        joinWaiting = false
        listener?.stop()
        answerAdd(false)
    }

    /// How a shown code's join ended (its listener reports once).
    private func joinEnded(_ result: Result<JoinResult, Error>, token: UUID) async {
        guard joinToken == token else { return }
        keepAnsweringUsed()
        endJoin()
        switch result {
        case .success(let joined):
            // The device on the other end: the one it added, or the main that added this one.
            let other: SyncDeviceID? = switch joined {
            case .added(let m): m.deviceID
            case .joined(let g): g.mainID
            }
            await joinSucceeded(joined, other: other, showed: true)
        case .failure(let error):
            if error is CancellationError { return }
            // No one scanned it in time: the code's place says so ("Code expired · Show a new code").
            if case DeviceSyncError.codeExpired = error {
                joinProblem = DeviceSyncWording.Keys.codeExpired
            } else {
                joinProblem = failureLine(error)
            }
            let code = Self.code(error)
            log.notice("join ended, code \(code, privacy: .public)")
        }
    }

    /// The code shown was spent and its join ended (added, declined or failed): its listener keeps answering anyone
    /// else who scans it with "already used" (`refused(.used)`, nothing else), until the code's expiry, when it stops
    /// itself (`JoinListener`). So a second scanner hears what design §4 says, not "wasn't found". A code never spent
    /// (the sheet closed first, or it expired) stops at once with `endJoin`, as before.
    private func keepAnsweringUsed() {
        let now = Self.uptime()
        spentJoins.removeAll { $0.offer.secondsLeft(uptime: now) <= 0 }
        guard let listener = joinListener, let offer = joinOffer, offer.code == nil,
              offer.secondsLeft(uptime: now) > 0 else { return }
        spentJoins.append((listener, offer))
        joinListener = nil
    }

    /// Sync turned off: the code shown and every spent code's listener stop, and the join's line goes.
    func stopJoins() {
        endJoin()
        stopSpentJoins()
        joinProblem = nil
    }

    /// Stops every spent code's listener now (sync turned off).
    func stopSpentJoins() {
        let spent = spentJoins
        spentJoins = []
        for join in spent { join.listener.stop() }
    }

    // MARK: Scanning a code

    /// The text a camera read, or that was pasted (trimmed of whitespace and newlines first): joins the device showing
    /// it, over its Bonjour service, in either sync mode. Replaces `pair(qrString:)`.
    func scanned(_ text: String) async {
        guard !scanning else { return }
        joinProblem = nil
        let code: JoinCode
        do {
            code = try JoinCode.parse(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            joinProblem = Self.sentence(for: error, during: .pairing)
            return
        }
        guard let k = prepareJoin() else { return }
        addRefused = nil
        scanning = true
        defer { scanning = false }
        let result: JoinResult
        do {
            result = try await JoinClient.run(code: code, endpoint: NearbyTLS.endpoint(serviceName: code.serviceName),
                                              side: joinSide(k))
        } catch {
            joinProblem = failureLine(error)
            let failureCode = Self.code(error)
            log.notice("join failed, code \(failureCode, privacy: .public)")
            return
        }
        await joinSucceeded(result, other: code.deviceID, showed: false)
    }

    // MARK: Both sides

    /// The line for a join that ended with `error`. On the main that said no (`.cancelled`, as the guest also ends),
    /// its own reason, or nil after the person's Cancel: never the guest's "Your … didn't add this …".
    private func failureLine(_ error: Error) -> String? {
        if case DeviceSyncError.cancelled = error, let refused = addRefused {
            switch refused {
            case .refused(let line): return line
            case .declined: return nil
            }
        }
        return Self.sentence(for: error, during: .pairing)
    }

    /// Before a join (`DeviceSyncCoordinator.prepareJoin`): sync on, a readable keyring with this device's identity,
    /// and, on a device that may lead, its group (made now if it has none). Nil, with the reason on `joinProblem`, if
    /// it can't go ahead.
    private func prepareJoin() -> SyncKeyring? {
        do {
            return try core.prepareJoin()
        } catch let block as DeviceSyncCoordinator.JoinBlock {
            switch block {
            case .demo: joinProblem = ControllerError.demo.errorDescription
            case .syncOff: joinProblem = ControllerError.syncOff.errorDescription
            case .notReady: joinProblem = ControllerError.notReady.errorDescription
            }
            return nil
        } catch {
            failed(error, in: .join)
            joinProblem = Self.sentence(for: error, during: .pairing)
            return nil
        }
    }

    /// This device's part (`DeviceSyncCoordinator.joinSide`), with the person's "Add?" on the main.
    private func joinSide(_ k: SyncKeyring) -> JoinSide {
        core.joinSide(k, confirm: { [weak self] m in await self?.askToAdd(m) ?? false })
    }

    /// The main, asked to add `m`. Refused without asking (`SyncGroupRules.addRefusal`): a member's device ID with
    /// another key, the same device under another entry (another engine ID or role, or another member's engine ID:
    /// after a restore, the old iPhone shares the new one's), and a full group (the device that stopped syncing is
    /// removed first). The same device scanning again, with its own key, is asked (`adding` replaces it). The ask ends
    /// with Cancel if the join's task is cancelled (the other device is gone). Each no is kept on `addRefused`.
    private func askToAdd(_ m: SyncMember) async -> Bool {
        switch core.checkAdd(m) {
        case .noGroup:
            addRefused = .refused(line: DeviceSyncWording.fallback)
            return false
        case .refused(let refusal):
            addWasRefused(refusal, joining: m)
            return false
        case .ask:
            break
        }
        // No, unless the person says Add.
        addRefused = .declined
        let ask = UUID()
        let yes = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                guard !Task.isCancelled else { return c.resume(returning: false) }
                answerAdd(false)
                addAnswer = c
                addAsk = ask
                pendingAdd = m
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.addAsk == ask else { return }
                self?.answerAdd(false)
            }
        }
        if yes { addRefused = nil }
        return yes
    }

    /// The main says no without asking, or again just before the welcome: its line says what to do first. The log
    /// carries only the refusal's code.
    func addWasRefused(_ refusal: SyncGroupRules.AddRefusal, joining m: SyncMember) {
        addRefused = .refused(line: DeviceSyncWording.addRefusal(refusal, joining: m.role))
        let code = refusal.rawValue
        log.notice("join refused, code \(code, privacy: .public)")
    }

    /// The person's answer to "Add '<name>'?". Also ends an ask nobody answers any more.
    func answerAdd(_ yes: Bool) {
        let answer = addAnswer
        addAnswer = nil
        addAsk = nil
        pendingAdd = nil
        answer?.resume(returning: yes)
    }

    /// After a join went through, on either side: the group first (`DeviceSyncCoordinator.keepJoinedGroup`), then,
    /// with the gate held, the problem goes, the retries start over, and `DeviceSyncCoordinator.settleJoin` (the notice
    /// goes; the shower lets go of a binding to another device; the scanner starts its records over if the shower is
    /// another device than the one it synced with, and makes what came from any other device its own).
    private func joinSucceeded(_ result: JoinResult, other otherID: SyncDeviceID?, showed: Bool) async {
        // Sync went off while it ran: Off took the keys, and nothing of the join is kept.
        guard isOn else { return }
        let k: SyncKeyring
        do {
            k = try core.keepJoinedGroup(result)
        } catch {
            failed(error, in: .join)
            joinProblem = Self.sentence(for: error, during: .pairing)
            return
        }
        joinProblem = nil
        lastJoinedAt = Date()
        defer {
            refreshGroup()
            publish()
            cycles.request { $0.exchange = true; $0.userStarted = true }
        }
        guard await gate.enter() else { return }
        defer { gate.leave() }
        setProblem(nil)
        cycles.resetRetries()
        await core.settleJoin(k, other: otherID, showed: showed)
    }
}
