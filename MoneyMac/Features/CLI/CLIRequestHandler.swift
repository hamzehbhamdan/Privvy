// Answers the `finances` command-line tool. Each request is decided on the main actor by CLIAccess (the access level,
// the CLI's own unlock, a Touch ID for each settings change) before the data is opened or read: a refused request never
// opens the store. The numbers come from CLIQueries, over the same Insights the window shows. Logs only the op and an
// Int result, never what was asked or answered.
import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "cli")

struct CLIRequestHandler: CLIRequestHandling {
    let app: AppModel
    let lock: AppLock

    /// What the CLI shows, as it is.
    enum Message {
        static let locked = "Finances is locked. Run `finances unlock` and touch the sensor."
        static let accessOff = "Command-line access is off. Turn it on in Finances › Settings › General."
        static let busy = "A Touch ID prompt is already showing on your Mac."
        static let notConfirmed = "Touch ID wasn't confirmed."
        static let unavailable = "Finances couldn't open your data. Open the Finances window to see why."
        static let askNotYet = "Ask isn't available yet."
        /// Never seen: the client hung up before its answer.
        static let cancelled = "Cancelled."
    }

    /// Completes "Finances is trying to …" on the prompt for `finances unlock` and for a locked command.
    static let readReason = "let the command-line tool read your finances"

    private enum Step: Sendable {
        /// The whole answer.
        case answer(CLIResponse)
        /// A data op that was let through, answered from this snapshot.
        case query(CLIContext)
    }

    func handle(_ request: CLIRequest, connection: CLIConnectionID, cancelled: CLICancellation) async -> CLIResponse {
        let response: CLIResponse
        switch await admit(request, cancelled: cancelled) {
        case .answer(let answer): response = answer
        // Off the main actor: the snapshot is all it reads.
        case .query(let context): response = Self.query(request, in: context)
        }
        let result = Int(response.error?.kind.exitCode ?? 0)
        log.info("op=\(request.op.rawValue, privacy: .public) result=\(result, privacy: .public)")
        return response
    }

    /// Nothing is kept per connection yet.
    func connectionClosed(_ id: CLIConnectionID) async {}

    // MARK: Deciding

    /// Asks CLIAccess about this op first; only an op it lets through may open the data. Everything but the data ops is
    /// answered here.
    @MainActor
    private func admit(_ request: CLIRequest, cancelled: CLICancellation) async -> Step {
        // The client already hung up: nothing to answer, and nothing used up (a waiting "every command" grant stays for
        // the next command).
        guard !cancelled.isCancelled else { return .answer(Self.failure(request, .other, Message.cancelled)) }
        let access = CLIAccess.shared
        switch access.decide(request.op) {
        case .allow:
            break
        case .accessOff:
            return .answer(Self.failure(request, .notAllowed, Message.accessOff))
        case .needsElevation:
            return .answer(await changeSetting(request, cancelled: cancelled))
        case .locked:
            // Programs and agents can't touch the sensor, so they're told how to unlock at once. `interactive` only
            // lets a person at a terminal be asked here; it authorizes nothing by itself.
            guard request.interactive else { return .answer(Self.failure(request, .locked, Message.locked)) }
            switch await access.touchID.authenticate(reason: Self.readReason, cancellation: cancelled) {
            case .confirmed:
                switch recordTouchID(for: request.op) {
                case .allow: break
                case .accessOff: return .answer(Self.failure(request, .notAllowed, Message.accessOff))
                case .locked, .needsElevation: return .answer(Self.failure(request, .locked, Message.locked))
                }
            case .busy:
                return .answer(Self.failure(request, .busy, Message.busy))
            case .failed, .timedOut:
                return .answer(Self.failure(request, .locked, Message.notConfirmed))
            }
        }
        return await allowed(request, cancelled: cancelled)
    }

    /// A Touch ID the CLI asked for was confirmed: starts the CLI's unlock, then decides `op` again straight away.
    /// Synchronous, so nothing runs between the two: under "every command" the one grant this Touch ID made goes to
    /// this request, and no other connection can take it first. The window unlocks too (one Touch ID, both clocks),
    /// unless command-line access was turned off while the prompt was up.
    @MainActor
    private func recordTouchID(for op: CLIOp) -> CLIDecision {
        let access = CLIAccess.shared
        access.recordCLIUnlock()
        let decision = access.decide(op)
        if decision != .accessOff {
            lock.markUnlockedByCLI()
            MacLockMonitor.startAwayTimerIfInactive(lock: lock)
        }
        return decision
    }

