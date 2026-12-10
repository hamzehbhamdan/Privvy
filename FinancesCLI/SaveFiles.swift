// `--save DIR`: the app sends each export's CSV text with the answer, and this tool, not the app, writes the files.
// The folder must already exist, a name can't leave it, and nothing that's already there is ever overwritten.
import Darwin
import Foundation
import MoneyCore

enum SaveFiles {
    /// Ends the program with "No folder at DIR." unless `dir` is nil or an existing folder. Never makes one.
    static func requireFolder(_ dir: String?, json: Bool) {
        guard let dir else { return }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isFolder), isFolder.boolValue else {
            fail(.other, "No folder at \(dir).", json: json)
        }
    }

    /// The answer as it's printed: the files' text never is (with `--save` they're saved instead). Printed as text with
    /// `--save`, it leaves out the files it offers too, as the "Saved …" lines that follow say what became of them,
    /// and "run again with --save DIR" would be wrong; JSON keeps the list.
    static func printable(_ answer: CLIAnswer, saving: Bool, output: CLIOutput) -> CLIAnswer {
        var shown = answer
        shown.files = []
        if saving, output != .json { shown.exports = [] }
        return shown
    }

    /// Writes each file into `dir` and says so on stderr (stdout stays the answer). Returns false if a file couldn't
    /// be written for a reason other than the name being taken.
    static func save(_ answer: CLIAnswer, into dir: String) -> Bool {
        var ok = true
        var toldExcel: Set<String> = []
        let excelTitles = Set(answer.exports.filter { $0.format == "excel" }.map(\.title))
        let folder = dir.count > 1 && dir.hasSuffix("/") ? String(dir.dropLast()) : dir
        for file in answer.files {
            if excelTitles.contains(file.title), toldExcel.insert(file.title).inserted {
                writeErr("\(CLIText.safe(file.title, keep: [])) was asked for as Excel; saved as CSV.\n")
            }
            guard let name = CLIText.safeFileName(file.filename) else {
                writeErr("Didn't save \(CLIText.safe(file.title, keep: [])): Finances sent a file name that isn't allowed.\n")
                ok = false
                continue
            }
            let path = folder + "/" + name
            // O_EXCL: never replaces a file, and never follows a link that's already at that name.
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else {
                if errno == EEXIST {
                    writeErr("Didn't save \(name): a file with that name is already there.\n")
                } else {
                    writeErr("Didn't save \(name): \(String(cString: strerror(errno))).\n")
                    ok = false
                }
                continue
            }
            let written = writeFile(fd, file.csv)
            close(fd)
            if written {
                writeErr("Saved \(path) (not encrypted).\n")
            } else {
                writeErr("Couldn't finish saving \(path); the file may be incomplete.\n")
                ok = false
            }
        }
        return ok
    }

    private static func writeFile(_ fd: Int32, _ text: String) -> Bool {
        writeAll(fd, text)
    }
}
