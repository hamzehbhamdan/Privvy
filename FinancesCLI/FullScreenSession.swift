// The Full-screen look, like htop: CLIFullScreen's frame on the alternate screen for as long as the look is up. Each
// view runs its command when it's chosen and shows the table, fitted to the pane; `r` fetches it again; the Ask view is
// the session's questions and answers; the Settings view is the picker. Keys go to CLIFullScreen; its actions become
// requests on the shared engine, one at a time (a view chosen while one runs is fetched when it ends). Leaving, by
// any way, leaves the alternate screen: here on `/look` and quit, and in Terminal's restore on every other.
import Darwin
import Foundation
import MoneyCore

final class FullScreenSession {
    private let invocation: CLIInvocation
    private let terminal: Terminal
    private let engine: SessionEngine
    private let log: AskLog
    private let color: Bool
    private let painter: ScreenPainter
    private var screen = CLIFullScreen()

    /// What the person's request is for, so its answer goes to the right place.
    private enum Pending {
        case view(Int)
        case settingsGet
        case settingsSet(key: String)
        /// A question, or a command whose answer goes in the Ask view (`/status`, `/unlock`, `/lock`).
        case ask
    }
    private var pending: Pending?
    /// The view to fetch once the request under way ends; the latest choice wins.
    private var wanted: Int?

    /// What each table view (and Settings, when its fetch failed) shows.
    private enum ViewState {
        case empty
        case payload(CLIPayload)
        /// One of the session's own lines: why there's no table (a refusal, `Stopped.`).
        case message(String)
    }
    private var views = [ViewState](repeating: .empty, count: CLIFullScreen.views.count)
    /// The options a view was last asked for with (`/tx -n 20`); nil is the command's own defaults.
    private var viewArgs = [CLIArgs?](repeating: nil, count: CLIFullScreen.views.count)

    private var opened = false
    private var exit: SessionExit?
    /// Printed on the main screen after leaving (turning Access Off ends the session, saying so).
    private var farewell: String?
    private var interrupt = CLIInterrupt()
    /// A line for the hint row until the next key: `✓ Full screen. …`, a mistake in a command, `Saved: …`.
    private var note: String?
    private var spin = 0

    /// The content drawn last: for which view, at what pane width, from which state.
    private var contentKey: (view: Int, width: Int, revision: Int)?
    /// Moves on whenever what a view shows changes.
    private var revision = 0
    /// The Ask view scrolls to the newest question the next time it's drawn: when it's chosen, and whenever the log
    /// has grown since (an answer came).
    private var followAsk = false
    private var followedLog = -1

    init(invocation: CLIInvocation, terminal: Terminal, engine: SessionEngine, log: AskLog) {
        self.invocation = invocation
        self.terminal = terminal
        self.engine = engine
        self.log = log
        color = Interactive.color(invocation)
        painter = ScreenPainter(terminal: terminal)
        screen.title = invocation.testProfile ? "Finances · test profile" : "Finances"
    }

    /// Runs until the person leaves or switches look. The first run opens on Summary, which is fetched at once, as
    /// Inline's opening is; a later run fetches the view it left on again. `announce` shows `✓ Full screen. …`.
    func run(announce: Bool) -> SessionExit {
        exit = nil
        farewell = nil
        interrupt.disarm()
        note = announce ? CLISessionText.lookChosen(.full, color: false) : nil
        terminal.enterAlternateScreen()
        painter.invalidate()
        screen.focus = .list
        // A look is left only between requests, so nothing of the person's is under way here.
        if !opened {
            opened = true
            choose(0)
        } else {
            choose(screen.selected, args: viewArgs[screen.selected])
        }
        redraw()
        while exit == nil {
            handle(engine.next(timeout: engine.isBusy ? .milliseconds(100) : .seconds(1)))
        }
        terminal.leaveAlternateScreen()
        if let farewell { terminal.write(farewell + "\r\n") }
        return exit ?? .quit(0)
    }

    // MARK: Events

    private func handle(_ event: SessionEngine.Event) {
        switch event {
        case .keys(let keys):
            for key in keys where exit == nil { handleKey(key) }
        case .response(let response):
            answered(response)
        case .stopped:
            ended(CLISessionText.stopped(color: color))
        case .failed(let error):
            ended(CLISessionText.failure(error.message, color: color))
        case .notRunning:
            ended(CLISessionText.note(CLISessionText.alreadyLocked, color: color))
        case .note(let text):
            // The reconnect note, said as a question goes out.
            log.add(.line(CLISessionText.note(text, color: color)))
            changed()
        case .resized:
            painter.invalidate()
        case .tick:
            if engine.isBusy { spin += 1 }
        case .inputClosed:
            exit = .quit(0)
        }
        if exit == nil { redraw() }
    }

