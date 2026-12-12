// Answers the `finances` command-line tool. Each request is decided on the main actor by CLIAccess (the access level,
// the CLI's own unlock, a Touch ID for each settings change) before the data is opened or read: a refused request never
// opens the store. Lock, access Off, or a settings change that ends the unlock, coming while an answer is worked out,
// stops that answer too (CLIAccess's generation). The numbers come from CLIQueries, over the same Insights the window
// shows. Logs only the op and an Int result, never what was asked or answered.
import Foundation
import MoneyCore
import os
import Synchronization

private let log = Logger(subsystem: "com.example.money", category: "cli")

struct CLIRequestHandler: CLIRequestHandling {
    let app: AppModel
    let lock: AppLock
    /// The chat each connection is having, and which connections used Ollama.
    private let sessions = CLIAskSessions()

    /// What the CLI shows, as it is.
    enum Message {
        /// The one refusal after which `finances`, with a person at the terminal, asks again allowing a prompt.
        static let locked = CLIError.lockedMessage
        static let accessOff = "Command-line access is off. Turn it on in Finances › Settings › General."
        static let busy = "A Touch ID prompt is already showing on your Mac."
        static let notConfirmed = "Touch ID wasn't confirmed."
        static let unavailable = "Finances couldn't open your data. Open the Finances window to see why."
        static let ollamaOff = "Ollama isn't set up in Finances › Settings › Intelligence."
        static let askFailed = "Finances couldn't answer that."
        static let lockedWhileAnswering = CLIError.lockedWhileAnsweringMessage
        /// A request the client stopped (Esc's cancel frame) or hung up on. After a hang-up nobody sees it.
        static let cancelled = CLIError.cancelledMessage
        /// Never seen: the transport reads a `cancel` itself and never hands it over.
        static let nothingToCancel = "Nothing to cancel."
    }

    /// Completes "Finances is trying to …" on the prompt for `finances unlock` and for a locked command.
    static let readReason = "let the command-line tool read your finances"

    /// How long a stopped question gets to stop before `Cancelled.` goes back anyway. Ask stops at its next step, so
    /// this is only reached by an engine call that doesn't heed the stop; Ask still stops once that call returns.
    static let stopGrace: Duration = .seconds(5)

    private enum Step: Sendable {
        /// The whole answer.
        case answer(CLIResponse)
        /// A data op that was let through, answered from this snapshot.
        case query(CLIContext)
    }

    func handle(_ request: CLIRequest, connection: CLIConnectionID, cancelled: CLICancellation) async -> CLIResponse {
        let response: CLIResponse
        switch await admit(request, connection: connection, cancelled: cancelled) {
        case .answer(let answer): response = answer
        // Off the main actor: the snapshot is all it reads.
        case .query(let context): response = Self.query(request, in: context)
        }
        let result = Int(response.error?.kind.exitCode ?? 0)
        log.info("op=\(request.op.rawValue, privacy: .public) result=\(result, privacy: .public)")
        return response
    }

    /// A connection's chat ends with it. If it used the person's Ollama model, it lets go of it (its own holder, not the
    /// Ask window's), so the model is unloaded on the app's normal schedule.
    func connectionClosed(_ id: CLIConnectionID) async {
        await sessions.close(id, ollama: app.ollama)
    }

    // MARK: Deciding

    /// Asks CLIAccess about this op first; only an op it lets through may open the data. Everything but the data ops is
    /// answered here.
    @MainActor
    private func admit(_ request: CLIRequest, connection: CLIConnectionID, cancelled: CLICancellation) async -> Step {
        // The client already hung up: nothing to answer.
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
        // Noted in the same main-actor turn as the decision that let it through: if Lock, access Off or a change that
        // ends the unlock comes before the answer is ready, the answer is refused.
        return await allowed(request, admittedAt: access.generation, connection: connection, cancelled: cancelled)
    }

