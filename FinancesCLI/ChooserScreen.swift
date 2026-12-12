// The first-run chooser: CLIChooser's frame on the alternate screen, its preview playing CLIDemo on a timer, redrawn
// on resize. It runs before any connection to Finances and before any Touch ID: it reads only the keyboard and the
// terminal's wake pipe. Enter saves the highlighted look in the CLI's group container and shows
// `✓ <look>. Switch any time with /look.` on the main screen; Esc or Ctrl-C leaves with nothing saved.
import Darwin
import Foundation
import MoneyCore

final class ChooserScreen {
    enum Outcome {
        case chose(CLILook)
        case quit
    }

    private let terminal: Terminal
    private let color: Bool
    private let painter: ScreenPainter
    private var chooser = CLIChooser()
    private var decoder = CLIKeyDecoder()
    /// The demo's step, and when it moves on.
    private var step = 0
    private var stepAt = ContinuousClock.now
    /// After this long with no more bytes, a lone ESC is the Escape key (and an open paste ends after
    /// `CLIKeyDecoder.pasteQuiet`).
    private var flushAt: ContinuousClock.Instant?
    private var lastInputAt = ContinuousClock.now

    private static let escapeWait: Duration = .milliseconds(50)

    init(terminal: Terminal, color: Bool) {
        self.terminal = terminal
        self.color = color
        painter = ScreenPainter(terminal: terminal)
    }

    func run() -> Outcome {
        terminal.enterAlternateScreen()
        restartDemo()
        draw()
        while true {
            for key in nextKeys() {
                switch chooser.handle(key) {
                case .none:
                    break
                case .switched:
                    restartDemo()
                    draw()
                case .chose(let look):
                    return chose(look)
                case .quit:
                    terminal.leaveAlternateScreen()
                    return .quit
                }
            }
        }
    }

    /// Saves `look` (the CLI's own preference: no Touch ID, nothing in the app) and says so on the main screen.
    private func chose(_ look: CLILook) -> Outcome {
        let saved = (try? CLILookPreference.write(look, to: Interactive.lookFile)) != nil
        terminal.leaveAlternateScreen()
        var lines = [CLISessionText.lookChosen(look, color: color)]
        if !saved {
            lines.append(CLISessionText.failure("Couldn't save the look, so this will ask again next time.",
                                                color: color))
        }
        terminal.write(lines.joined(separator: "\r\n") + "\r\n")
        return .chose(look)
    }

    private func restartDemo() {
        step = 0
        stepAt = .now + CLIDemo.delay(chooser.highlighted, step: 0)
    }

    private func draw() {
        let size = terminal.size
        painter.paint(chooser.frame(step: step, width: size.width, height: size.height, color: color),
                      width: size.width)
    }

    /// Waits for keys, playing the demo and redrawing on resize meanwhile. An empty list never comes back: the
    /// terminal closing quits, as Esc does.
    private func nextKeys() -> [CLIKey] {
        while true {
            let now = ContinuousClock.now
            let size = terminal.size
            let playing = CLIChooser.fitsPreview(width: size.width, height: size.height)
            if playing, now >= stepAt {
                step += 1
                stepAt = now + CLIDemo.delay(chooser.highlighted, step: step % CLIDemo.steps(chooser.highlighted))
                draw()
            }
            if let at = flushAt, now >= at {
                flushAt = nil
                let keys = decoder.flush(quiet: now - lastInputAt)
                if decoder.isPasting { flushAt = lastInputAt + CLIKeyDecoder.pasteQuiet }
                if !keys.isEmpty { return keys }
            }

            var wake: ContinuousClock.Instant? = playing ? stepAt : nil
            if let at = flushAt { wake = min(wake ?? at, at) }
            var fds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: terminal.wakeDescriptor, events: Int16(POLLIN), revents: 0)]
            let n = poll(&fds, nfds_t(fds.count), wake.map(Self.milliseconds(until:)) ?? -1)
            if n < 0 {
                if errno == EINTR { continue }
                return [.escape]
            }
            if fds[1].revents & Int16(POLLIN) != 0, terminal.drainWake().contains(Terminal.resizeWake) {
                painter.invalidate()
                draw()
            }
            if fds[0].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                guard count > 0 else { return [.escape] }   // the terminal went away: leave, saving nothing
                lastInputAt = .now
                flushAt = lastInputAt + Self.escapeWait
                let keys = decoder.feed(Array(buffer[..<count]))
                if !keys.isEmpty { return keys }
            }
        }
    }

    private static func milliseconds(until instant: ContinuousClock.Instant) -> Int32 {
        let left = instant - .now
        guard left > .zero else { return 0 }
        let ms = left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000 + 1
        return Int32(clamping: ms)
    }
}
