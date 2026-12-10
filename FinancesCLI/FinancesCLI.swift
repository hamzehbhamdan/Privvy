// The `finances` command-line tool: a thin shell. It parses the arguments, finds the running Finances app's socket
// (starting the app hidden if needed), checks the app's code signature, sends one request, prints the answer and exits
// with the matching code. Everything it prints that came from the app goes through CLIFormat.
import Darwin
import Foundation
import MoneyCore

@main
enum FinancesCLI {
    static func main() {
        // `finances tx | head` should end quietly; the socket itself already has SO_NOSIGPIPE.
        signal(SIGPIPE, SIG_IGN)

        let invocation: CLIInvocation
        do { invocation = try CLIArgumentParser.parse(Array(CommandLine.arguments.dropFirst())) } catch {
            fail(.usage, "\(error.message) Try `finances help`.", json: false)
        }
        let json = invocation.output == .json

        switch invocation.command {
        case .help(let topic):
            finish(stdout: CLIHelp.text(topic: topic))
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

        // `lock` never starts the app: with it not running, the command line is already locked.
        let mayLaunch = invocation.command != .lock
        let connection: CLIClientConnection
        switch Launcher.connect(testProfile: invocation.testProfile, mayLaunch: mayLaunch) {
        case .connected(let c):
            connection = c
        case .notRunning:
            let payload = CLIPayload.locked(CLILocked())
            finish(stdout: json ? CLIFormat.render(payload, as: .json)
                                : "Finances isn't running, so it's already locked.\n")
        case .failed(let error):
            fail(error.kind, error.message, json: json)
        }
        defer { connection.close() }

        // The app must prove who it is before anything is sent.
        let check = connection.checkServer(identifier: CLINames.appIdentifier)
        guard check.passed else {
            if check.guestStatus == Launcher.codeChangedStatus || check.validityStatus == Launcher.codeChangedStatus {
                fail(.appUpdated, Launcher.updatedMessage, json: json)
            }
            fail(.unavailable, Launcher.unreachableMessage, json: json)
        }

        let interactive = isatty(0) != 0 && isatty(2) != 0
        let mayPrompt = op != .status && op != .lock
        if interactive, mayPrompt { writeErr("Waiting for Touch ID on your Mac…\n") }

        let timeout: Duration = op == .ask ? .seconds(240) : (op == .unlock || op == .settingsSet || interactive ? .seconds(75) : .seconds(15))
        let request = CLIRequest(v: CLICodec.version, op: op, interactive: interactive, args: invocation.args)
        let response: CLIResponse
        do { response = try connection.exchange(request, timeout: timeout) } catch {
            switch error {
            case .codec(.unsupportedVersion):
                fail(.appUpdated, Launcher.updatedMessage, json: json)
            case .codec, .peerRejected:
                fail(.other, "Finances sent an answer that couldn't be read.", json: json)
            default:
                fail(.unavailable, Launcher.unreachableMessage, json: json)
            }
        }
        if let error = response.error { fail(error.kind, error.message, json: json) }
        guard let data = response.data else { fail(.other, "Finances sent an empty answer.", json: json) }
        finish(stdout: CLIFormat.render(data, as: invocation.output))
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
private func writeAll(_ fd: Int32, _ text: String) -> Bool {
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
