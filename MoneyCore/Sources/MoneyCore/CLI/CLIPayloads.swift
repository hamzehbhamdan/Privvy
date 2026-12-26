// The data each `privvy` op returns. Money is Int64 cents in fields ending `Cents`; days are `yyyy-MM-dd` strings and
// instants are ISO 8601 strings, so the codec needs no date handling. JSON field names are these Swift names.
import Foundation

public struct CLIStatus: Codable, Sendable, Equatable {
    /// "real" or "test".
    public var profile: String
    public var demo: Bool
    public var cliLocked: Bool
    /// Nil when locked, or when Touch ID is off for the command line.
    public var unlockedUntil: String?
    /// "off" or "read".
    public var access: String
    public var unlockFor: String
    public var lockAfter: String
    public var saveQuestions: Bool
    /// "off", "icloud" or "nearby".
    public var syncMode: String
    public var lastSyncWithIPhone: String?
    /// "apple" or "ollama:<model>".
    public var engine: String

    public init(profile: String, demo: Bool, cliLocked: Bool, unlockedUntil: String?, access: String, unlockFor: String,
                lockAfter: String, saveQuestions: Bool, syncMode: String, lastSyncWithIPhone: String?, engine: String) {
        self.profile = profile; self.demo = demo; self.cliLocked = cliLocked; self.unlockedUntil = unlockedUntil
        self.access = access; self.unlockFor = unlockFor; self.lockAfter = lockAfter
        self.saveQuestions = saveQuestions; self.syncMode = syncMode; self.lastSyncWithIPhone = lastSyncWithIPhone
        self.engine = engine
    }
}

public struct CLIUpcoming: Codable, Sendable, Equatable {
    public var day: String
    public var title: String
    public var amountCents: Int64
    public var kind: String

    public init(day: String, title: String, amountCents: Int64, kind: String) {
        self.day = day; self.title = title; self.amountCents = amountCents; self.kind = kind
    }
}

public struct CLISummary: Codable, Sendable, Equatable {
    public var demo: Bool
    public var asOf: String
    public var netWorthCents: Int64
    /// All spending this month so far, every category (not only the budgeted ones).
    public var monthSpentCents: Int64
    public var budgetPlanCents: Int64?
    /// The budget's Free to spend: the plan, less what's spent and the bills still due.
    public var freeToSpendCents: Int64?
    public var budgetStatus: String?
    /// The next 7 days.
    public var upcoming: [CLIUpcoming]
    public var lastSyncWithIPhone: String?

    public init(demo: Bool, asOf: String, netWorthCents: Int64, monthSpentCents: Int64, budgetPlanCents: Int64?,
                freeToSpendCents: Int64?, budgetStatus: String?, upcoming: [CLIUpcoming], lastSyncWithIPhone: String?) {
        self.demo = demo; self.asOf = asOf; self.netWorthCents = netWorthCents; self.monthSpentCents = monthSpentCents
        self.budgetPlanCents = budgetPlanCents; self.freeToSpendCents = freeToSpendCents
        self.budgetStatus = budgetStatus; self.upcoming = upcoming; self.lastSyncWithIPhone = lastSyncWithIPhone
    }
}

public struct CLIAccount: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var institution: String
    public var kind: String
    public var subtype: String?
    /// The last 4 digits only.
    public var mask: String?
    public var balanceCents: Int64?
    public var availableCents: Int64?
    public var limitCents: Int64?
    public var currency: String
    public var includeInNetWorth: Bool
    public var hidden: Bool
    public var balanceAsOf: String?

    public init(id: String, name: String, institution: String, kind: String, subtype: String?, mask: String?,
                balanceCents: Int64?, availableCents: Int64?, limitCents: Int64?, currency: String,
                includeInNetWorth: Bool, hidden: Bool, balanceAsOf: String?) {
        self.id = id; self.name = name; self.institution = institution; self.kind = kind; self.subtype = subtype
        self.mask = mask; self.balanceCents = balanceCents; self.availableCents = availableCents
        self.limitCents = limitCents; self.currency = currency; self.includeInNetWorth = includeInNetWorth
        self.hidden = hidden; self.balanceAsOf = balanceAsOf
    }
}

