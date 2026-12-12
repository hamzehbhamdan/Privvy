// The session's terminal: raw mode on stdin with termios, bracketed paste, the alternate screen, the window size, and a
// wake pipe for SIGWINCH. Whatever ends the run (a normal exit, `exit()` from anywhere, SIGTERM, SIGHUP, SIGINT or a
// crash signal), the terminal is put back as it was: the saved termios, bracketed paste off, the cursor shown, the
// alternate screen left (with line wrap on again), and the Inline frame erased. Raw termios and ANSI escapes only: no
// curses.
import Darwin
import Foundation

// The exit and signal handlers can't capture anything, so what they need lives here. It is set only from the main
// thread, before a handler that reads it can run, and the handlers use only async-signal-safe calls (write, tcsetattr).
private nonisolated(unsafe) var savedMode = termios()
private nonisolated(unsafe) var rawOn: sig_atomic_t = 0
private nonisolated(unsafe) var pasteOn: sig_atomic_t = 0
private nonisolated(unsafe) var alternateOn: sig_atomic_t = 0
private nonisolated(unsafe) var wakeWriteEnd: Int32 = -1
/// The bytes that erase the Inline frame from where the cursor is, kept up to date as it's drawn; `eraseCount` is 0
/// while they're being changed, so a handler never writes half of them.
private let eraseCapacity = 32
private nonisolated(unsafe) let eraseBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: eraseCapacity)
private nonisolated(unsafe) var eraseCount: sig_atomic_t = 0

private func writeStatic(_ s: StaticString) {
    _ = Darwin.write(STDOUT_FILENO, s.utf8Start, s.utf8CodeUnitCount)
}

/// Puts the terminal back. Safe to call any number of times, from a signal handler too.
private func restoreTerminal() {
    let erase = Int(eraseCount)
    if erase > 0 {
        eraseCount = 0
        _ = Darwin.write(STDOUT_FILENO, eraseBytes, erase)
    }
    if alternateOn != 0 {
        alternateOn = 0
        writeStatic("\u{1B}[?7h\u{1B}[?1049l")
    }
    if pasteOn != 0 {
        pasteOn = 0
        writeStatic("\u{1B}[?2004l")
    }
    if rawOn != 0 {
        rawOn = 0
        writeStatic("\u{1B}[0m\u{1B}[?25h")
        // TCSAFLUSH, not TCSANOW: going back to canonical mode with TCSANOW leaves PENDIN set, so the terminal's
        // modes wouldn't be exactly what they were. Unread typeahead is dropped, as raw-mode tools do on exit.
        _ = tcsetattr(STDIN_FILENO, TCSAFLUSH, &savedMode)
    }
}

final class Terminal {
    /// Signals that end the run: each puts the terminal back, then ends the run as the signal would have.
    private static let endingSignals = [SIGTERM, SIGHUP, SIGINT, SIGQUIT, SIGABRT, SIGILL, SIGTRAP, SIGFPE, SIGBUS,
                                        SIGSEGV]
    nonisolated(unsafe) private static var handlersInstalled = false

    /// SIGWINCH writes `resizeWake` here, and the engine's connect thread `connectWake`; the session polls
    /// `wakeDescriptor`.
    let wakeDescriptor: Int32
    static let resizeWake: UInt8 = 1
    static let connectWake: UInt8 = 2

    /// The pipe's write end, for a thread that wakes the session.
    var wakeWriteDescriptor: Int32 { wakeWriteEnd }

    /// Wakes the session's poll. Safe from any thread; a full pipe already wakes it.
    static func wake(_ descriptor: Int32, _ byte: UInt8) {
        var byte = byte
        _ = Darwin.write(descriptor, &byte, 1)
    }

    private init(wake: Int32) { wakeDescriptor = wake }