    /// An op CLIAccess let through. Only `status` and the data ops open the data; `unlock`, `lock`, `settings` and
    /// `ask` (for now) need nothing from it.
    @MainActor
    private func allowed(_ request: CLIRequest, cancelled: CLICancellation) async -> Step {
        let access = CLIAccess.shared
        switch request.op {
        case .unlock:
            // Always asks, from a terminal or not, and even while unlocked, so the clock starts again.
            switch await access.touchID.authenticate(reason: Self.readReason, cancellation: cancelled) {
            case .confirmed:
                guard recordTouchID(for: .unlock) == .allow else {
                    return .answer(Self.failure(request, .notAllowed, Message.accessOff))
                }
                let until = access.unlockedUntil.map(Self.wallClock)
                return .answer(Self.success(request, .unlocked(CLIUnlocked(unlockedUntil: until))))
            case .busy:
                return .answer(Self.failure(request, .busy, Message.busy))
            case .failed, .timedOut:
                return .answer(Self.failure(request, .locked, Message.notConfirmed))
            }
        case .lock:
            access.lockNow()
            return .answer(Self.success(request, .locked(CLILocked())))
        case .status:
            if let refusal = await openData(for: request) { return .answer(refusal) }
            return .answer(Self.success(request, .status(status())))
        case .settingsGet:
            return .answer(Self.success(request, .settings(Self.settings(access.settings))))
        case .ask:
            return .answer(Self.failure(request, .other, Message.askNotYet))
        case .settingsSet:
            // Never let through: CLIAccess always sends it to `changeSetting`, for its own Touch ID.
            return .answer(Self.failure(request, .notAllowed, Message.notConfirmed))
        case .summary, .accounts, .transactions, .spending, .budget, .bills, .networth, .cashflow, .investments:
            if let refusal = await openData(for: request) { return .answer(refusal) }
            // While the demo is on, `insights` is the demo's, and every answer says so.
            return .query(CLIContext(insights: app.insights, today: app.today, demo: app.isDemo,
                                     lastSyncWithIPhone: app.deviceSync.lastSyncedAt))
        }
    }

    /// Opens the data (or waits for the window's load), only for an op CLIAccess already let through, so a refused
    /// request never opens the store. Nil once it's ready. Access turned off while it loaded still refuses; nothing is
    /// decided again, so no second "every command" grant is used.
    @MainActor
    private func openData(for request: CLIRequest) async -> CLIResponse? {
        await app.load()
        guard app.phase == .ready else { return Self.failure(request, .unavailable, Message.unavailable) }
        guard CLIAccess.shared.settings.access != .off else {
            return Self.failure(request, .notAllowed, Message.accessOff)
        }
        return nil
    }

    /// `finances settings set KEY VALUE`: its own Touch ID every time, naming the change. Approving it changes that one
    /// setting and grants nothing else: it never starts the CLI's unlock or unlocks the window.
    @MainActor
    private func changeSetting(_ request: CLIRequest, cancelled: CLICancellation) async -> CLIResponse {
        let change: CLISettingChange
        do throws(CLISettingParseError) {
            change = try CLISettingChange.parse(key: request.args.key ?? "", value: request.args.value ?? "")
        } catch {
            return Self.failure(request, .usage, Self.message(error))
        }
        let access = CLIAccess.shared
        let reason = change.reason(from: access.settings)
        switch await access.touchID.authenticate(reason: reason, cancellation: cancelled) {
        case .confirmed:
            // Command-line access was turned off while the prompt was up: nothing changes.
            guard access.decide(.settingsSet) == .needsElevation else {
                return Self.failure(request, .notAllowed, Message.accessOff)
            }
            access.apply(change)
            return Self.success(request, .settings(Self.settings(access.settings)))
        case .busy:
            return Self.failure(request, .busy, Message.busy)
        case .failed, .timedOut:
            return Self.failure(request, .notAllowed, Message.notConfirmed)
        }
    }

    // MARK: Answers

    @MainActor
    private func status() -> CLIStatus {
        let access = CLIAccess.shared
        let s = access.settings
        return CLIStatus(
            profile: AppProfile.isSyncTest ? "test" : "real", demo: app.isDemo, cliLocked: !access.isUnlocked,
            unlockedUntil: access.unlockedUntil.map(Self.wallClock), access: s.access.rawValue,
            unlockFor: s.unlockFor.rawValue, lockAfter: s.lockAfter.rawValue, saveQuestions: s.saveQuestions,
            syncMode: Self.syncMode(app.deviceSync.mode), lastSyncWithIPhone: app.deviceSync.lastSyncedAt.map(Self.iso),
            engine: app.ollama.engine.id)
    }

