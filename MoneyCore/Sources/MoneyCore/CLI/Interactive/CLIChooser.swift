// The first-run chooser as a pure model: two looks, a highlight, and a frame (the title, the choices side by side, a
// preview box that plays `CLIDemo`, and the key hint). Keys in, an outcome out. Drawing it and running the demo's
// timer are the session's job.
import Foundation

public struct CLIChooser: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case none, switched, chose(CLILook), quit }

    public private(set) var highlighted: CLILook = .inline

    public init() {}

    /// The preview box is 82 columns and 21 rows; with the lines around it the chooser needs 84 × 30.
    public static func fitsPreview(width: Int, height: Int) -> Bool { width >= 84 && height >= 30 }

    static let title = "Welcome to finances. How should it look?"
    static let hint = "←→ switch · Enter choose · change it later with /look"
    private static let descriptions: [CLILook: String] = [
        .inline: "Answers print in place, with a box to type in, like Claude Code.",
        .full: "A full-window dashboard with a list of views and an Ask box.",
    ]

    // MARK: Keys

    public mutating func handle(_ key: CLIKey) -> Outcome {
        switch key {
        case .left, .right, .up, .down:
            highlighted = highlighted == .inline ? .full : .inline
            return .switched
        case .enter: return .chose(highlighted)
        case .escape, .ctrl("c"): return .quit
        default: return .none
        }
    }

    // MARK: Frame

    /// `step` is the demo's current step (any number: it wraps around the demo's length).
    public func frame(step: Int, width: Int, height: Int, color: Bool) -> CLIFrame {
        func printed(_ spans: [CLISpan]) -> String { CLILine(spans: spans).printed(color: color) }
        func fit(_ spans: [CLISpan]) -> String { CLIScreenText.clip(printed(spans), to: width) }
        let welcome = fit([CLISpan("Welcome to finances.", .bold), CLISpan(" How should it look?")])
        let hint = fit([CLISpan("  " + Self.hint, .dim)])
        func choice(_ look: CLILook) -> CLISpan {
            look == highlighted ? CLISpan("❯ " + look.title + " ", .bold) : CLISpan("  " + look.title + " ")
        }

        guard Self.fitsPreview(width: width, height: height) else {
            var lines = [welcome, ""]
            for look in CLILook.allCases {
                lines.append(fit([CLISpan("  "), choice(look)]))
                lines.append(fit([CLISpan("    " + (Self.descriptions[look] ?? ""), .dim)]))
            }
            lines += ["", hint]
            return CLIFrame(lines: lines)
        }

        let n = CLIDemo.steps(highlighted)
        let demo = CLIDemo.screen(highlighted, step: ((step % n) + n) % n, color: color)
        let label = "─ Preview "
        let top = "╭" + label + String(repeating: "─", count: 80 - label.count) + "╮"
        let bottom = "╰" + String(repeating: "─", count: 80) + "╯"
        var lines = [welcome, "", fit([CLISpan("  "), choice(.inline), CLISpan("     "), choice(.full)]), ""]
        lines.append(fit([CLISpan(" " + top, .dim)]))
        for row in demo {
            lines.append(" " + printed([CLISpan("│", .dim)]) + " " + row + " " + printed([CLISpan("│", .dim)]))
        }
        lines.append(fit([CLISpan(" " + bottom, .dim)]))
        lines += ["", hint]
        return CLIFrame(lines: lines)
    }
}