    private func handleKey(_ key: CLIKey) {
        // While a setting is being saved the picker waits: Esc or Ctrl-C stops the save, and nothing else moves it.
        if engine.isBusy, case .settingsSet? = pending {
            if key == .escape || key == .ctrl("c") { stop() }
            return
        }
        if key != .ctrl("c") { note = nil }
        updateScreen()   // so the model knows whether a request is running
        let selected = screen.selected, focus = screen.focus
        switch screen.handle(key, height: terminal.size.height) {
        case .none: break
        case .show(let i): choose(i)
        case .refresh: choose(screen.selected, args: viewArgs[screen.selected])
        case .submit(let line): submit(line)
        case .stop: stop()
        case .interrupt: interruptPressed()
        case .quit: exit = .quit(0)
        case .saveSetting(let key, let value):
            begin(.settingsSet(key: key), .settingsSet, CLIArgs(key: key, value: value))
        }
        if screen.selected != selected || screen.focus != focus { changed() }
    }

    /// Ctrl-C, by the same rule as Inline: stops what's running, clears the Ask box, or (on an empty one, twice
    /// within 2 s) quits.
    private func interruptPressed() {
        switch interrupt.press(busy: engine.isBusy, lineEmpty: screen.editor.text.isEmpty, now: .now) {
        case .stop: stop()
        case .clearLine: screen.editor.clear()
        case .closePicker, .armed: break
        case .quit: exit = .quit(0)
        }
    }

    /// Stops the request under way, and the view waiting behind it, which says so rather than staying blank.
    private func stop() {
        if let i = wanted {
            views[i] = .message(CLISessionText.stopped(color: color))
            wanted = nil
            changed()
        }
        engine.cancel()
    }

    // MARK: Views

    /// Shows view `i` and fetches it (Ask has nothing to fetch). `args`: the options it's asked for with.
    private func choose(_ i: Int, args: CLIArgs? = nil) {
        if i != screen.selected { screen.scroll = 0 }
        screen.selected = i
        viewArgs[i] = args
        changed()
        if i == CLIFullScreen.askIndex {
            wanted = nil
            followAsk = true
            return
        }
        guard !engine.isBusy else {
            wanted = i
            return
        }
        wanted = nil
        if i == CLIFullScreen.settingsIndex {
            begin(.settingsGet, .settingsGet, CLIArgs())
        } else if let (op, args) = request(for: i) {
            begin(.view(i), op, args)
        }
    }

    /// The request view `i` sends: its command, as the one-shot parser reads it, with any options it was asked for.
    private func request(for i: Int) -> (CLIOp, CLIArgs)? {
        guard let command = CLIFullScreen.viewOps[CLIFullScreen.views[i]],
              case .run(let invocation)? = try? CLISessionCommands.parse(command),
              let op = FinancesCLI.op(for: invocation.command) else { return nil }
        return (op, viewArgs[i] ?? invocation.args)
    }

    /// The person's request ended: a view chosen meanwhile is fetched now.
    private func next() {
        guard let i = wanted, !engine.isBusy else { return }
        wanted = nil
        if i == screen.selected { choose(i, args: viewArgs[i]) }
    }

    /// Starts the person's request, unless one is already under way (one at a time: the engine would ignore it, and
    /// `pending` must stay the running request's).
    private func begin(_ kind: Pending, _ op: CLIOp, _ args: CLIArgs) {
        guard !engine.isBusy else { return }
        pending = kind
        spin = 0
        interrupt.disarm()
        engine.start(op, args)
    }

    // MARK: Lines typed in the Ask box

