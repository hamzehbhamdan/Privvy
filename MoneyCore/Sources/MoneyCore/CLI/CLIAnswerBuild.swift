// How the app builds the answer it sends `finances ask`: who answered, and the CSV text of an export.
import Foundation

extension CLIAnswer {
    /// Who answered, in `answeredBy`:
    /// - `helpText`: nothing could answer, and the answer is Finances' help text: "help", whatever else is set.
    /// - `ollamaModel`, the person's own model, when it answered: "ollama:<model>".
    /// - `computedDirectly`, an answer worked out from the numbers without a model: "computed".
    /// - anything else came from Apple Intelligence: "apple".
    /// `files` is empty unless the request asked.
    public static func make(question: String, answer: String, ollamaModel: String?, computedDirectly: Bool,
                            helpText: Bool = false, sources: [CLISource], followUps: [String],
                            exports: [CLIExportNote], files: [CLIExportFile], note: String?, demo: Bool) -> CLIAnswer {
        let by = helpText ? "help" : ollamaModel.map { "ollama:" + $0 } ?? (computedDirectly ? "computed" : "apple")
        return CLIAnswer(demo: demo, question: question, answer: answer, answeredBy: by, sources: sources,
                         followUps: followUps, exports: exports, files: files, note: note)
    }

    /// One export table as CSV text (no byte-order mark; the writer guards formulas). Control characters in text
    /// cells become spaces, as everywhere the tool prints text; CR and LF stay, and the writer quotes them.
    public static func csv(for table: ExportTable) -> String {
        var safe = table
        safe.rows = table.rows.map { row in
            row.map { cell -> ExportCell in
                if case .text(let s) = cell { return .text(CLIText.safe(s, keep: ["\r", "\n"])) }
                return cell
            }
        }
        return CSVWriter.text(safe)
    }
}