    /// The data ops, from a snapshot taken on the main actor.
    private static func query(_ request: CLIRequest, in c: CLIContext) -> CLIResponse {
        let args = request.args
        do throws(CLIQueryError) {
            let payload: CLIPayload
            switch request.op {
            case .summary: payload = .summary(CLIQueries.summary(c))
            case .accounts: payload = .accounts(CLIQueries.accounts(c, includeHidden: args.all == true))
            case .transactions: payload = .transactions(try CLIQueries.transactions(c, args: args))
            case .spending: payload = .spending(try CLIQueries.spending(c, args: args))
            case .budget: payload = .budget(try CLIQueries.budget(c, args: args))
            case .bills: payload = .bills(CLIQueries.bills(c))
            case .networth: payload = .networth(try CLIQueries.netWorth(c, args: args))
            case .cashflow: payload = .cashflow(try CLIQueries.cashFlow(c, args: args))
            case .investments: payload = .investments(try CLIQueries.investments(c, args: args))
            case .status, .unlock, .lock, .ask, .settingsGet, .settingsSet:
                // Never sent here: `allowed` answers these itself.
                return failure(request, .other, "Finances couldn't answer that.")
            }
            return success(request, payload)
        } catch {
            return failure(request, .usage, message(error, request: request))
        }
    }

    private static func success(_ request: CLIRequest, _ payload: CLIPayload) -> CLIResponse {
        CLIResponse(v: CLICodec.version, op: request.op, data: payload, error: nil)
    }

    private static func failure(_ request: CLIRequest, _ kind: CLIErrorKind, _ message: String) -> CLIResponse {
        CLIResponse(v: CLICodec.version, op: request.op, data: nil, error: CLIError(kind: kind, message: message))
    }

    private static func settings(_ s: CLISettingsModel) -> CLISettings {
        CLISettings(access: s.access.rawValue, unlockFor: s.unlockFor.rawValue, lockAfter: s.lockAfter.rawValue,
                    saveQuestions: s.saveQuestions)
    }

    private static func syncMode(_ mode: DeviceSyncMode) -> String {
        switch mode {
        case .off: "off"
        case .iCloud: "icloud"
        case .nearby: "nearby"
        }
    }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// The wall-clock time of an instant on the continuous clock, for showing only. Nothing decides by it.
    private static func wallClock(_ instant: ContinuousClock.Instant) -> String {
        let (seconds, attoseconds) = ContinuousClock.now.duration(to: instant).components
        return iso(Date.now.addingTimeInterval(Double(seconds) + Double(attoseconds) / 1e18))
    }

    // MARK: Messages

    /// The parser already checks the shape of every flag; these are what only the data can tell.
    private static func message(_ error: CLIQueryError, request: CLIRequest) -> String {
        switch error {
        case .badMonth(let s): "`--month` needs a real month as yyyy-MM, like 2026-11, not `\(s)`."
        case .badDate(let s): "`\(s)` isn't a day on the calendar. Use yyyy-MM-dd, like 2026-11-30."
        case .unknownCategory(let s): "No category is called `\(s)`."
        case .unknownAccount(let s): "No account is called `\(s)`."
        case .badRange(let s):
            switch request.op {
            case .spending: "`--by` must be category or merchant, not `\(s)`."
            case .networth, .investments: "`--history` must be one of 1m, 3m, 6m, 1y or all, not `\(s)`."
            case .cashflow: "`--months` needs a whole number from 1 to 240."
            default:
                request.args.month != nil ? "Use `--month`, or `--from` and `--to`, not both."
                    : "`--from` must be on or before `--to`."
            }
        }
    }

    private static func message(_ error: CLISettingParseError) -> String {
        switch error {
        case .unknownKey(let key):
            "`\(key)` isn't a setting. The settings are cli.unlock-for, app.lock-after, cli.save-questions and "
                + "cli.access."
        case .badValue(let key, let value):
            "`\(key)` must be \(choices(for: key)), not `\(value)`."
        case .cannotRaiseAccess:
            "The command-line tool can only turn its own access off. Turn it on in Finances › Settings › General."
        }
    }

    private static func choices(for key: String) -> String {
        let values: [String] = switch key {
        case "cli.unlock-for": CLIUnlockDuration.allCases.map(\.rawValue)
        case "app.lock-after": AppLockAfter.allCases.map(\.rawValue)
        case "cli.save-questions": ["on", "off"]
        default: ["off"]
        }
        guard let last = values.last, values.count > 1 else { return values.first ?? "" }
        let head = values.dropLast().joined(separator: ", ")
        return values.count > 2 ? "one of \(head) or \(last)" : "\(head) or \(last)"
    }
}
