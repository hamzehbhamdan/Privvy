import Foundation
@testable import MoneyCore

/// Synthetic-data builders shared by the spending tests.
enum Fx {
    nonisolated(unsafe) static var counter = 0

    static func txn(_ id: String = "", _ day: DayKey, _ cents: Cents, account: String = "chk", name: String = "Test Merchant",
                    merchant: String? = nil, category: CategoryID? = nil, detailed: String? = nil, primary: String? = nil,
                    pending: Bool = false, pair: String? = nil) -> Transaction {
        counter += 1
        return Transaction(id: id.isEmpty ? "t\(counter)" : id, accountID: account, day: day, amountCents: cents,
                           name: name, merchantName: merchant, pfcPrimary: primary, pfcDetailed: detailed,
                           pending: pending, categoryID: category, transferPairID: pair)
    }

    static let checking = Account(id: "chk", itemID: "i1", name: "Checking", kind: .depository)
    static let savings = Account(id: "sav", itemID: "i1", name: "Savings", kind: .depository)
    static let card = Account(id: "card", itemID: "i1", name: "Card", kind: .credit)
    static let accounts = [checking, savings, card]
}
