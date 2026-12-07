import Foundation
import SwiftData

@Model
public final class CategoryModel {
    @Attribute(.unique) public var id: String = ""
    public var name: String = ""
    public var colorHex: String = "#000000"
    public var kindRaw: String = CategoryKind.spending.rawValue
    public var isFixed: Bool = false
    public var countsInBudget: Bool = true
    public var sortOrder: Int = 0

    public init(from d: Category) {
        id = d.id.rawValue
        update(from: d)
    }

    public func update(from d: Category) {
        name = d.name
        colorHex = d.colorHex
        kindRaw = d.kind.rawValue
        isFixed = d.isFixed
        countsInBudget = d.countsInBudget
        sortOrder = d.sortOrder
    }

    public var domain: Category {
        Category(id: CategoryID(id), name: name, colorHex: colorHex, kind: CategoryKind(rawValue: kindRaw) ?? .spending,
                 isFixed: isFixed, countsInBudget: countsInBudget, sortOrder: sortOrder)
    }
}

@Model
public final class MerchantMapModel {
    @Attribute(.unique) public var normalizedMerchant: String = ""
    public var categoryID: String = ""
    public var sourceRaw: String = CategorySource.none.rawValue
    public var confidenceRaw: String?
    public var updatedAt: Date = Date(timeIntervalSince1970: 0)

    public init(from d: MerchantMapping) {
        normalizedMerchant = d.normalizedMerchant
        update(from: d)
    }

    public func update(from d: MerchantMapping) {
        categoryID = d.categoryID.rawValue
        sourceRaw = d.source.rawValue
        confidenceRaw = d.confidence?.rawValue
        updatedAt = d.updatedAt
    }

    public var domain: MerchantMapping {
        MerchantMapping(normalizedMerchant: normalizedMerchant, categoryID: CategoryID(categoryID),
                        source: CategorySource(rawValue: sourceRaw) ?? .none,
                        confidence: confidenceRaw.flatMap(Confidence.init(rawValue:)), updatedAt: updatedAt)
    }
}

@Model
public final class RuleModel {
    @Attribute(.unique) public var id: UUID = UUID()
    public var matchKindRaw: String = RuleMatchKind.merchantEquals.rawValue
    public var matchValue: String = ""
    public var categoryID: String = ""
    public var priority: Int = 100

    public init(from d: Rule) {
        id = d.id
        update(from: d)
    }

    public func update(from d: Rule) {
        matchKindRaw = d.matchKind.rawValue
        matchValue = d.matchValue
        categoryID = d.categoryID.rawValue
        priority = d.priority
    }

    public var domain: Rule {
        Rule(id: id, matchKind: RuleMatchKind(rawValue: matchKindRaw) ?? .merchantEquals, matchValue: matchValue,
             categoryID: CategoryID(categoryID), priority: priority)
    }
}
