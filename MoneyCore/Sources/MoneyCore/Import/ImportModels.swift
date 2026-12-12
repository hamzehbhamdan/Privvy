import Foundation

// Statement import: CSV and PDF files the user brings in for banks Plaid can't reach (for example a UK bank).
// Everything here is pure and runs on the phone. The app turns files into `ImportSource`; this module finds
// transactions, learns per-bank templates from two confirmed rows, checks balances and drops duplicates.

/// One word on a PDF page (from PDFKit text or Vision OCR). `x` and `width` are fractions of the page width (0...1).
public struct TextWord: Hashable, Sendable, Codable {
    public var text: String
    public var x: Double
    public var width: Double
    public init(text: String, x: Double, width: Double) { self.text = text; self.x = x; self.width = width }
    public var maxX: Double { x + width }
}

/// A visual line of a PDF page, words left to right. `y` is a fraction of page height from the top.
public struct TextLine: Hashable, Sendable, Codable {
    public var page: Int
    public var y: Double
    public var words: [TextWord]
    public init(page: Int, y: Double, words: [TextWord]) { self.page = page; self.y = y; self.words = words }
    public var text: String { words.map(\.text).joined(separator: " ") }
}

/// What the app read from a file.
public enum ImportSource: Hashable, Sendable {
    /// CSV cells, header row included, in file order.
    case csv(rows: [[String]])
    /// PDF lines in reading order (page, then top to bottom).
    case pdf(lines: [TextLine])

    public var kind: StatementTemplate.Kind {
        switch self { case .csv: .csv; case .pdf: .pdf }
    }
}

/// A transaction read from a statement, before it becomes a `Transaction`.
public struct ParsedRow: Hashable, Sendable, Identifiable {
    /// Index of the CSV row or PDF line it starts on. Stable for one source.
    public var id: Int
    public var day: DayKey
    public var description: String
    /// Plaid sign: positive = money leaves the account.
    public var amountCents: Cents
    /// Running balance printed on the row, when the statement has one.
    public var balanceCents: Cents?
    /// PDF page (0-based) for showing where it came from; nil for CSV.
    public var page: Int?

    public init(id: Int, day: DayKey, description: String, amountCents: Cents, balanceCents: Cents? = nil, page: Int? = nil) {
        self.id = id
        self.day = day
        self.description = description
        self.amountCents = amountCents
        self.balanceCents = balanceCents
        self.page = page
    }
}

/// How money in and money out are written.
public enum AmountStyle: String, Hashable, Sendable, Codable {
    /// One amount column; a minus sign (or parentheses) means money out.
    case minusIsOut
    /// One amount column; a minus sign means money in (card statements often do this).
    case minusIsIn
    /// Separate "paid out" and "paid in" columns.
    case separateColumns
    /// One column with a CR or DR marker (CR = money in).
    case crDr
}

/// A horizontal band of a PDF page, as fractions of page width.
public struct ColumnBand: Hashable, Sendable, Codable {
    public var minX: Double
    public var maxX: Double
    public init(minX: Double, maxX: Double) { self.minX = minX; self.maxX = maxX }
}

/// How to read one bank's statements, learned once from two confirmed rows and saved under a name.
public struct StatementTemplate: Identifiable, Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable { case csv, pdf }

    public struct CSVMapping: Hashable, Sendable, Codable {
        /// Column indexes. The header row is matched by `headers` (lowercased, trimmed).
        public var headers: [String]
        public var date: Int
        public var description: [Int]
        public var amount: Int?
        public var paidOut: Int?
        public var paidIn: Int?
        public var balance: Int?
        public init(headers: [String], date: Int, description: [Int], amount: Int? = nil, paidOut: Int? = nil,
                    paidIn: Int? = nil, balance: Int? = nil) {
            self.headers = headers; self.date = date; self.description = description; self.amount = amount
            self.paidOut = paidOut; self.paidIn = paidIn; self.balance = balance
        }
    }

    public struct PDFMapping: Hashable, Sendable, Codable {
        public var date: ColumnBand
        public var description: ColumnBand
        public var amount: ColumnBand?
        public var paidOut: ColumnBand?
        public var paidIn: ColumnBand?
        public var balance: ColumnBand?
        /// Lines containing any of these (lowercased) are never rows: "balance brought forward", page totals.
        public var skipPhrases: [String]
        /// A line with no date and only description text continues the previous row's description.
        public var joinWrappedLines: Bool
        public init(date: ColumnBand, description: ColumnBand, amount: ColumnBand? = nil, paidOut: ColumnBand? = nil,
                    paidIn: ColumnBand? = nil, balance: ColumnBand? = nil, skipPhrases: [String] = [],
                    joinWrappedLines: Bool = true) {
            self.date = date; self.description = description; self.amount = amount; self.paidOut = paidOut
            self.paidIn = paidIn; self.balance = balance; self.skipPhrases = skipPhrases; self.joinWrappedLines = joinWrappedLines
        }
    }

    public var id: UUID
    /// The user's name for it, for example "Northwind Bank Checking".
    public var name: String
    public var kind: Kind
    /// Lowercased phrases that appear in every statement of this kind (bank name, column headers). Used to match.
    public var markers: [String]
    /// Date pattern as written, for example "dd MMM yy", "MM/dd/yyyy", "dd MMM" (no year).
    public var dateFormat: String
    public var amountStyle: AmountStyle
    public var csv: CSVMapping?
    public var pdf: PDFMapping?
    /// The account imports from this template go to, once chosen.
    public var accountID: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, kind: Kind, markers: [String], dateFormat: String, amountStyle: AmountStyle,
                csv: CSVMapping? = nil, pdf: PDFMapping? = nil, accountID: String? = nil, createdAt: Date = Date()) {
        self.id = id; self.name = name; self.kind = kind; self.markers = markers; self.dateFormat = dateFormat
        self.amountStyle = amountStyle; self.csv = csv; self.pdf = pdf; self.accountID = accountID; self.createdAt = createdAt
    }
}

/// A row the user checked against the statement: the fields as they should be.
public struct ConfirmedSample: Hashable, Sendable {
    /// The `ParsedRow.id` (CSV row or PDF line index) it came from.
    public var rowID: Int
    public var day: DayKey
    public var description: String
    /// Plaid sign: positive = money out.
    public var amountCents: Cents
    public init(rowID: Int, day: DayKey, description: String, amountCents: Cents) {
        self.rowID = rowID; self.day = day; self.description = description; self.amountCents = amountCents
    }
}

/// Opening + transactions = closing, when the statement prints both balances.
public struct BalanceCheckResult: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        /// Within a cent.
        case matches
        /// Off by `diffCents` (computed closing minus printed closing). `firstBadRowID` is the first row whose
        /// printed running balance disagrees, when the statement has running balances.
        case mismatch(diffCents: Cents, firstBadRowID: Int?)
        /// The statement doesn't print both balances, so nothing to check.
        case unavailable
    }
    public var status: Status
    public var openingCents: Cents?
    public var closingCents: Cents?
    public init(status: Status, openingCents: Cents?, closingCents: Cents?) {
        self.status = status; self.openingCents = openingCents; self.closingCents = closingCents
    }
}

extension Item {
    /// Items for statement imports use ids starting with this; they have no Plaid token and never sync.
    public static let importPrefix = "import:"
    public var isImported: Bool { Self.isImported(id) }
    public static func isImported(_ itemID: String) -> Bool { itemID.hasPrefix(importPrefix) }
}