public struct CLIAccounts: Codable, Sendable, Equatable {
    public var demo: Bool
    public var accounts: [CLIAccount]
    public var assetsCents: Int64
    public var debtsCents: Int64
    public var netWorthCents: Int64

    public init(demo: Bool, accounts: [CLIAccount], assetsCents: Int64, debtsCents: Int64, netWorthCents: Int64) {
        self.demo = demo; self.accounts = accounts; self.assetsCents = assetsCents; self.debtsCents = debtsCents
        self.netWorthCents = netWorthCents
    }
}

public struct CLITransaction: Codable, Sendable, Equatable {
    public var id: String
    public var day: String
    public var account: String
    public var accountID: String
    public var merchant: String
    public var name: String
    /// Negative for money out, positive for money in, as in the app's export.
    public var amountCents: Int64
    public var category: String
    public var categoryID: String
    public var pending: Bool
    public var note: String?

    public init(id: String, day: String, account: String, accountID: String, merchant: String, name: String,
                amountCents: Int64, category: String, categoryID: String, pending: Bool, note: String?) {
        self.id = id; self.day = day; self.account = account; self.accountID = accountID; self.merchant = merchant
        self.name = name; self.amountCents = amountCents; self.category = category; self.categoryID = categoryID
        self.pending = pending; self.note = note
    }
}

public struct CLITransactions: Codable, Sendable, Equatable {
    public var demo: Bool
    /// The first and last day the matches cover: the period asked for, else the oldest match to today.
    public var from: String
    public var to: String
    /// The rows returned in `transactions`.
    public var count: Int
    /// Every transaction that matched, of which `count` are returned (the newest first).
    public var matched: Int
    /// True when fewer rows are returned than matched.
    public var truncated: Bool
    /// The totals of every match, not just the rows returned.
    public var spendingCents: Int64
    public var incomeCents: Int64
    public var transactions: [CLITransaction]

    public init(demo: Bool, from: String, to: String, count: Int, matched: Int, truncated: Bool, spendingCents: Int64,
                incomeCents: Int64, transactions: [CLITransaction]) {
        self.demo = demo; self.from = from; self.to = to; self.count = count; self.matched = matched
        self.truncated = truncated; self.spendingCents = spendingCents; self.incomeCents = incomeCents
        self.transactions = transactions
    }
}

public struct CLISpendingRow: Codable, Sendable, Equatable {
    public var key: String
    public var name: String
    public var cents: Int64
    public var previousCents: Int64
    public var changeCents: Int64

    public init(key: String, name: String, cents: Int64, previousCents: Int64, changeCents: Int64) {
        self.key = key; self.name = name; self.cents = cents; self.previousCents = previousCents
        self.changeCents = changeCents
    }
}

public struct CLISpending: Codable, Sendable, Equatable {
    public var demo: Bool
    public var month: String
    /// "category" or "merchant".
    public var by: String
    public var totalCents: Int64
    public var previousTotalCents: Int64
    public var rows: [CLISpendingRow]

    public init(demo: Bool, month: String, by: String, totalCents: Int64, previousTotalCents: Int64,
                rows: [CLISpendingRow]) {
        self.demo = demo; self.month = month; self.by = by; self.totalCents = totalCents
        self.previousTotalCents = previousTotalCents; self.rows = rows
    }
}

public struct CLIBudgetLine: Codable, Sendable, Equatable {
    public var category: String
    public var targetCents: Int64
    public var spentCents: Int64
    public var leftCents: Int64
    public var projectedCents: Int64
    public var status: String
    public var roomPerDayCents: Int64

    public init(category: String, targetCents: Int64, spentCents: Int64, leftCents: Int64, projectedCents: Int64,
                status: String, roomPerDayCents: Int64) {
        self.category = category; self.targetCents = targetCents; self.spentCents = spentCents
        self.leftCents = leftCents; self.projectedCents = projectedCents; self.status = status
        self.roomPerDayCents = roomPerDayCents
    }
}

