import Foundation
import SwiftData

@Model
public final class RecurringStreamModel {
    @Attribute(.unique) public var id: String = ""
    /// Owning item (not part of the domain type); used by `replaceRecurring(itemID:)`.
    public var itemID: String = ""
    public var accountID: String?
    public var merchant: String = ""
    public var cadenceRaw: String = Cadence.unknown.rawValue
    public var typicalCents: Int64 = 0
    public var lastDayRaw: Int = 0
    public var nextDayRaw: Int?
    public var categoryID: String?
    public var isSubscription: Bool = false
    public var isActive: Bool = true
    public var sourceRaw: String = StreamSource.local.rawValue
    public var directionRaw: String = StreamDirection.outflow.rawValue
    public var amountVaries: Bool = false
    /// Comma-joined transaction ids (Plaid ids have no commas).
    public var transactionIDsJoined: String = ""
    public var detail: String?
    public var pfcPrimary: String?
    public var pfcDetailed: String?
    public var firstDayRaw: Int?

    public init(from d: RecurringStream, itemID: String) {
        id = d.id
        self.itemID = itemID
        update(from: d)
    }

    public func update(from d: RecurringStream) {
        accountID = d.accountID
        merchant = d.merchant
        cadenceRaw = d.cadence.rawValue
        typicalCents = d.typicalCents
        lastDayRaw = d.lastDay.raw
        nextDayRaw = d.nextDay?.raw
        categoryID = d.categoryID?.rawValue
        isSubscription = d.isSubscription
        isActive = d.isActive
        sourceRaw = d.source.rawValue
        directionRaw = d.direction.rawValue
        amountVaries = d.amountVaries
        transactionIDsJoined = d.transactionIDs.joined(separator: ",")
        detail = d.detail
        pfcPrimary = d.pfcPrimary
        pfcDetailed = d.pfcDetailed
        firstDayRaw = d.firstDay?.raw
    }

    public var domain: RecurringStream {
        RecurringStream(id: id, accountID: accountID, merchant: merchant,
                        cadence: Cadence(rawValue: cadenceRaw) ?? .unknown,
                        typicalCents: typicalCents, lastDay: DayKey(raw: lastDayRaw),
                        nextDay: nextDayRaw.map(DayKey.init(raw:)),
                        categoryID: categoryID.map { CategoryID($0) }, isSubscription: isSubscription, isActive: isActive,
                        source: StreamSource(rawValue: sourceRaw) ?? .local,
                        direction: StreamDirection(rawValue: directionRaw) ?? .outflow, amountVaries: amountVaries,
                        transactionIDs: transactionIDsJoined.split(separator: ",").map(String.init),
                        detail: detail, pfcPrimary: pfcPrimary, pfcDetailed: pfcDetailed,
                        firstDay: firstDayRaw.map(DayKey.init(raw:)))
    }
}

@Model
public final class LiabilityModel {
    @Attribute(.unique) public var accountID: String = ""
    public var aprPercent: Decimal?
    public var statementCents: Int64?
    public var statementDayRaw: Int?
    public var minPaymentCents: Int64?
    public var dueDayRaw: Int?
    public var lastPaymentCents: Int64?
    public var lastPaymentDayRaw: Int?

    public init(from d: Liability) {
        accountID = d.accountID
        update(from: d)
    }

    public func update(from d: Liability) {
        aprPercent = d.aprPercent
        statementCents = d.statementCents
        statementDayRaw = d.statementDay?.raw
        minPaymentCents = d.minPaymentCents
        dueDayRaw = d.dueDay?.raw
        lastPaymentCents = d.lastPaymentCents
        lastPaymentDayRaw = d.lastPaymentDay?.raw
    }

    public var domain: Liability {
        Liability(accountID: accountID, aprPercent: aprPercent, statementCents: statementCents,
                  statementDay: statementDayRaw.map(DayKey.init(raw:)), minPaymentCents: minPaymentCents,
                  dueDay: dueDayRaw.map(DayKey.init(raw:)), lastPaymentCents: lastPaymentCents,
                  lastPaymentDay: lastPaymentDayRaw.map(DayKey.init(raw:)))
    }
}
