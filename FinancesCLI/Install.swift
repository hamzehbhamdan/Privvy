// `finances install`: links `<dir>/finances` to this copy, so the command works from any terminal. It never deletes or
// overwrites anything. Every path it prints goes through `CLIText.safe`, as a name can hold control characters.
import Foundation
import MoneyCore

enum Install {
    static func run(to directory: String?) -> Never {
        let fm = FileManager.default
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            installFail("Couldn't find where this copy of finances is.")
        }
        // Only the copy inside Finances.app is linked: a loose copy couldn't start the app, and would be left behind
        // when the app moves or updates.
        guard Launcher.enclosingApp() != nil else {
            installFail("This copy of finances isn't inside Finances.app. Run `finances install` from "
                + "Finances.app/Contents/Helpers/finances.")
        }
        let dir = URL(fileURLWithPath: NSString(string: directory ?? "~/.local/bin").expandingTildeInPath).standardizedFileURL
        let link = dir.appendingPathComponent("finances")

        // `attributesOfItem` doesn't follow links, so a dangling link still counts as something that's there.
        if (try? fm.attributesOfItem(atPath: link.path)) != nil {
            if let target = try? fm.destinationOfSymbolicLink(atPath: link.path) {
                let resolved = URL(fileURLWithPath: target, relativeTo: dir).resolvingSymlinksInPath()
                if resolved.path == executable.path {
                    writeOut(safe("Already installed: \(link.path) -> \(executable.path)") + "\n")
                    printPathHint(dir)
                    exit(0)
                }
                installFail("\(link.path) already exists and points to \(target). Nothing was changed.")
            }
            installFail("\(link.path) already exists and isn't a link to this copy. Nothing was changed.")
        }

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: link, withDestinationURL: executable)
        } catch {
            installFail("Couldn't create \(link.path): \(error.localizedDescription)")
        }
        writeOut(safe("Installed: \(link.path) -> \(executable.path)") + "\n")
        printPathHint(dir)
        exit(0)
    }

    private static func printPathHint(_ dir: URL) {
        let entries = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map {
            URL(fileURLWithPath: String($0)).standardizedFileURL.path
        }
        guard !entries.contains(dir.path) else { return }
        let shell = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "").lastPathComponent
        let file = switch shell {
        case "zsh": "~/.zshrc"
        case "bash": "~/.bash_profile"
        default: "your shell's startup file"
        }
        writeOut(safe("\(dir.path) isn't on your PATH. Add this line to \(file), then open a new terminal:") + "\n")
        writeOut(safe("export PATH=\"\(dir.path):$PATH\"") + "\n")
    }

    /// One line of output with no control characters, so a path can't move the cursor or end the line early.
    private static func safe(_ line: String) -> String { CLIText.safe(line, keep: []) }

    private static func installFail(_ message: String) -> Never {
        writeErr("finances: " + safe(message) + "\n")
        exit(1)
    }
}
