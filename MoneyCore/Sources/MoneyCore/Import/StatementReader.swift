import Foundation

/// Reads CSV and PDF bank statements: draft layout detection, saved-template parsing, template learning, balance checks.
public enum StatementReader {
    /// First pass with no template: detect the layout and return a draft template (name "", accountID nil) and the rows it finds. nil when no transaction rows can be found.
    public static func draft(_ source: ImportSource, today: DayKey) -> (template: StatementTemplate, rows: [ParsedRow])? {
        switch source {
        case .csv(let rows): CSVEngine.draft(rows, today: today)
        case .pdf(let lines): PDFEngine.draft(lines, today: today)
        }
    }

    /// Parse with a saved template.
    public static func parse(_ source: ImportSource, with template: StatementTemplate, today: DayKey) -> [ParsedRow] {
        guard template.kind == source.kind else { return [] }
        switch source {
        case .csv(let rows): return CSVEngine.parse(rows, template: template, today: today)
        case .pdf(let lines): return PDFEngine.parse(lines, template: template, today: today)
        }
    }

    /// The saved template whose kind matches and whose markers all appear in the file (case-insensitive); the one with most markers wins. nil if none.
    public static func match(_ source: ImportSource, templates: [StatementTemplate]) -> StatementTemplate? {
        let text: String
        switch source {
        case .csv(let rows): text = rows.map { $0.joined(separator: " ") }.joined(separator: "\n").lowercased()
        case .pdf(let lines): text = lines.map(\.text).joined(separator: "\n").lowercased()
        }
        let normalized = StatementText.collapse(text)
        var best: StatementTemplate?
        for t in templates where t.kind == source.kind && !t.markers.isEmpty {
            let ok = t.markers.allSatisfy { m in
                let k = StatementText.collapse(m).lowercased()
                return text.contains(k) || normalized.contains(k)
            }
            if ok, t.markers.count > (best?.markers.count ?? -1) { best = t }
        }
        return best
    }

    /// Adjust `draft` so that each confirmed sample's row parses exactly to the confirmed day, description and amount (sign included). Returns the template named `name`, or nil if no consistent layout explains the samples.
    public static func learn(_ source: ImportSource, draft: StatementTemplate, samples: [ConfirmedSample], name: String, today: DayKey) -> StatementTemplate? {
        guard draft.kind == source.kind else { return nil }
        switch source {
        case .csv(let rows): return CSVEngine.learn(rows, draft: draft, samples: samples, name: name, today: today)
        case .pdf(let lines): return PDFEngine.learn(lines, draft: draft, samples: samples, name: name, today: today)
        }
    }

    /// The raw text a row came from (CSV cells joined with " · ", or the PDF line text plus any wrapped continuation lines), for showing next to the parsed fields.
    public static func sourceText(_ source: ImportSource, rowID: Int) -> String {
        switch source {
        case .csv(let rows):
            guard rowID >= 0, rowID < rows.count else { return "" }
            return rows[rowID].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .map { StatementText.collapse($0) }.joined(separator: " · ")
        case .pdf(let lines):
            return PDFEngine.sourceText(lines, rowID: rowID)
        }
    }

    /// Opening and closing balances printed on the statement, or the first/last running balance for CSV with a balance column. Either may be nil.
    public static func statementBalances(_ source: ImportSource, rows: [ParsedRow]) -> (opening: Cents?, closing: Cents?) {
        BalanceEngine.statementBalances(source, rows: rows)
    }

    /// Opening + transactions = closing. `owed` is true for credit cards (closing = opening + sum(amountCents)); false for bank accounts (closing = opening - sum(amountCents)). Within 1 cent matches.
    public static func checkBalances(rows: [ParsedRow], opening: Cents?, closing: Cents?, owed: Bool) -> BalanceCheckResult {
        BalanceEngine.check(rows: rows, opening: opening, closing: closing, owed: owed)
    }
}
