import Foundation
import SwiftData

@Model
public final class TxnModel {
    #Index<TxnModel>([\.dayRaw], [\.accountID], [\.pendingTransactionID])
    @Attribute(.unique) public var id: String = ""
    public var accountID: String = ""
    public var dayRaw: Int = 0
    public var authorizedDayRaw: Int?
    public var amountCents: Int64 = 0
    public var name: String = ""
    public var merchantName: String?
    public var pfcPrimary: String?
    public var pfcDetailed: String?
    public var pending: Bool = false
    public var pendingTransactionID: String?
    public var categoryID: String?
    public var categorySourceRaw: String = CategorySource.none.rawValue
    public var userCategoryID: String?
    public var transferPairID: String?
    public var possibleDuplicate: Bool = false
    public var note: String?

    public init(from d: Transaction) {
        id = d.id
        update(from: d)
    }

    public func update(from d: Transaction) {
        accountID = d.accountID
        dayRaw = d.day.raw
        authorizedDayRaw = d.authorizedDay?.raw
        amountCents = d.amountCents
        name = d.name
        merchantName = d.merchantName
        pfcPrimary = d.pfcPrimary
        pfcDetailed = d.pfcDetailed
        pending = d.pending
        pendingTransactionID = d.pendingTransactionID
        categoryID = d.categoryID?.rawValue
        categorySourceRaw = d.categorySource.rawValue
        userCategoryID = d.userCategoryID?.rawValue
        transferPairID = d.transferPairID
        possibleDuplicate = d.possibleDuplicate
        note = d.note
    }

    public var domain: Transaction {
        Transaction(id: id, accountID: accountID, day: DayKey(raw: dayRaw),
                    authorizedDay: authorizedDayRaw.map(DayKey.init(raw:)), amountCents: amountCents,
                    name: name, merchantName: merchantName, pfcPrimary: pfcPrimary, pfcDetailed: pfcDetailed,
                    pending: pending, pendingTransactionID: pendingTransactionID,
                    categoryID: categoryID.map { CategoryID($0) },
                    categorySource: CategorySource(rawValue: categorySourceRaw) ?? .none,
                    userCategoryID: userCategoryID.map { CategoryID($0) }, transferPairID: transferPairID,
                    possibleDuplicate: possibleDuplicate, note: note)
    }
}
