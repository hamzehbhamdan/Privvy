// The CLI's CSV goes through the app's CSVWriter (RFC 4180, CRLF, formula guard); this only builds the table.
import Foundation

enum CLICSV {
    /// `dataset` only labels the table; the writer doesn't use it.
    static func render(_ dataset: ExportRequest.Dataset, header: [String], rows: [[ExportCell]]) -> String {
        let safeRows = rows.map { row in
            row.map { cell -> ExportCell in
                // CR and LF stay: CSVWriter quotes them. Every other control character goes.
                if case .text(let s) = cell { return .text(CLIText.safe(s, keep: ["\r", "\n"])) }
                return cell
            }
        }
        return CSVWriter.text(ExportTable(dataset: dataset,
                                          columns: header.map { .init(title: $0, width: max($0.count, 10)) },
                                          rows: safeRows))
    }

    static func money(_ cents: Int64?) -> ExportCell {
        cents.map { .money($0) } ?? .empty
    }

    static func text(_ s: String?) -> ExportCell {
        guard let s, !s.isEmpty else { return .empty }
        return .text(s)
    }
}
