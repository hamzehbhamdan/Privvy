// How the app builds the CSV text of an export file for `finances ask`.
import Foundation

extension CLIAnswer {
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