public struct CLIBudget: Codable, Sendable, Equatable {
    public var demo: Bool
    public var month: String
    public var planCents: Int64
    public var spentCents: Int64
    public var billsDueCents: Int64
    public var freeToSpendCents: Int64
    public var safePerDayCents: Int64
    public var status: String
    public var daysLeft: Int
    public var lines: [CLIBudgetLine]

    public init(demo: Bool, month: String, planCents: Int64, spentCents: Int64, billsDueCents: Int64,
                freeToSpendCents: Int64, safePerDayCents: Int64, status: String, daysLeft: Int,
                lines: [CLIBudgetLine]) {
        self.demo = demo; self.month = month; self.planCents = planCents; self.spentCents = spentCents
        self.billsDueCents = billsDueCents; self.freeToSpendCents = freeToSpendCents
        self.safePerDayCents = safePerDayCents; self.status = status; self.daysLeft = daysLeft; self.lines = lines
    }
}

public struct CLIBill: Codable, Sendable, Equatable {
    public var merchant: String
    public var category: String
    public var cadence: String
    public var typicalCents: Int64
    public var nextDay: String?
    public var subscription: Bool
    public var amountVaries: Bool

    public init(merchant: String, category: String, cadence: String, typicalCents: Int64, nextDay: String?,
                subscription: Bool, amountVaries: Bool) {
        self.merchant = merchant; self.category = category; self.cadence = cadence; self.typicalCents = typicalCents
        self.nextDay = nextDay; self.subscription = subscription; self.amountVaries = amountVaries
    }
}

public struct CLIBills: Codable, Sendable, Equatable {
    public var demo: Bool
    public var bills: [CLIBill]

    public init(demo: Bool, bills: [CLIBill]) {
        self.demo = demo; self.bills = bills
    }
}

public struct CLINetWorthChange: Codable, Sendable, Equatable {
    public var range: String
    public var startDay: String
    public var startCents: Int64
    public var endCents: Int64
    public var deltaCents: Int64

    public init(range: String, startDay: String, startCents: Int64, endCents: Int64, deltaCents: Int64) {
        self.range = range; self.startDay = startDay; self.startCents = startCents; self.endCents = endCents
        self.deltaCents = deltaCents
    }
}

public struct CLIDayValue: Codable, Sendable, Equatable {
    public var day: String
    public var cents: Int64

    public init(day: String, cents: Int64) {
        self.day = day; self.cents = cents
    }
}

/// Net worth in Home's groups (`NetWorthParts`).
public struct CLINetWorth: Codable, Sendable, Equatable {
    public var demo: Bool
    public var netWorthCents: Int64
    /// Checking: bank accounts other than savings.
    public var checkingCents: Int64
    /// Savings, money market and CDs.
    public var savingsCents: Int64
    /// Other assets: manual assets and accounts of kind other. The name is kept for scripts that read it.
    public var cashCents: Int64
    public var investmentsCents: Int64
    /// Credit cards and loans.
    public var owedCents: Int64
    public var change: CLINetWorthChange?
    public var history: [CLIDayValue]?

    public init(demo: Bool, netWorthCents: Int64, checkingCents: Int64, savingsCents: Int64, cashCents: Int64,
                investmentsCents: Int64, owedCents: Int64, change: CLINetWorthChange?, history: [CLIDayValue]?) {
        self.demo = demo; self.netWorthCents = netWorthCents; self.checkingCents = checkingCents
        self.savingsCents = savingsCents; self.cashCents = cashCents; self.investmentsCents = investmentsCents
        self.owedCents = owedCents; self.change = change; self.history = history
    }
}

public struct CLIMonthFlow: Codable, Sendable, Equatable {
    public var month: String
    public var incomeCents: Int64
    public var spendingCents: Int64
    public var netCents: Int64

    public init(month: String, incomeCents: Int64, spendingCents: Int64, netCents: Int64) {
        self.month = month; self.incomeCents = incomeCents; self.spendingCents = spendingCents; self.netCents = netCents
    }
}

public struct CLICashFlow: Codable, Sendable, Equatable {
    public var demo: Bool
    public var months: [CLIMonthFlow]

    public init(demo: Bool, months: [CLIMonthFlow]) {
        self.demo = demo; self.months = months
    }
}

