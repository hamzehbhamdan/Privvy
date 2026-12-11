// Bare `finances` at a terminal: the interactive session. It owns the terminal (raw mode, restored on every way out)
// and the engine, and runs the chosen look. The chooser and the Full-screen look come in a later step; until then a
// missing look, a saved `full` or `--look full` opens Inline.
import Darwin
import Foundation
import MoneyCore

enum Interactive {
    /// The saved look: a one-word file in the CLI's group container.
    static var lookFile: URL {
        Launcher.groupContainer().appendingPathComponent(CLILookPreference.fileName)
    }

    static func run(_ invocation: CLIInvocation, terminal: Terminal) -> Never {
        // `--look` is for this run only; otherwise the saved look.
        var look = invocation.look ?? CLILookPreference.read(from: lookFile) ?? .inline
        let engine = SessionEngine(invocation: invocation, terminal: terminal)
        terminal.enterRaw()
        let inline = InlineSession(invocation: invocation, terminal: terminal, engine: engine)
        while true {
            switch look {
            case .inline, .full:
                // Full screen opens Inline until it's built.
                switch inline.run() {
                case .quit(let code):
                    engine.close()
                    terminal.leaveRaw()
                    exit(code)
                case .switchLook(let next):
                    look = next
                }
            }
        }
    }
}
