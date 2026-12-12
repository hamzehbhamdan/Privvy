// The Inline look, like Claude Code: what's asked and answered prints into the terminal's own scrollback, and a frame
// (the input box, then the command menu or the settings picker, then the status line) is drawn under it. To print, the
// frame is erased, the lines are written, and the frame is drawn again below them. Keys go to CLIInlineScreen; its
// actions become requests on the shared engine. Questions and their answers also go into the session's AskLog, so the
// Full-screen Ask view shows them after `/look`.
import Darwin
import Foundation
import MoneyCore

final class InlineSession {
    private let invocation: CLIInvocation
    private let terminal: Terminal
    private let engine: SessionEngine
    private let log: AskLog
    private let color: Bool
    private var screen = CLIInlineScreen()

    /// What the person's request was, so its answer is shown the right way.
    private enum Pending {
        case openingSummary
        case openingBudget(CLISummary)
        case output
        case question
        case settingsGet
        case settingsSet(key: String)
    }
    private var pending: Pending?
    private var exit: SessionExit?
    private var spin = 0
    private var interrupt = CLIInterrupt()

    /// The frame on the screen, the width it was drawn at, and how many rows its top is above the cursor.
    private var drawn: CLIFrame?
    private var drawnWidth = 0
    private var rowsAboveCursor = 0

    init(invocation: CLIInvocation, terminal: Terminal, engine: SessionEngine, log: AskLog) {
        self.invocation = invocation
        self.terminal = terminal
        self.engine = engine
        self.log = log
        color = Interactive.color(invocation)
    }

    /// Runs until the person leaves or switches look. Each run opens with the header and the summary line (after
    /// Full screen too, which left nothing on this screen); `announce` puts `✓ Inline, like Claude Code. …` first.
    func run(announce: Bool) -> SessionExit {
        exit = nil
        interrupt.disarm()
        var opening: [String] = []
        if announce { opening.append(CLISessionText.lookChosen(.inline, color: color)) }
        opening.append(CLISessionText.header(tag: invocation.testProfile ? "test profile" : nil, color: color))
        printAbove(opening)
        // A look is left only between requests, so nothing of the person's is under way here.
        if !engine.isBusy { begin(.openingSummary, .summary, CLIArgs()) }
        while exit == nil {
            handle(engine.next(timeout: engine.isBusy ? .milliseconds(100) : .seconds(1)))
        }
        erase()
        terminal.setExitErase("")
        return exit ?? .quit(0)
    }

    // MARK: Events

    private func handle(_ event: SessionEngine.Event) {
        switch event {
        case .keys(let keys):
            for key in keys where exit == nil { handleKey(key) }
            if exit == nil { redraw() }
        case .response(let response):
            answered(response)
        case .stopped:
            finished(lines: [CLISessionText.stopped(color: color)])
        case .failed(let error):
            finished(lines: [CLISessionText.failure(error.message, color: color)])
        case .notRunning:
            finished(lines: [CLISessionText.alreadyLocked])
        case .note(let text):
            let line = CLISessionText.note(text, color: color)
            if case .question? = pending { log.add(.line(line)) }
            printAbove([line])
        case .resized:
            resized()
        case .tick:
            if engine.isBusy { spin += 1 }
            redraw()
        case .inputClosed:
            exit = .quit(0)
        }
    }

    private func handleKey(_ key: CLIKey) {
        // While a setting is being saved the picker waits: Esc or Ctrl-C stops the save, and nothing else moves it.
        if engine.isBusy, screen.picker != nil {
            if key == .escape || key == .ctrl("c") { engine.cancel() }
            return
        }
        switch screen.handle(key) {
        case .none:
            break
        case .stop:
            engine.cancel()
        case .interrupt:
            interruptPressed()
        case .endOfInput:
            exit = .quit(0)
        case .submit(let line):
            submit(line)
        case .saveSetting(let key, let value):
            begin(.settingsSet(key: key), .settingsSet, CLIArgs(key: key, value: value))
        }
    }

    /// Ctrl-C, by CLIInterrupt's rule: stops what's running, closes the picker, clears the line, or (on an empty
    /// line, twice within 2 s) quits.
    private func interruptPressed() {
        switch interrupt.press(busy: engine.isBusy, pickerOpen: screen.picker != nil,
                               lineEmpty: screen.editor.text.isEmpty, now: .now) {
        case .stop: engine.cancel()
        case .closePicker: screen.picker = nil
        case .clearLine: screen.editor.clear()
        case .armed: break
        case .quit: exit = .quit(0)
        }
    }

    // MARK: Lines typed