    /// A Touch ID the CLI asked for was confirmed: starts the CLI's unlock, then decides `op` again straight away.
    /// Synchronous, so nothing runs between the two. The window unlocks too (one Touch ID, both clocks),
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

    /// An op CLIAccess let through, when its generation was `generation`. Only `status`, `ask` and the data ops open
    /// the data; `unlock`, `lock` and `settings` need nothing from it.
    @MainActor
    private func allowed(_ request: CLIRequest, admittedAt generation: UInt64, connection: CLIConnectionID,
                         cancelled: CLICancellation) async -> Step {
        let access = CLIAccess.shared
        switch request.op {
        case .unlock:
            // Under Off there's nothing to unlock: answers at once, with no prompt.
            if access.touchIDOff {
                return .answer(Self.success(request, .unlocked(CLIUnlocked(unlockedUntil: nil, touchIDOff: true))))
            }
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
            // Under Off it stops an answer being worked out, but later reads still need nothing.
            return .answer(Self.success(request, .locked(CLILocked(touchIDOff: access.touchIDOff ? true : nil))))
        case .status:
            if let refusal = await openData(for: request, admittedAt: generation, cancelled: cancelled) {
                return .answer(refusal)
            }
            return .answer(Self.success(request, .status(status())))
        case .settingsGet:
            return .answer(Self.success(request, .settings(Self.settings(access.settings))))
        case .ask:
            if let refusal = await openData(for: request, admittedAt: generation, cancelled: cancelled, rebuilding: true) {
                return .answer(refusal)
            }
            return .answer(await ask(request, admittedAt: generation, connection: connection, cancelled: cancelled))
        case .settingsSet:
            // Never let through: CLIAccess always sends it to `changeSetting`, for its own Touch ID.
            return .answer(Self.failure(request, .notAllowed, Message.notConfirmed))
        case .cancel:
            // Never handed over: the transport reads a cancel itself.
            return .answer(Self.failure(request, .usage, Message.nothingToCancel))
        case .summary, .accounts, .transactions, .spending, .budget, .bills, .networth, .cashflow, .investments:
            // Checked last just before the snapshot is taken, in the same main-actor turn: nothing can lock in between.
            if let refusal = await openData(for: request, admittedAt: generation, cancelled: cancelled, rebuilding: true) {
                return .answer(refusal)
            }
            // While the demo is on, `insights` is the demo's, and every answer says so. Its day is the day the numbers
            // were built for, as Ask's is, even while a sync holds off their rebuild.
            return .query(CLIContext(insights: app.insights, today: app.insights.today, demo: app.isDemo,
                                     lastSyncWithIPhone: app.deviceSync.lastSyncedAt))
        }
    }

    /// Opens the data (or waits for the window's load), only for an op CLIAccess already let through, so a refused
    /// request never opens the store. Nil once it's ready and the request may still be answered (`interrupted`).
    /// Nothing is decided again. `rebuilding`: numbers out of date (from before midnight) are rebuilt first, as when
    /// the window comes to the front, only for a request still let through, and it's checked again after.
    @MainActor
    private func openData(for request: CLIRequest, admittedAt generation: UInt64, cancelled: CLICancellation,
                          rebuilding: Bool = false) async -> CLIResponse? {
        await app.load()
        guard app.phase == .ready else { return Self.failure(request, .unavailable, Message.unavailable) }
        if let refusal = interrupted(request, admittedAt: generation, cancelled: cancelled) { return refusal }
        guard rebuilding else { return nil }
        await app.refreshIfOutOfDate()
        return interrupted(request, admittedAt: generation, cancelled: cancelled)
    }

    /// Nil while a request let through at `generation` may still be answered. Otherwise the refusal: the client hung
    /// up; access was turned off (exit 4, as at the door); or, for an op that needs the unlock, Lock or a change that
    /// ended the unlock came since (exit 3). `status` works while locked, so only access Off stops it.
    @MainActor
    private func interrupted(_ request: CLIRequest, admittedAt generation: UInt64,
                             cancelled: CLICancellation) -> CLIResponse? {
        if cancelled.isCancelled { return Self.failure(request, .other, Message.cancelled) }
        return revoked(request, admittedAt: generation)
    }

