import Foundation
import SwiftData

/// One budget per month. Lines and notes are stored as JSON blobs keyed by category id.
@Model
public final class BudgetMonthModel {
    @Attribute(.unique) public var month: String = ""
    public var linesData: Data = Data()
    public var notesData: Data = Data()
    public var savingsGoalCents: Int64 = 0
    public var createdByRaw: String = BudgetCreator.user.rawValue

    public init(from d: BudgetPlan) {
        month = d.month.string
        update(from: d)
    }

    public func update(from d: BudgetPlan) {
        let lines = Dictionary(uniqueKeysWithValues: d.lines.map { ($0.key.rawValue, $0.value) })
        let notes = Dictionary(uniqueKeysWithValues: d.notes.map { ($0.key.rawValue, $0.value) })
        linesData = (try? JSONEncoder().encode(lines)) ?? Data()
        notesData = (try? JSONEncoder().encode(notes)) ?? Data()
        savingsGoalCents = d.savingsGoalCents
        createdByRaw = d.createdBy.rawValue
    }

    public var domain: BudgetPlan {
        let lines = (try? JSONDecoder().decode([String: Int64].self, from: linesData)) ?? [:]
        let notes = (try? JSONDecoder().decode([String: String].self, from: notesData)) ?? [:]
        return BudgetPlan(month: MonthKey(string: month) ?? MonthKey(year: 1970, month: 1),
                          lines: Dictionary(uniqueKeysWithValues: lines.map { (CategoryID($0.key), $0.value) }),
                          notes: Dictionary(uniqueKeysWithValues: notes.map { (CategoryID($0.key), $0.value) }),
                          savingsGoalCents: savingsGoalCents, createdBy: BudgetCreator(rawValue: createdByRaw) ?? .user)
    }
}