public struct CLIHolding: Codable, Sendable, Equatable {
    public var account: String
    public var ticker: String?
    public var name: String
    /// A String, to keep a Decimal exact. Nil when the bank left it out, as are the price and value.
    public var quantity: String?
    public var priceCents: Int64?
    public var valueCents: Int64?
    public var costBasisCents: Int64?
    public var gainCents: Int64?

    public init(account: String, ticker: String?, name: String, quantity: String?, priceCents: Int64?,
                valueCents: Int64?, costBasisCents: Int64?, gainCents: Int64?) {
        self.account = account; self.ticker = ticker; self.name = name; self.quantity = quantity
        self.priceCents = priceCents; self.valueCents = valueCents; self.costBasisCents = costBasisCents
        self.gainCents = gainCents
    }
}

public struct CLIInvestments: Codable, Sendable, Equatable {
    public var demo: Bool
    public var totalCents: Int64
    public var holdings: [CLIHolding]
    public var returnPercent: Double?
    public var returnRange: String?

    public init(demo: Bool, totalCents: Int64, holdings: [CLIHolding], returnPercent: Double?, returnRange: String?) {
        self.demo = demo; self.totalCents = totalCents; self.holdings = holdings
        self.returnPercent = returnPercent; self.returnRange = returnRange
    }
}

public struct CLISource: Codable, Sendable, Equatable {
    public var title: String
    public var detail: String
    public var value: String?

    public init(title: String, detail: String, value: String?) {
        self.title = title; self.detail = detail; self.value = value
    }
}

public struct CLIExportNote: Codable, Sendable, Equatable {
    public var title: String
    public var format: String

    public init(title: String, format: String) {
        self.title = title; self.format = format
    }
}

public struct CLIExportFile: Codable, Sendable, Equatable {
    public var title: String
    public var filename: String
    public var csv: String

    public init(title: String, filename: String, csv: String) {
        self.title = title; self.filename = filename; self.csv = csv
    }
}

public struct CLIAnswer: Codable, Sendable, Equatable {
    public var demo: Bool
    public var question: String
    public var answer: String
    /// Who answered: "apple" (Apple Intelligence), "ollama:<model>" (the person's own model), "computed" (worked out
    /// from the numbers without a model) or "help" (Privvy's help text: nothing could answer the question).
    public var answeredBy: String
    public var sources: [CLISource]
    public var followUps: [String]
    public var exports: [CLIExportNote]
    /// Empty unless the request set `wantFiles`.
    public var files: [CLIExportFile]
    public var note: String?

    public init(demo: Bool, question: String, answer: String, answeredBy: String, sources: [CLISource],
                followUps: [String], exports: [CLIExportNote], files: [CLIExportFile], note: String?) {
        self.demo = demo; self.question = question; self.answer = answer; self.answeredBy = answeredBy
        self.sources = sources; self.followUps = followUps; self.exports = exports; self.files = files
        self.note = note
    }
}

public struct CLISettings: Codable, Sendable, Equatable {
    public var access: String
    public var unlockFor: String
    public var lockAfter: String
    public var saveQuestions: Bool

    public init(access: String, unlockFor: String, lockAfter: String, saveQuestions: Bool) {
        self.access = access; self.unlockFor = unlockFor; self.lockAfter = lockAfter
        self.saveQuestions = saveQuestions
    }
}

public struct CLIUnlocked: Codable, Sendable, Equatable {
    public var unlockedUntil: String?
    /// True only when Touch ID is off for the command line (nothing to unlock); omitted from JSON otherwise.
    public var touchIDOff: Bool?

    public init(unlockedUntil: String?, touchIDOff: Bool? = nil) {
        self.unlockedUntil = unlockedUntil; self.touchIDOff = touchIDOff
    }
}

public struct CLILocked: Codable, Sendable, Equatable {
    /// True only when Touch ID is off for the command line (so `lock` leaves it open); omitted from JSON otherwise.
    public var touchIDOff: Bool?

    public init(touchIDOff: Bool? = nil) {
        self.touchIDOff = touchIDOff
    }
}
