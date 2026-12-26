import Foundation
import SwiftData

@Model
public final class SecurityModel {
    @Attribute(.unique) public var id: String = ""
    public var ticker: String?
    public var name: String = ""
    public var type: String?

    public init(from d: Security) {
        id = d.id
        update(from: d)
    }

    public func update(from d: Security) {
        ticker = d.ticker
        name = d.name
        type = d.type
    }

    public var domain: Security { Security(id: id, ticker: ticker, name: name, type: type) }
}

@Model
public final class HoldingModel {
    #Index<HoldingModel>([\.accountID])
    /// "accountID|securityID"
    @Attribute(.unique) public var key: String = ""
    public var accountID: String = ""
    public var securityID: String = ""
    public var quantity: Decimal = 0
    public var price: Decimal = 0
    public var priceAsOfRaw: Int?
    public var valueCents: Int64 = 0
    public var costBasisCents: Int64?
    public var incomplete: Bool?

    public static func key(_ accountID: String, _ securityID: String) -> String { "\(accountID)|\(securityID)" }

    public init(from d: Holding) {
        key = Self.key(d.accountID, d.securityID)
        accountID = d.accountID
        securityID = d.securityID
        update(from: d)
    }

    public func update(from d: Holding) {
        quantity = d.quantity
        price = d.price
        priceAsOfRaw = d.priceAsOf?.raw
        valueCents = d.valueCents
        costBasisCents = d.costBasisCents
        incomplete = d.incomplete
    }

    public var domain: Holding {
        Holding(accountID: accountID, securityID: securityID, quantity: quantity, price: price,
                priceAsOf: priceAsOfRaw.map(DayKey.init(raw:)), valueCents: valueCents, costBasisCents: costBasisCents,
                incomplete: incomplete)
    }
}

@Model
public final class InvTxnModel {
    #Index<InvTxnModel>([\.accountID])
    @Attribute(.unique) public var id: String = ""
    public var accountID: String = ""
    public var securityID: String?
    public var dayRaw: Int = 0
    public var type: String = ""
    public var subtype: String?
    public var quantity: Decimal = 0
    public var price: Decimal = 0
    public var amountCents: Int64 = 0
    public var feesCents: Int64?
    public var incomplete: Bool?

    public init(from d: InvestmentTxn) {
        id = d.id
        update(from: d)
    }

    public func update(from d: InvestmentTxn) {
        accountID = d.accountID
        securityID = d.securityID
        dayRaw = d.day.raw
        type = d.type
        subtype = d.subtype
        quantity = d.quantity
        price = d.price
        amountCents = d.amountCents
        feesCents = d.feesCents
        incomplete = d.incomplete
    }

    public var domain: InvestmentTxn {
        InvestmentTxn(id: id, accountID: accountID, securityID: securityID, day: DayKey(raw: dayRaw), type: type,
                      subtype: subtype, quantity: quantity, price: price, amountCents: amountCents, feesCents: feesCents,
                      incomplete: incomplete)
    }
}