    private func submit(_ line: String) {
        let echo = CLISessionText.echo(line.trimmingCharacters(in: .whitespacesAndNewlines), color: color)
        let command: CLISessionCommand
        do { command = try CLISessionCommands.parse(line) } catch {
            printAbove([echo, CLISessionText.failure(error.message, color: color), ""])
            return
        }
        switch command {
        case .empty:
            return
        case .quit:
            printAbove([echo])
            exit = .quit(0)
        case .question(let question):
            printAbove([echo])
            log.add(.echo(question))
            begin(.question, .ask, CLIArgs(question: question))
        case .run(let table):
            printAbove([echo])
            guard let op = FinancesCLI.op(for: table.command), Interactive.tableOps.contains(op) else {
                printAbove([CLISessionText.failure("That doesn't apply in a session.", color: color), ""])
                return
            }
            begin(.output, op, table.args)
        case .help(let topic):
            // Reflowed to the window, so a page's rows wrap under what they describe rather than at the edge.
            let page = CLISessionText.help(topic: topic, color: color, look: .inline)
            printAbove([echo] + CLIScreenText.reflow(page, to: max(20, terminal.size.width - 1)) + [""])
        case .settings:
            printAbove([echo])
            begin(.settingsGet, .settingsGet, CLIArgs())
        case .status:
            printAbove([echo])
            begin(.output, .status, CLIArgs())
        case .unlock:
            printAbove([echo])
            begin(.output, .unlock, CLIArgs())
        case .lock:
            printAbove([echo])
            begin(.output, .lock, CLIArgs())
        case .newChat:
            engine.newConversation()
            printAbove([echo, CLISessionText.note("New conversation.", color: color), ""])
        case .look:
            // Inline's other look is Full screen. It's the CLI's own preference: no Touch ID, nothing in the app.
            let next = CLILook.full
            do {
                try CLILookPreference.write(next, to: Interactive.lookFile)
            } catch {
                printAbove([echo, CLISessionText.failure("Couldn't save the look.", color: color), ""])
                return
            }
            printAbove([echo, CLISessionText.lookChosen(next, color: color), ""])
            exit = .switchLook(next)
        }
    }

    private func begin(_ kind: Pending, _ op: CLIOp, _ args: CLIArgs) {
        pending = kind
        spin = 0
        interrupt.disarm()
        engine.start(op, args)
        redraw()
    }

    // MARK: Answers

    private func answered(_ response: CLIResponse) {
        let kind = pending
        pending = nil
        let failure = response.error.map { CLISessionText.failure($0.message, color: color) }
        switch kind {
        case .openingSummary:
            guard case .summary(let summary)? = response.data else {
                // Locked, or not reachable: the session opens anyway, without the summary line.
                printAbove((failure.map { [$0] } ?? []) + [""])
                return
            }
            if summary.budgetPlanCents != nil {
                begin(.openingBudget(summary), .budget, CLIArgs())
            } else {
                printAbove([summaryLine(summary, nil), ""])
            }
        case .openingBudget(let summary):
            if case .budget(let budget)? = response.data {
                printAbove([summaryLine(summary, budget), ""])
            } else {
                printAbove([summaryLine(summary, nil), ""])
            }
        case .settingsGet:
            if case .settings(let settings)? = response.data {
                screen.picker = CLISettingsPicker(settings)
                redraw()
            } else {
                printAbove([failure ?? CLISessionText.failure("Finances sent an empty answer.", color: color), ""])
            }
        case .settingsSet(let key):
            guard case .settings(let settings)? = response.data else {
                printAbove([failure ?? CLISessionText.failure("Finances sent an empty answer.", color: color), ""])
                return
            }
            screen.picker = nil
            printAbove([CLISessionText.saved(key: key, in: settings, color: color), ""])
            // With access off, every later request would be refused: the session ends here.
            if key == CLISettingsPicker.Row.access.key, settings.access == CLIAccessLevel.off.rawValue {
                exit = .quit(0)
            }
        case .question:
            if let data = response.data {
                log.add(.payload(data))
                // Wrapped at spaces to the window, as /help is, so the terminal doesn't break words in two.
                let columns = max(20, terminal.size.width - 1)
                printAbove(CLISessionText.answer(data, columns: columns, color: color) + [""])
            } else {
                let line = failure ?? CLISessionText.failure("Finances sent an empty answer.", color: color)
                log.add(.line(line))
                printAbove([line, ""])
            }
            log.add(.blank)
        case .output, nil:
            if let data = response.data {
                // `.max`: laid out in terminal columns, with nothing dropped; the terminal wraps a wide table.
                printAbove(Self.lines(CLIFormat.render(data, as: .table, color: color, width: .max)) + [""])
            } else {
                printAbove([failure ?? CLISessionText.failure("Finances sent an empty answer.", color: color), ""])
            }
        }
    }

    /// The person's request ended without an answer: stopped, or failed.
    private func finished(lines: [String]) {
        let kind = pending
        pending = nil
        if case .openingBudget(let summary) = kind {
            // The summary came; only the per-day figure is missing.
            printAbove([summaryLine(summary, nil), ""])
            return
        }
        if case .question? = kind {
            for line in lines { log.add(.line(line)) }
            log.add(.blank)
        }
        printAbove(lines + [""])
    }