    /// The terminal, when stdin and stdout are both terminals and `TERM` isn't `dumb`; nil otherwise. One per run.
    static func open() -> Terminal? {
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0,
              ProcessInfo.processInfo.environment["TERM"] != "dumb" else { return nil }
        guard tcgetattr(STDIN_FILENO, &savedMode) == 0 else { return nil }
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return nil }
        for fd in ends {
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            _ = fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC)
        }
        wakeWriteEnd = ends[1]
        return Terminal(wake: ends[0])
    }

    /// Raw mode (no echo, no line editing, no signals from keys, no flow control, no CR translation, no output
    /// processing: write "\r\n" for a new line) and bracketed paste on.
    func enterRaw() {
        installHandlers()
        var raw = savedMode
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        raw.c_oflag &= ~tcflag_t(OPOST)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        rawOn = 1
        _ = tcsetattr(STDIN_FILENO, TCSANOW, &raw)
        pasteOn = 1
        write("\u{1B}[?2004h")
    }

    /// Everything back as it was before `enterRaw` (and the alternate screen left). Safe to call twice.
    func leaveRaw() {
        restoreTerminal()
    }

    /// The alternate screen, cleared, with line wrap off while it's up (a line one column too wide can't scroll it).
    func enterAlternateScreen() {
        alternateOn = 1
        write("\u{1B}[?1049h\u{1B}[?7l\u{1B}[H\u{1B}[2J")
    }

    /// Back to the main screen as it was, wrap on again. Nothing when the alternate screen isn't up.
    func leaveAlternateScreen() {
        guard alternateOn != 0 else { return }
        alternateOn = 0
        write("\u{1B}[?7h\u{1B}[?1049l")
    }

    /// What erases the Inline frame from the cursor, for an exit that doesn't do it itself (a signal). Empty clears it.
    func setExitErase(_ text: String) {
        eraseCount = 0
        let bytes = Array(text.utf8.prefix(eraseCapacity))
        for (i, b) in bytes.enumerated() { eraseBytes[i] = b }
        eraseCount = sig_atomic_t(bytes.count)
    }

    /// Columns and rows; 80 × 24 when the terminal doesn't say.
    var size: (width: Int, height: Int) {
        var ws = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 else { return (80, 24) }
        return (Int(ws.ws_col), Int(ws.ws_row))
    }

    /// Empties the wake pipe after it woke the poll; what woke it.
    func drainWake() -> Set<UInt8> {
        var seen = Set<UInt8>()
        var byte: UInt8 = 0
        while Darwin.read(wakeDescriptor, &byte, 1) > 0 { seen.insert(byte) }
        return seen
    }

    func write(_ s: String) {
        writeAll(STDOUT_FILENO, s)
    }

    private func installHandlers() {
        guard !Self.handlersInstalled else { return }
        Self.handlersInstalled = true
        atexit { restoreTerminal() }
        for ending in Self.endingSignals {
            var action = sigaction()
            // Puts the terminal back, puts the default action back, and raises the signal again, so the run ends
            // exactly as it would have. The handler sets the default itself (signal() is async-signal-safe):
            // SA_RESETHAND does it for the rest, but Darwin ignores it for SIGILL and SIGTRAP, and on arm64 a Swift
            // runtime trap (a force-unwrap of nil, an index out of range, a failed precondition) is a SIGTRAP. Left
            // to SA_RESETHAND, the trap ran again when the handler returned, re-entered the handler, and spun forever
            // instead of crashing.
            action.__sigaction_u.__sa_handler = { sig in
                restoreTerminal()
                _ = Darwin.signal(sig, SIG_DFL)
                raise(sig)
            }
            action.sa_flags = SA_RESETHAND
            sigemptyset(&action.sa_mask)
            _ = sigaction(ending, &action, nil)
        }
        var winch = sigaction()
        winch.__sigaction_u.__sa_handler = { _ in
            var byte: UInt8 = 1   // Terminal.resizeWake
            _ = Darwin.write(wakeWriteEnd, &byte, 1)
        }
        winch.sa_flags = SA_RESTART
        sigemptyset(&winch.sa_mask)
        _ = sigaction(SIGWINCH, &winch, nil)
    }
}
