// What `/help <command>` shows in a session: that command's page as the session has it. A table command (and
// `/status`, `/unlock`, `/lock`) keeps its one-shot page, typed as `/tx` and without the options a session refuses;
// the session's own commands (`/settings`, `/new`, `/look`, `/help`, `/quit`) have pages of their own, for the look
// they're asked in. No page is written for the one-shot tool and shown here as it is.
import Foundation

extension CLISessionText {
    /// `/help`, or `/help <command>`: the commands and keys of `look`, or one command's page. A topic that isn't a
    /// session command gets the commands and keys (the parser refuses one before it gets here).
    public static func help(topic: String?, color: Bool, look: CLILook) -> String {
        guard let topic, let page = page(String(topic.drop { $0 == "/" }), look: look) else {
            return help(color: color, look: look)
        }
        return page
    }

    /// One session command's page, or nil for a name that isn't one.
    static func page(_ name: String, look: CLILook) -> String? {
        guard CLISessionCommands.menu.contains(where: { $0.name == name }) else { return nil }
        if let own = ownPage(name, look: look) { return own }
        guard let body = CLIHelp.body(name) else { return nil }
        // The one-shot page as it's typed here: `/tx` for `finances tx`, with no `--csv` and no note on `--json`, both
        // of which a session refuses. A note on `--json` runs from its "In --json" to the end of its paragraph.
        var lines: [String] = []
        var aboutJSON = false
        for line in body.components(separatedBy: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("In --json") { aboutJSON = true }
            if text.isEmpty { aboutJSON = false }
            if aboutJSON || text.hasPrefix("--csv") { continue }
            lines.append(line)
        }
        let takesOptions = lines.contains("Options:")
        lines[0] = "Usage: /\(name)" + (takesOptions ? " [options]" : "")
        if look == .full, let view = CLIFullScreen.view(forCommand: name) {
            lines += ["", "Here it opens the \(CLIFullScreen.views[view]) view"
                      + (takesOptions ? ", with any options given." : ".")]
        }
        return lines.joined(separator: "\n")
    }

    private static func ownPage(_ name: String, look: CLILook) -> String? {
        switch name {
        case "settings": settingsPage(look)
        case "new":
            """
            Usage: /new

            Starts a new conversation: the next question doesn't follow on from the
            ones before it. What's on the screen stays.
            """
        case "look":
            """
            Usage: /look

            \(look == .inline ? "Switches from Inline to Full screen." : "Switches from Full screen to Inline, like Claude Code.")
            The conversation carries over, and the choice is saved: the next session
            opens the same way. For one look once, without saving it, start with
            `finances --look inline` or `finances --look full`.
            """
        case "help":
            """
            Usage: /help [command]

            Lists the commands and keys or, with a command's name (/help tx), shows
            that command's page.
            """
        case "quit":
            """
            Usage: /quit

            Leaves the session and puts the terminal back as it was. So do `exit` or
            `quit` typed alone, \(look == .inline ? "Ctrl-D on an empty line" : "`q` from the list of views"), and Ctrl-C twice.
            """
        default: nil
        }
    }

    private static func settingsPage(_ look: CLILook) -> String {
        func list(_ items: [String]) -> String {
            items.dropLast().joined(separator: ", ") + " or " + (items.last ?? "")
        }
        let opens = look == .inline
            ? ["Opens the settings picker under the box: ↑ ↓ choose a setting, ← → change",
               "it, Enter saves it (Touch ID, on your Mac), Esc closes the picker."]
            : ["Opens the Settings view: ↑ ↓ choose a setting, ← → change it, Enter saves",
               "it (Touch ID, on your Mac), Esc goes back to the list of views."]
        let rows: [(String, String)] = [
            ("Access", "Read only or Off. Off ends the session."),
            ("CLI unlock lasts", list(CLIUnlockDuration.allCases.map(\.title))),
            ("Lock Finances after", list(AppLockAfter.allCases.map(\.label))),
            ("Save CLI questions", "On or Off: whether questions asked here go into Ask history"),
        ]
        let width = rows.map(\.0.count).max() ?? 0
        let table = rows.map { "  " + $0.0.padding(toLength: width + 2, withPad: " ", startingAt: 0) + $0.1 }
        return (["Usage: /settings", ""] + opens + [""] + table + [
            "",
            "Only Finances › Settings turns Access on. With CLI unlock lasts Off,",
            "reading and asking need no Touch ID; a change still does.",
        ]).joined(separator: "\n")
    }
}
