// The `finances` command-line tool: a thin shell. It parses the arguments, finds the running Finances app's socket
// (starting the app hidden if needed), checks the app's code signature, sends one request, prints the answer and exits
// with the matching code. Everything it prints that came from the app goes through CLIFormat.
import Darwin
import Foundation
import MoneyCore

@main
enum FinancesCLI {
    /// Only a development build has `--test-profile`, as only a Debug app has the test profile.
    #if DEBUG
    static let hasTestProfile = true
    #else
    static let hasTestProfile = false
    #endif

    static let touchIDLine = "Waiting for Touch ID on your Mac…\n"

    /// Whether a person is at a terminal (stdin and stderr both are one): only then may the app show a Touch ID prompt
    /// for a command, and only then does the tool say it's waiting for one.
    static let atTerminal = isatty(0) != 0 && isatty(2) != 0

    /// `payload` as the invocation asked, with colour when the tables go to a terminal that wants it.
    static func render(_ payload: CLIPayload, _ invocation: CLIInvocation) -> String {
        let color = CLIFormat.wantsColor(output: invocation.output, noColorFlag: invocation.noColor,
                                         environment: ProcessInfo.processInfo.environment,
                                         stdoutIsTerminal: isatty(1) != 0)
        return CLIFormat.render(payload, as: invocation.output, color: color)
    }

    static func main() {
        // `finances tx | head` should end quietly; the socket itself already has SO_NOSIGPIPE.
        signal(SIGPIPE, SIG_IGN)

        let argv = Array(CommandLine.arguments.dropFirst())
        let invocation: CLIInvocation
        do { invocation = try CLIArgumentParser.parse(argv, testProfile: hasTestProfile) } catch {
            fail(.usage, "\(error.message) Try `finances help`.", json: CLIArgumentParser.wantsJSON(argv))
        }
        let json = invocation.output == .json

        // Bare `finances` with a person at a terminal opens the interactive session; anything else runs as before.
        if invocation.isBare, let terminal = Terminal.open() { Interactive.run(invocation, terminal: terminal) }

        switch invocation.command {
        case .help(let topic):
            finish(stdout: CLIHelp.text(topic: topic, testProfile: hasTestProfile))
        case .version:
            finish(stdout: CLIHelp.versionLine)
        case .install:
            Install.run(to: invocation.installTo)
        case .chat:
            Chat.run(invocation)
        default:
            break
        }
        guard let op = op(for: invocation.command) else { fail(.other, "That command isn't available.", json: json) }
        // A folder for `--save` that isn't there is found out before anything is asked, and never made.
        if op == .ask { SaveFiles.requireFolder(invocation.saveDir, json: json) }

        let connection = connect(invocation, mayLaunch: invocation.command != .lock)
        defer { connection.close() }

        let timeout: Duration = op == .ask ? .seconds(240)
            : (op == .unlock || op == .settingsSet || atTerminal ? .seconds(75) : .seconds(15))
        let response: CLIResponse
        do { response = try send(op, invocation.args, on: connection, timeout: timeout) } catch {
            let failure = transportFailure(error)
            fail(failure.kind, failure.message, json: json)
        }
        if let error = response.error { fail(error.kind, error.message, json: json) }
        guard let data = response.data else { fail(.other, "Finances sent an empty answer.", json: json) }
        if case .answer(let answer) = data {
            writeOut(render(.answer(SaveFiles.printable(answer, saving: invocation.saveDir != nil,
                                                        output: invocation.output)), invocation))
            let saved = invocation.saveDir.map { SaveFiles.save(answer, into: $0) } ?? true
            connection.close()
            exit(saved ? 0 : CLIErrorKind.other.exitCode)
        }
        finish(stdout: render(data, invocation))
    }

    /// Sends one request and returns the app's response. `settings set` always shows a Touch ID prompt, so the tool
    /// says it's waiting whenever stderr is a terminal. `unlock` does too, except under Off, where the app answers at
    /// once with no prompt: its wait text is left open (no newline) and erased if that answer comes. Any other
    /// command is sent first with no prompt allowed; only if the app says the command line is locked, and a person is
    /// at the terminal, does the tool say it's waiting and send it again, this time letting the app ask for Touch ID.
    /// A refusal changes nothing in the app, so the second send costs nothing more.
    static func send(_ op: CLIOp, _ args: CLIArgs, on connection: CLIClientConnection,
                     timeout: Duration) throws(CLITransportError) -> CLIResponse {
        if op == .unlock, isatty(2) != 0 {
            writeErr(String(touchIDLine.dropLast()))
            let response: CLIResponse
            do {
                response = try connection.exchange(CLIRequest(v: CLICodec.version, op: op, interactive: atTerminal,
                                                              args: args), timeout: timeout)
            } catch {
                writeErr("\n")
                throw error
            }
            if case .unlocked(let unlocked)? = response.data, unlocked.touchIDOff == true {
                writeErr("\r\u{1B}[2K")
            } else {
                writeErr("\n")
            }
            return response
        }
        if op == .unlock || op == .settingsSet {
            if isatty(2) != 0 { writeErr(touchIDLine) }
            return try connection.exchange(CLIRequest(v: CLICodec.version, op: op, interactive: atTerminal, args: args),
                                           timeout: timeout)
        }
        let quiet = try connection.exchange(CLIRequest(v: CLICodec.version, op: op, interactive: false, args: args),
                                            timeout: timeout)
        guard atTerminal, op.needsUnlock, quiet.error?.mayAskForTouchID == true else { return quiet }
        writeErr(touchIDLine)
        return try connection.exchange(CLIRequest(v: CLICodec.version, op: op, interactive: true, args: args),
                                       timeout: timeout)
    }

