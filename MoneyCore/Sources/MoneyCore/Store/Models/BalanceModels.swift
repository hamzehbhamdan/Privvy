import Foundation
import SwiftData

@Model
public final class BalanceSnapshotModel {
    #Index<BalanceSnapshotModel>([\.accountID, \.dayRaw])
    /// Composite uniqueness on (accountID, day): "accountID|dayRaw".
    @Attribute(.unique) public var key: String = ""
    public var accountID: String = ""
    public var dayRaw: Int = 0
    public var balanceCents: Int64 = 0
    public var sourceRaw: String = SnapshotSource.live.rawValue

    public static func key(_ accountID: String, _ day: Int) -> String { "\(accountID)|\(day)" }

    public init(from d: BalanceSnapshot) {
        key = Self.key(d.accountID, d.day.raw)
        accountID = d.accountID
        dayRaw = d.day.raw
        update(from: d)
    }

    public func update(from d: BalanceSnapshot) {
        balanceCents = d.balanceCents
        sourceRaw = d.source.rawValue
    }

    public var domain: BalanceSnapshot {
        BalanceSnapshot(accountID: accountID, day: DayKey(raw: dayRaw), balanceCents: balanceCents,
                        source: SnapshotSource(rawValue: sourceRaw) ?? .live)
    }
}

@Model
public final class NetWorthDayModel {
    @Attribute(.unique) public var dayRaw: Int = 0
    public var totalCents: Int64 = 0
    public var cashCents: Int64 = 0
    public var investmentsCents: Int64?
    public var investmentsSourceRaw: String = InvestmentsSource.none.rawValue
    public var approximate: Bool = false
    public var investmentsGrowth: Double?

    public init(from d: NetWorthDay) {
        dayRaw = d.day.raw
        update(from: d)
    }

    public func update(from d: NetWorthDay) {
        totalCents = d.totalCents
        cashCents = d.cashCents
        investmentsCents = d.investmentsCents
        investmentsSourceRaw = d.investmentsSource.rawValue
        approximate = d.approximate
        investmentsGrowth = d.investmentsGrowth
    }

    public var domain: NetWorthDay {
        NetWorthDay(day: DayKey(raw: dayRaw), totalCents: totalCents, cashCents: cashCents,
                    investmentsCents: investmentsCents,
                    investmentsSource: InvestmentsSource(rawValue: investmentsSourceRaw) ?? .none, approximate: approximate,
                    investmentsGrowth: investmentsGrowth)
    }
}

@Model
public final class ManualAssetModel {
    @Attribute(.unique) public var id: UUID = UUID()
    public var name: String = ""
    public var valueCents: Int64 = 0
    public var includeInNetWorth: Bool = true
    public var updatedAt: Date = Date(timeIntervalSince1970: 0)

    public init(from d: ManualAsset) {
        id = d.id
        update(from: d)
    }

    public func update(from d: ManualAsset) {
        name = d.name
        valueCents = d.valueCents
        includeInNetWorth = d.includeInNetWorth
        updatedAt = d.updatedAt
    }

    public var domain: ManualAsset {
        ManualAsset(id: id, name: name, valueCents: valueCents, includeInNetWorth: includeInNetWorth, updatedAt: updatedAt)
    }
}

@Model
public final class HistoryCheckModel {
    /// One result per (accountID, day): "accountID|dayRaw".
    @Attribute(.unique) public var key: String = ""
    public var accountID: String = ""
    public var dayRaw: Int = 0
    public var knownCents: Int64 = 0
    public var rebuiltCents: Int64 = 0
    public var anchorSourceRaw: String = SnapshotSource.live.rawValue
    public var checkedAt: Date = Date(timeIntervalSince1970: 0)

    public static func key(_ accountID: String, _ day: Int) -> String { "\(accountID)|\(day)" }

    public init(from d: HistoryCheckResult) {
        key = Self.key(d.accountID, d.day.raw)
        accountID = d.accountID
        dayRaw = d.day.raw
        update(from: d)
    }

    public func update(from d: HistoryCheckResult) {
        knownCents = d.knownCents
        rebuiltCents = d.rebuiltCents
        anchorSourceRaw = d.anchorSource.rawValue
        checkedAt = d.checkedAt
    }

    public var domain: HistoryCheckResult {
        HistoryCheckResult(accountID: accountID, day: DayKey(raw: dayRaw), knownCents: knownCents, rebuiltCents: rebuiltCents,
                           anchorSource: SnapshotSource(rawValue: anchorSourceRaw) ?? .live, checkedAt: checkedAt)
    }
}