    private func submit(_ line: String) {
        let typed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let command: CLISessionCommand
        do { command = try CLISessionCommands.parse(line) } catch {
            note = CLISessionText.plain(error.message)
            return
        }
        switch command {
        case .empty:
            return
        case .quit:
            exit = .quit(0)
        case .question(let question):
            log.add(.echo(question))
            choose(CLIFullScreen.askIndex)
            begin(.ask, .ask, CLIArgs(question: question))
        case .run(let table):
            guard let op = FinancesCLI.op(for: table.command), Interactive.tableOps.contains(op),
                  let i = CLIFullScreen.view(forCommand: table.command.name) else {
                note = "That doesn't apply in a session."
                return
            }
            choose(i, args: table.args)
        case .help(let topic):
            log.add(.echo(typed))
            log.add(.text(CLISessionText.help(topic: topic, color: color, look: .full)))
            log.add(.blank)
            choose(CLIFullScreen.askIndex)
        case .settings:
            choose(CLIFullScreen.settingsIndex)
            screen.focus = .pane
        case .status, .unlock, .lock:
            let op: CLIOp = command == .status ? .status : command == .unlock ? .unlock : .lock
            log.add(.echo(typed))
            choose(CLIFullScreen.askIndex)
            begin(.ask, op, CLIArgs())
        case .newChat:
            engine.newConversation()
            log.add(.echo(typed))
            log.add(.line(CLISessionText.note("New conversation.", color: color)))
            log.add(.blank)
            choose(CLIFullScreen.askIndex)
        case .look:
            // Full screen's other look is Inline. It's the CLI's own preference: no Touch ID, nothing in the app.
            do { try CLILookPreference.write(.inline, to: Interactive.lookFile) } catch {
                note = "Couldn't save the look."
                return
            }
            exit = .switchLook(.inline)
        }
    }

    // MARK: Answers

    private func answered(_ response: CLIResponse) {
        let kind = pending
        pending = nil
        let failure = CLISessionText.failure(response.error?.message ?? "Finances sent an empty answer.",
                                             color: color)
        switch kind {
        case .view(let i):
            views[i] = response.data.map { .payload($0) } ?? .message(failure)
        case .settingsGet:
            if case .settings(let settings)? = response.data {
                screen.picker = CLISettingsPicker(settings, row: screen.picker?.row ?? .access)
                views[CLIFullScreen.settingsIndex] = .empty
            } else {
                screen.picker = nil
                views[CLIFullScreen.settingsIndex] = .message(failure)
            }
        case .settingsSet(let key):
            guard case .settings(let settings)? = response.data else {
                note = CLISessionText.plain(response.error?.message ?? "Finances sent an empty answer.")
                break
            }
            screen.picker = CLISettingsPicker(settings, row: screen.picker?.row ?? .access)
            note = CLISessionText.saved(key: key, in: settings, color: false)
            // With access off, every later request would be refused: the session ends here, saying so.
            if key == CLISettingsPicker.Row.access.key, settings.access == CLIAccessLevel.off.rawValue {
                farewell = CLISessionText.saved(key: key, in: settings, color: color)
                exit = .quit(0)
            }
        case .ask, nil:
            log.add(response.data.map { .payload($0) } ?? .line(failure))
            log.add(.blank)
        }
        changed()
        next()
    }

    /// The person's request ended without an answer (stopped, or failed): `line` says why, where the answer would
    /// have gone.
    private func ended(_ line: String) {
        let kind = pending
        pending = nil
        switch kind {
        case .view(let i): views[i] = .message(line)
        case .settingsGet: views[CLIFullScreen.settingsIndex] = .message(line)
        case .settingsSet: note = CLISessionText.plain(line)
        case .ask, nil:
            log.add(.line(line))
            log.add(.blank)
        }
        changed()
        next()
    }

    private func changed() { revision += 1 }

    // MARK: Drawing

    /// The title row's lock state, the hint row's activity, and the selected view's content at this size.
    private func updateScreen(width: Int? = nil, height: Int? = nil) {
        if let problem = engine.problem {
            // Finances is running but didn't answer the status: say why (updated while open, not answering).
            screen.lockText = CLISessionText.plain(problem.message)
        } else {
            screen.lockText = CLIStatusLine.lockText(engine.status, running: engine.running, now: Date(),
                                                     timeZone: .current, locale: .current)
        }
        if engine.isBusy, case .settingsSet? = pending {
            screen.activity = .note(CLISessionText.pickerSaving)
        } else if engine.isBusy {
            screen.activity = engine.phase == .touchID ? .touchID : .working(spin: spin)
        } else if interrupt.isArmed(now: .now) {
            screen.activity = .note(CLIInterrupt.pressAgain)
        } else if let note {
            screen.activity = .note(note)
        } else {
            screen.activity = .ready
        }
        if let width, let height { updateContent(width: width, height: height) }
    }