    /// `interrupted` without the client's part: nil unless access was turned off, or Lock or a change that ended the
    /// unlock came since `generation`.
    @MainActor
    private func revoked(_ request: CLIRequest, admittedAt generation: UInt64) -> CLIResponse? {
        let access = CLIAccess.shared
        if access.settings.access == .off { return Self.failure(request, .notAllowed, Message.accessOff) }
        if request.op.needsUnlock, access.generation != generation {
            return Self.failure(request, .locked, Message.lockedWhileAnswering)
        }
        return nil
    }

    /// `finances ask` and each turn of `finances chat`: the Mac's own Ask engine, over the same data as the window. A
    /// connection keeps one chat; its first question, or one with `newChat`, starts a new one. If the client stops it
    /// (Esc's cancel frame) or hangs up, Ask stops too, and this waits for that (up to `stopGrace`) before answering
    /// `Cancelled.`; an answer finished before the stop reached it goes back as usual. If Finances is locked meanwhile,
    /// the answer is refused before any file is made. Nothing here is logged but the op.
    @MainActor
    private func ask(_ request: CLIRequest, admittedAt generation: UInt64, connection: CLIConnectionID,
                     cancelled: CLICancellation) async -> CLIResponse {
        let args = request.args
        let question = (args.question ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return Self.failure(request, .usage, "`ask` needs a question.") }
        // A setup the person has to change in Finances, not Finances being unavailable: exit 1, so nothing retries.
        if args.engine == "ollama", !app.ollama.usable {
            return Self.failure(request, .other, Message.ollamaOff)
        }
        let ollama: OllamaRuntime? = args.engine == "apple" ? nil : app.ollama
        let model = sessions.model(for: connection, fresh: args.newChat == true)
        // Questions are kept in the chat history only if the person turned that on for the command line.
        let history = CLIAccess.shared.settings.saveQuestions ? app.askHistory : nil

        // The engine is asked in a task of its own, so a stop can cancel it, and the wait still ends if it won't stop.
        // Claimed before the task starts and given back when it ends, not when this wait does: a hang-up can't release
        // the model while the task is still about to use it.
        guard sessions.claims.began(connection) else { return Self.failure(request, .other, Message.cancelled) }
        if ollama?.usable == true { sessions.claims.usedEngine(connection) }
        let runtime = app.ollama
        // The numbers asked about, and whether they're the demo's, are taken once: a demo that starts or ends while the
        // engine works doesn't relabel the answer or change what its files hold.
        let insights = app.insights, version = app.insightsVersion, demo = app.isDemo, matcher = app.merchantMatcher
        let wait: AskWait = await withCheckedContinuation { continuation in
            let once = AskOnce(continuation)
            let task = Task { @MainActor in
                let answer = await model.ask(question, insights: insights, version: version,
                                             matcher: matcher, local: ollama?.asker(.cli), history: history)
                if sessions.claims.finished(connection) { runtime.release(.cli) }
                once.resume(.answered(answer))
            }
            // Stopped (Esc's cancel frame, or a hang-up): Ask stops at its next step, and this waits for it, up to
            // `stopGrace`, so it's no longer `thinking` (which turns the next question away) when `Cancelled.` goes
            // back. The wait suspends, never blocks: the main actor stays free for Ask to stop on.
            cancelled.onCancel {
                task.cancel()
                Task {
                    try? await Task.sleep(for: Self.stopGrace)
                    once.resume(.stopped)
                }
            }
        }
        // Stopped: `Cancelled.`, unless the answer was finished first. That one won the race and is in the chat, so it
        // goes back as usual. A question Ask stopped has no answer.
        guard case .answered(let answer) = wait, answer != nil || !cancelled.isCancelled else {
            return Self.failure(request, .other, Message.cancelled)
        }
        // Locked, or access turned off, while the engine worked: nothing more comes out, files included.
        if let refusal = revoked(request, admittedAt: generation) { return refusal }
        // Another question was still being worked out: there's no answer for this one.
        guard let answer else { return Self.failure(request, .other, Message.askFailed) }
        // Nothing could answer: "couldn't answer" is a failure, not an answer. Finances' help text is an answer, "help".
        guard var out = CLIAnswer(question: question, answer: answer, demo: demo) else {
            return Self.failure(request, .other, answer.text)
        }
        if args.wantFiles == true, !answer.exports.isEmpty {
            let exports = answer.exports
            out.files = await Task.detached { Self.files(for: exports, insights: insights, demo: demo) }.value
            // The main actor was free while the files were made: a Lock in that time stops them too.
            if let refusal = revoked(request, admittedAt: generation) { return refusal }
        }
        return Self.success(request, .answer(out))
    }

