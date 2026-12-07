import Foundation
import SwiftData

@Model
public final class ItemModel {
    @Attribute(.unique) public var id: String = ""
    public var institutionID: String?
    public var institutionName: String = ""
    public var statusRaw: String = ItemStatus.ok.rawValue
    public var lastSyncAt: Date?
    public var transactionsCursor: String?
    public var historyComplete: Bool = false
    public var investmentsHistoryComplete: Bool = false
    public var lastErrorCode: String?
    public var liabilitiesFetchedAt: Date?
    /// `DayKey.raw` of the last investment fetch. Optional so existing stores migrate on their own.
    public var investmentsSyncedThroughRaw: Int?

    public init(from d: Item) {
        id = d.id
        update(from: d)
    }

    public func update(from d: Item) {
        institutionID = d.institutionID
        institutionName = d.institutionName
        statusRaw = d.status.rawValue
        lastSyncAt = d.lastSyncAt
        transactionsCursor = d.transactionsCursor
        historyComplete = d.historyComplete
        investmentsHistoryComplete = d.investmentsHistoryComplete
        lastErrorCode = d.lastErrorCode
        liabilitiesFetchedAt = d.liabilitiesFetchedAt
        investmentsSyncedThroughRaw = d.investmentsSyncedThrough?.raw
    }

    public var domain: Item {
        Item(id: id, institutionID: institutionID, institutionName: institutionName,
             status: ItemStatus(rawValue: statusRaw) ?? .error, lastSyncAt: lastSyncAt,
             transactionsCursor: transactionsCursor, historyComplete: historyComplete,
             investmentsHistoryComplete: investmentsHistoryComplete, lastErrorCode: lastErrorCode,
             liabilitiesFetchedAt: liabilitiesFetchedAt,
             investmentsSyncedThrough: investmentsSyncedThroughRaw.map { DayKey(raw: $0) })
    }
}

@Model
public final class AccountModel {
    #Index<AccountModel>([\.itemID])
    @Attribute(.unique) public var id: String = ""
    public var itemID: String = ""
    public var name: String = ""
    public var officialName: String?
    public var mask: String?
    public var kindRaw: String = AccountKind.other.rawValue
    public var subtype: String?
    public var currentCents: Int64?
    public var availableCents: Int64?
    public var limitCents: Int64?
    public var currency: String = "USD"
    public var balanceAsOf: Date?
    public var includeInNetWorth: Bool = true
    public var isHidden: Bool = false
    public var pendingRaw: String = PendingInclusion.unknown.rawValue
    public var historyStatusRaw: String = HistoryStatus.unchecked.rawValue
    public var historyReliableFromRaw: Int?

    public init(from d: Account) {
        id = d.id
        update(from: d)
        applyUserFields(from: d)
    }

    /// Plaid-owned fields only. User-owned fields are left alone (see `applyUserFields`).
    public func update(from d: Account) {
        itemID = d.itemID
        name = d.name
        officialName = d.officialName
        mask = d.mask
        kindRaw = d.kind.rawValue
        subtype = d.subtype
        currentCents = d.currentCents
        availableCents = d.availableCents
        limitCents = d.limitCents
        currency = d.currency
        balanceAsOf = d.balanceAsOf
    }

    public func applyUserFields(from d: Account) {
        includeInNetWorth = d.includeInNetWorth
        isHidden = d.isHidden
        pendingRaw = d.currentIncludesPending.rawValue
        historyStatusRaw = d.historyStatus.rawValue
        historyReliableFromRaw = d.historyReliableFrom?.raw
    }

    public var domain: Account {
        Account(id: id, itemID: itemID, name: name, officialName: officialName, mask: mask,
                kind: AccountKind(rawValue: kindRaw) ?? .other, subtype: subtype,
                currentCents: currentCents, availableCents: availableCents, limitCents: limitCents,
                currency: currency, balanceAsOf: balanceAsOf, includeInNetWorth: includeInNetWorth,
                isHidden: isHidden, currentIncludesPending: PendingInclusion(rawValue: pendingRaw) ?? .unknown,
                historyStatus: HistoryStatus(rawValue: historyStatusRaw) ?? .unchecked,
                historyReliableFrom: historyReliableFromRaw.map(DayKey.init(raw:)))
    }
}