    private func summaryLine(_ summary: CLISummary, _ budget: CLIBudget?) -> String {
        CLISessionText.summary(summary, budget: budget, locale: .current, timeZone: .current, now: Date(), color: color)
    }

    /// Text as lines, without the line break that ends it.
    private static func lines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    // MARK: Drawing

    /// What the status line says, and whether the box treats the session as busy.
    private func updateScreen() {
        let busy: CLIActivity = engine.phase == .touchID ? .touchID : .working(spin: spin)
        screen.activity = engine.isBusy ? busy : .ready
        var shown = screen.activity
        if engine.isBusy, case .settingsSet = pending {
            shown = .note(CLISessionText.pickerSaving)
        } else if !engine.isBusy, interrupt.isArmed(now: .now) {
            shown = .note(CLIInterrupt.pressAgain)
        } else if !engine.isBusy, let problem = engine.problem {
            // Finances is running but didn't answer the status: say why (updated while open, not answering).
            shown = .note(CLISessionText.plain(problem.message))
        }
        screen.status = CLIStatusLine.text(engine.status, running: engine.running, activity: shown, now: Date(),
                                           timeZone: .current, locale: .current)
    }

    /// Erases the frame, prints `lines` where it was, and draws it again under them. They stay in scrollback.
    private func printAbove(_ lines: [String]) {
        var out = "\u{1B}[?25l" + eraseText()
        for line in lines { out += line + "\r\n" }
        out += frameText()
        terminal.write(out)
    }

    /// Draws the frame again if anything in it changed.
    private func redraw() {
        let size = terminal.size
        updateScreen()
        let frame = Self.fit(screen.frame(width: size.width, color: color), height: size.height)
        guard frame != drawn || size.width != drawnWidth else { return }
        terminal.write("\u{1B}[?25l" + eraseText() + frameText())
    }

    private func erase() {
        terminal.write(eraseText() + "\u{1B}[?25h")
    }

    /// From the cursor, back to the frame's first row, then everything below cleared. Nothing when no frame is drawn.
    private func eraseText() -> String {
        guard drawn != nil else { return "" }
        drawn = nil
        return Self.up(rowsAboveCursor)
    }

    /// The frame at the terminal's width, with the cursor put in the box.
    private func frameText() -> String {
        let size = terminal.size
        updateScreen()
        let frame = Self.fit(screen.frame(width: size.width, color: color), height: size.height)
        var out = frame.lines.joined(separator: "\r\n")
        let last = frame.lines.count - 1
        if let row = frame.cursorRow, let column = frame.cursorColumn {
            out += "\r" + (last > row ? "\u{1B}[\(last - row)A" : "") + (column > 0 ? "\u{1B}[\(column)C" : "")
            out += "\u{1B}[?25h"
            rowsAboveCursor = row
        } else {
            rowsAboveCursor = max(0, last)
        }
        drawn = frame
        drawnWidth = size.width
        terminal.setExitErase(Self.up(rowsAboveCursor))
        return out
    }

    /// After a resize. A narrower terminal has rewrapped the frame's wider lines, so its top is further up than the
    /// rows it was drawn with: it's found by counting the rows each line takes now, then everything from there down
    /// is cleared and the frame is drawn at the new width.
    private func resized() {
        guard let old = drawn else { return redraw() }
        let width = terminal.size.width
        var rows = rowsAboveCursor
        if width < drawnWidth {
            let cursorRow = old.cursorRow ?? (old.lines.count - 1)
            rows = 0
            for line in old.lines[..<min(cursorRow, old.lines.count)] {
                rows += max(1, (CLIScreenText.width(line) + width - 1) / width)
            }
            let column = old.cursorColumn ?? max(0, CLIScreenText.width(old.lines.last ?? "") - 1)
            rows += column / width
        }
        drawn = nil
        terminal.write("\u{1B}[?25l" + Self.up(rows) + frameText())
    }

    /// Back `rows` rows to column 0, and clear from there to the end of the screen.
    private static func up(_ rows: Int) -> String {
        "\r" + (rows > 0 ? "\u{1B}[\(rows)A" : "") + "\u{1B}[J"
    }

    /// A frame taller than the window would scroll its own top away: the menu or picker rows are cut to fit, keeping
    /// the box and the status line.
    private static func fit(_ frame: CLIFrame, height: Int) -> CLIFrame {
        guard frame.lines.count > height, frame.lines.count > 4 else { return frame }
        let below = max(0, height - 4)
        var lines = Array(frame.lines[0 ..< 3]) + Array(frame.lines[3 ..< 3 + min(below, frame.lines.count - 4)])
        lines.append(frame.lines[frame.lines.count - 1])
        return CLIFrame(lines: lines, cursorRow: frame.cursorRow, cursorColumn: frame.cursorColumn)
    }
}