    /// The CSV of each export, made with the app's export code: one file per table. Excel is saved as CSV here; the
    /// tool says so. The tool, not the app, writes them.
    private static func files(for exports: [AskExport], insights: Insights, demo: Bool) -> [CLIExportFile] {
        let data = DataExport(insights: insights)
        var out: [CLIExportFile] = []
        for export in exports {
            var request = export.request
            request.format = .csv
            let tables = data.tables(request)
            let base = data.fileName(request, demo: demo)
            for table in tables {
                let name: String
                if tables.count == 1 {
                    name = base
                } else {
                    // A zip of tables is several files: "<name> – <table>.csv".
                    let stem = base.hasSuffix(".zip") ? String(base.dropLast(4)) : base
                    name = "\(stem) – \(table.name).csv"
                }
                out.append(CLIExportFile(title: export.title, filename: name, csv: CLIAnswer.csv(for: table)))
            }
        }
        return out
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
            syncMode: app.deviceSync.mode.cliCode, lastSyncWithIPhone: app.deviceSync.lastSyncedAt.map(Self.iso),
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
            case .cancel:
                // Never handed over at all: the transport reads a cancel itself.
                return failure(request, .usage, Message.nothingToCancel)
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

/// Resumes a continuation once, from whichever of the engine finishing or a stop's `stopGrace` running out comes first.
private final class AskOnce: Sendable {
    private let continuation: Mutex<CheckedContinuation<AskWait, Never>?>

    init(_ continuation: CheckedContinuation<AskWait, Never>) { self.continuation = Mutex(continuation) }

    func resume(_ wait: AskWait) {
        let taken = continuation.withLock { c -> CheckedContinuation<AskWait, Never>? in
            defer { c = nil }
            return c
        }
        taken?.resume(returning: wait)
    }
}

/// How the wait for an answer ended: the engine's answer (nil when another question was still being worked out, or
/// when Ask stopped), or the client stopped it or hung up and Ask didn't stop within `stopGrace`.
private enum AskWait: Sendable {
    case answered(AskAnswer?)
    case stopped
}

/// One Ask chat per connection, dropped when the connection closes.
@MainActor
private final class CLIAskSessions {
    private var models: [CLIConnectionID: AskEngine] = [:]
    /// Which connections hold the person's Ollama model, and when it may be let go.
    var claims = CLIEngineClaims<CLIConnectionID>()

    func model(for id: CLIConnectionID, fresh: Bool) -> AskEngine {
        if !fresh, let model = models[id] { return model }
        let model = AskEngine(apple: AppleAskModel())
        models[id] = model
        return model
    }

    /// The last connection to use the person's model, once closed and with no ask still running, lets it go (on the
    /// CLI's own holder, never the Ask window's).
    func close(_ id: CLIConnectionID, ollama: OllamaRuntime) {
        models[id] = nil
        if claims.closed(id) { ollama.release(.cli) }
    }
}
