// How the app builds the answer it sends `finances ask`: who answered, and the CSV text of an export.
import Foundation

extension CLIAnswer {
    /// The answer `finances ask` gets for an Ask answer, in its words alone (`AskAnswer.textAlone`): no list of places
    /// to review is shown under it, and its follow-up questions go in `followUps`. Nil when nothing could answer: "couldn't answer" goes back as an error,
    /// not an answer, so nothing reads it as worked out. `files` is empty; the request handler adds them when the
    /// request asks.
    public init?(question: String, answer a: AskAnswer, demo: Bool) {
        guard let by = a.provenance.answeredBy else { return nil }
        self.init(demo: demo, question: question, answer: a.textAlone, answeredBy: by,
                  sources: a.sources.map { CLISource(title: $0.title, detail: $0.detail, value: $0.value) },
                  followUps: a.followUps,
                  exports: a.exports.map { CLIExportNote(title: $0.title, format: $0.request.format.rawValue) },
                  files: [], note: a.note)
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

extension AskAnswer.Provenance {
    /// Who answered, as `finances ask` says it (`CLIAnswer.answeredBy`): "apple" for Apple Intelligence,
    /// "ollama:<model>" for the person's own model, "computed" for an answer worked out from the numbers without a
    /// model (a chart, a file, the keyword reading, small talk), and "help" for Finances' help text. Nil when nothing
    /// could answer.
    public var answeredBy: String? {
        switch self {
        case .appleModel: "apple"
        case .localModel(let model): "ollama:" + model
        case .computed, .fallback, .smallTalk: "computed"
        case .unanswered(let help): help ? "help" : nil
        }
    }
}
