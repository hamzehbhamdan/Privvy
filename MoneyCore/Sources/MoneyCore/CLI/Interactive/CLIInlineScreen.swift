// The Inline look's bottom area as a pure model: keys in, actions out, and a frame (box, then menu or picker or
// nothing, then the status line) for the session to draw. Drawing to the terminal is not done here.
import Foundation

public struct CLIInlineScreen: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none, submit(String), stop, interrupt, endOfInput, saveSetting(key: String, value: String)
    }

    public var editor = CLILineEditor()
    public var picker: CLISettingsPicker?
    public var menuIndex = 0
    public var activity: CLIActivity = .ready
    /// The whole status line, activity included (see `CLIStatusLine.text`).
    public var status = ""
    /// Set by Esc; cleared when the typed text changes.
    private var menuClosed = false

    private static let menuRows = 6
    /// Narrower than this the box can't hold its prompt, so the frame is one clipped line.
    private static let minimumBoxWidth = 10

    public init() {}

    private var busy: Bool {
        switch activity {
        case .working, .touchID: true
        case .ready, .note: false
        }
    }

    private var menu: [CLIMenuEntry] {
        guard picker == nil, !menuClosed else { return [] }
        return CLISessionCommands.matches(editor.text)
    }

    // MARK: Keys

    public mutating func handle(_ key: CLIKey) -> Action {
        if key == .ctrl("c") { return .interrupt }
        if picker != nil { return handlePicker(key) }
        switch key {
        case .ctrl("d"):
            return editor.text.isEmpty ? .endOfInput : .none
        case .escape:
            if busy { return .stop }
            if !menu.isEmpty { menuClosed = true }
            return .none
        case .up, .down:
            let entries = menu
            guard !entries.isEmpty else { break }
            menuIndex = max(0, min(entries.count - 1, menuIndex + (key == .up ? -1 : 1)))
            return .none
        case .tab:
            fillHighlighted()
            return .none
        case .enter:
            if busy { return .none }
            let entries = menu
            if !entries.isEmpty {
                let entry = entries[min(menuIndex, entries.count - 1)]
                if editor.text != "/" + entry.name { fillHighlighted(); return .none }
            }
        default: break
        }
        let before = editor.text
        let outcome = editor.handle(key)
        if case .submit(let line) = outcome {
            menuIndex = 0; menuClosed = false
            return .submit(line)
        }
        if editor.text != before { menuIndex = 0; menuClosed = false }
        return .none
    }

    private mutating func handlePicker(_ key: CLIKey) -> Action {
        guard var p = picker else { return .none }
        let outcome = p.handle(key)
        picker = p
        switch outcome {
        case .save(let key, let value): return .saveSetting(key: key, value: value)
        case .close: picker = nil
        case .none, .moved: break
        }
        return .none
    }

    private mutating func fillHighlighted() {
        let entries = menu
        guard !entries.isEmpty else { return }
        editor.set("/" + entries[min(menuIndex, entries.count - 1)].name + " ")
        menuIndex = 0; menuClosed = false
    }

    // MARK: Frame

    /// A Character that holds a control scalar (C0, C1) or a bidi formatting scalar is drawn as "·", so what the
    /// person typed can't carry a terminal code or reorder the line. One Character in, one out: the cursor holds.
    private static func drawable(_ c: Character) -> Character {
        let bidi: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                 0x2066, 0x2067, 0x2068, 0x2069]
        let bad = c.unicodeScalars.contains {
            $0.properties.generalCategory == .control || bidi.contains($0.value)
        }
        return bad ? "·" : c
    }

    public func frame(width: Int, color: Bool) -> CLIFrame {
        guard width > 0 else { return CLIFrame(lines: []) }
        func printed(_ spans: [CLISpan]) -> String { CLILine(spans: spans).printed(color: color) }
        func fit(_ spans: [CLISpan]) -> String { CLIScreenText.clip(printed(spans), to: width) }

        var below: [String] = []
        if let p = picker {
            let labelWidth = CLISettingsPicker.Row.allCases.map { p.label($0).count }.max() ?? 0
            for row in CLISettingsPicker.Row.allCases {
                let selected = row == p.row
                let label = p.label(row).padding(toLength: labelWidth, withPad: " ", startingAt: 0)
                let value = selected ? "‹ \(p.value(row)) ›" : p.value(row)
                below.append(fit([CLISpan((selected ? "❯ " : "  ") + label + "  " + value, selected ? .bold : nil)]))
            }
        } else {
            let entries = menu
            let at = min(menuIndex, max(0, entries.count - 1))
            let first = max(0, at - (Self.menuRows - 1))
            for i in first ..< min(entries.count, first + Self.menuRows) {
                let name = ("/" + entries[i].name).padding(toLength: 14, withPad: " ", startingAt: 0)
                let selected = i == at
                below.append(fit([CLISpan((selected ? "❯ " : "  ") + name + entries[i].summary, selected ? .bold : .dim)]))
            }
        }
        below.append(fit([CLISpan("  " + status, .dim)]))

        guard width >= Self.minimumBoxWidth else {
            return CLIFrame(lines: [fit([CLISpan("› " + String(editor.text.map(Self.drawable)))])] + below)
        }

        // " › " takes three columns after the border, and one is kept free before the right border.
        let room = width - 6
        let chars = Array(editor.text).map(Self.drawable)
        let start = max(0, editor.cursor - (room - 1))
        let shown = String(chars[start ..< min(chars.count, start + room)])
        let rule = String(repeating: "─", count: width - 2)
        let middle = printed([CLISpan("│", .dim), CLISpan(" "), CLISpan("›", .bold), CLISpan(" " + shown)])
        let box = [
            printed([CLISpan("╭" + rule + "╮", .dim)]),
            CLIScreenText.pad(middle, to: width - 1) + printed([CLISpan("│", .dim)]),
            printed([CLISpan("╰" + rule + "╯", .dim)]),
        ]
        return CLIFrame(lines: box + below, cursorRow: 1, cursorColumn: 4 + editor.cursor - start)
    }
}