    /// Connects to the app (starting it hidden if the command may) and makes it prove who it is before anything is
    /// sent. Ends the program on any failure.
    static func connect(_ invocation: CLIInvocation, mayLaunch: Bool) -> CLIClientConnection {
        let json = invocation.output == .json
        // `lock` never starts the app: with it not running, the command line is already locked.
        switch attemptConnect(invocation, mayLaunch: mayLaunch) {
        case .connected(let connection, _):
            return connection
        case .notRunning:
            let payload = CLIPayload.locked(CLILocked())
            finish(stdout: json ? CLIFormat.render(payload, as: .json) : CLISessionText.alreadyLocked + "\n")
        case .failed(let error):
            fail(error.kind, error.message, json: json)
        }
    }

    /// `connect` without ending the program: the connection once the app proved who it is, `notRunning` when it isn't
    /// running and may not be started, or the failure to show.
    static func attemptConnect(_ invocation: CLIInvocation, mayLaunch: Bool) -> Launcher.Outcome {
        let connection: CLIClientConnection
        let fresh: Bool
        switch Launcher.connect(testProfile: invocation.testProfile, mayLaunch: mayLaunch) {
        case .connected(let c, let f): (connection, fresh) = (c, f)
        case .notRunning: return .notRunning
        case .failed(let error): return .failed(error)
        }
        let check = connection.checkServer(identifier: CLINames.appIdentifier)
        guard check.passed else {
            connection.close()
            if check.guestStatus == Launcher.codeChangedStatus || check.validityStatus == Launcher.codeChangedStatus {
                return .failed(CLIError(kind: .appUpdated, message: Launcher.updatedMessage))
            }
            return .failed(CLIError(kind: .unavailable, message: Launcher.unreachableMessage))
        }
        return .connected(connection, fresh: fresh)
    }

    /// What a failed exchange means to the person.
    static func transportFailure(_ error: CLITransportError) -> CLIError {
        switch error {
        case .codec(.unsupportedVersion):
            CLIError(kind: .appUpdated, message: Launcher.updatedMessage)
        case .codec, .peerRejected:
            CLIError(kind: .other, message: "Finances sent an answer that couldn't be read.")
        case .timedOut:
            CLIError(kind: .unavailable, message: "Finances didn't answer in time.")
        default:
            CLIError(kind: .unavailable, message: Launcher.unreachableMessage)
        }
    }

    /// The op a command sends, or nil for the commands the tool answers itself.
    static func op(for command: CLICommand) -> CLIOp? {
        switch command {
        case .summary: .summary
        case .accounts: .accounts
        case .tx: .transactions
        case .spending: .spending
        case .budget: .budget
        case .bills: .bills
        case .networth: .networth
        case .cashflow: .cashflow
        case .investments: .investments
        case .status: .status
        case .unlock: .unlock
        case .lock: .lock
        case .ask: .ask
        case .settings: .settingsGet
        case .settingsSet: .settingsSet
        case .chat, .install, .help, .version: nil
        }
    }
}

// MARK: - Output

/// Writes all of `text` to a descriptor with write(2): handles partial writes and EINTR, and stops silently on any
/// other error (EPIPE when the reader is gone). Returns false if it stopped early. Never raises.
@discardableResult
func writeAll(_ fd: Int32, _ text: String) -> Bool {
    let bytes = Array(text.utf8)
    var offset = 0
    while offset < bytes.count {
        let n = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if n < 0 {
            if errno == EINTR { continue }
            return false
        }
        offset += n
    }
    return true
}

func writeOut(_ text: String) { writeAll(STDOUT_FILENO, text) }
func writeErr(_ text: String) { writeAll(STDERR_FILENO, text) }

/// Prints the answer and exits 0.
func finish(stdout text: String) -> Never {
    writeOut(text)
    exit(0)
}

/// Prints an error (to stdout as JSON, else to stderr) and exits with its code.
func fail(_ kind: CLIErrorKind, _ message: String, json: Bool) -> Never {
    let text = CLIFormat.renderError(CLIError(kind: kind, message: message), json: json)
    if json { writeOut(text) } else { writeErr(text) }
    exit(kind.exitCode)
}
