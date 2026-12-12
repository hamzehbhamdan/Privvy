// Bare `finances` at a terminal: the interactive session. It owns the terminal (raw mode, restored on every way out)
// and the engine. With no look saved and no `--look`, the chooser asks first, before any connection or Touch ID. Then
// it runs the look, and `/look` switches between Inline and Full screen in place: one engine, one conversation.
import Darwin
import Foundation
import MoneyCore

/// How a look ended.
enum SessionExit {
    case quit(Int32)
    case switchLook(CLILook)
}

/// The session's questions and answers, whichever look they were asked in, for the Full-screen Ask view. Kept in
/// memory only, for this run.
final class AskLog {
    enum Entry {
        /// What was typed, as typed.
        case echo(String)
        /// The app's answer or table, drawn at the pane's width when shown.
        case payload(CLIPayload)
        /// One of the session's own lines, already styled and safe (a note, a failure, `Stopped.`).
        case line(String)
        /// The tool's own text over several lines (`/help`).
        case text(String)
        case blank
    }

    private(set) var entries: [Entry] = []
    /// Moves on with every entry, so a view drawn from the log knows it's out of date.
    private(set) var version = 0

    func add(_ entry: Entry) {
        entries.append(entry)
        version += 1
    }
}

enum Interactive {
    /// The saved look: a one-word file in the CLI's group container.
    static var lookFile: URL {
        Launcher.groupContainer().appendingPathComponent(CLILookPreference.fileName)
    }

    /// The table commands a session runs.
    static let tableOps: Set<CLIOp> = [.summary, .accounts, .transactions, .spending, .budget, .bills, .networth,
                                       .cashflow, .investments]

    static func color(_ invocation: CLIInvocation) -> Bool {
        CLIFormat.wantsColor(output: .table, noColorFlag: invocation.noColor,
                             environment: ProcessInfo.processInfo.environment, stdoutIsTerminal: true)
    }

    static func run(_ invocation: CLIInvocation, terminal: Terminal) -> Never {
        terminal.enterRaw()
        // `--look` is for this run only; otherwise the saved look; with neither, the chooser, which saves it.
        var look: CLILook
        var chosenNow = false
        if let known = invocation.look ?? CLILookPreference.read(from: lookFile) {
            look = known
        } else {
            switch ChooserScreen(terminal: terminal, color: color(invocation)).run() {
            case .quit:
                terminal.leaveRaw()
                exit(0)
            case .chose(let chosen):
                look = chosen
                chosenNow = true
            }
        }

        let engine = SessionEngine(invocation: invocation, terminal: terminal)
        let log = AskLog()
        let inline = InlineSession(invocation: invocation, terminal: terminal, engine: engine, log: log)
        let full = FullScreenSession(invocation: invocation, terminal: terminal, engine: engine, log: log)
        // The chooser printed `✓ <look>. …` where Inline shows it; Full screen shows it again in its hint row.
        var announce = chosenNow && look == .full
        while true {
            let ended = look == .inline ? inline.run(announce: announce) : full.run(announce: announce)
            switch ended {
            case .quit(let code):
                engine.close()
                terminal.leaveRaw()
                exit(code)
            case .switchLook(let next):
                look = next
                announce = true
            }
        }
    }
}