    private func updateContent(width: Int, height: Int) {
        let pane = CLIFullScreen.paneWidth(width)
        let view = screen.selected
        if let key = contentKey, key.view == view, key.width == pane, key.revision == revision + log.version {
            return
        }
        contentKey = (view, pane, revision + log.version)
        // One space after the border; tables are fitted to the rest, as the chooser's demo draws them.
        let room = max(1, pane - 1)
        var lines: [String]
        var newest = 0
        if view == CLIFullScreen.askIndex {
            (lines, newest) = askLines(room)
        } else {
            switch views[view] {
            case .empty: lines = []
            case .payload(let payload): lines = rendered(payload, room)
            case .message(let line): lines = CLIScreenText.wrap(line, to: room)
            }
        }
        screen.content = lines.map { " " + $0 }
        if view == CLIFullScreen.askIndex, followAsk || followedLog != log.version {
            // The newest question at the top when what follows it is taller than the pane, else the end.
            followAsk = false
            followedLog = log.version
            let rows = max(1, CLIFullScreen.paneRows(height))
            screen.scroll = max(0, min(newest, lines.count - rows))
        }
    }

    /// The most lines a question takes in the Ask view.
    private static let echoLines = 4

    /// The Ask log as lines `room` wide (questions and answers wrapped, tables fitted), and where the newest
    /// question starts.
    private func askLines(_ room: Int) -> ([String], Int) {
        guard !log.entries.isEmpty else {
            return ([CLISessionText.note("Ask anything in the box below; the answers show here.", color: color)], 0)
        }
        var lines: [String] = []
        var newest = 0
        for entry in log.entries {
            switch entry {
            case .echo(let typed):
                // A long question (a paste) shows its first lines, so what came of it is in sight under it.
                newest = lines.count
                var echo = CLIScreenText.wrap(CLISessionText.echo(typed, color: color), to: room)
                if echo.count > Self.echoLines {
                    echo = Array(echo.prefix(Self.echoLines))
                    echo[echo.count - 1] = CLIScreenText.clip(echo[echo.count - 1] + "…", to: room)
                }
                lines += echo
            case .payload(let payload):
                if case .answer = payload {
                    lines += rendered(payload, nil).flatMap { CLIScreenText.wrap($0, to: room) }
                } else {
                    lines += rendered(payload, room)
                }
            case .line(let line):
                lines += CLIScreenText.wrap(line, to: room)
            case .text(let text):
                // Help pages are prose: reflowed to the pane rather than cut.
                lines += CLIScreenText.reflow(text, to: room)
            case .blank:
                lines.append("")
            }
        }
        return (lines, newest)
    }

    private func rendered(_ payload: CLIPayload, _ width: Int?) -> [String] {
        Self.lines(CLIFormat.render(payload, as: .table, color: color, width: width))
    }

    /// Text as lines, without the line break that ends it.
    private static func lines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    private func redraw() {
        let size = terminal.size
        updateScreen(width: size.width, height: size.height)
        painter.paint(screen.frame(width: size.width, height: size.height, color: color), width: size.width)
    }
}

/// Draws frames on the alternate screen, rewriting only the rows that changed since the last one. A frame of another
/// height (or `invalidate`, after a resize) clears the screen and draws every row.
final class ScreenPainter {
    private let terminal: Terminal
    private var shown: [String]?
    private var cursor: (row: Int, column: Int)?

    init(terminal: Terminal) { self.terminal = terminal }

    func invalidate() { shown = nil }

    func paint(_ frame: CLIFrame, width: Int) {
        var rows = ""
        var old = shown ?? []
        if shown == nil || old.count != frame.lines.count {
            rows = "\u{1B}[H\u{1B}[2J"
            old = []
        }
        for (i, line) in frame.lines.enumerated() where i >= old.count || old[i] != line {
            // A row narrower than the window is cleared to its end; a full one isn't touched past its last column.
            rows += "\u{1B}[\(i + 1);1H" + line + (CLIScreenText.width(line) < width ? "\u{1B}[K" : "")
        }
        let wantCursor = frame.cursorRow.flatMap { row in frame.cursorColumn.map { (row, $0) } }
        let cursorMoved = wantCursor?.0 != cursor?.row || wantCursor?.1 != cursor?.column
        shown = frame.lines
        guard !rows.isEmpty || cursorMoved else { return }
        cursor = wantCursor.map { (row: $0.0, column: $0.1) }
        var out = "\u{1B}[?25l" + rows
        if let (row, column) = wantCursor { out += "\u{1B}[\(row + 1);\(column + 1)H\u{1B}[?25h" }
        terminal.write(out)
    }
}
