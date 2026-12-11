import Testing
import Foundation
@testable import MoneyCore

@Suite struct CategoryMapTests {
    static let known = [
        "INCOME_WAGES", "INCOME_INTEREST_EARNED", "INCOME_DIVIDENDS", "INCOME_OTHER_INCOME", "INCOME_TAX_REFUND",
        "TRANSFER_IN_DEPOSIT", "TRANSFER_IN_ACCOUNT_TRANSFER", "TRANSFER_IN_SAVINGS", "TRANSFER_OUT_ACCOUNT_TRANSFER",
        "TRANSFER_OUT_WITHDRAWAL", "TRANSFER_OUT_SAVINGS", "TRANSFER_OUT_INVESTMENT_AND_RETIREMENT_FUNDS",
        "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT", "LOAN_PAYMENTS_CAR_PAYMENT", "LOAN_PAYMENTS_MORTGAGE_PAYMENT",
        "LOAN_PAYMENTS_STUDENT_LOAN_PAYMENT", "BANK_FEES_ATM_FEES", "BANK_FEES_OVERDRAFT_FEES",
        "ENTERTAINMENT_TV_AND_MOVIES", "ENTERTAINMENT_MUSIC_AND_AUDIO", "ENTERTAINMENT_VIDEO_GAMES",
        "FOOD_AND_DRINK_COFFEE", "FOOD_AND_DRINK_GROCERIES", "FOOD_AND_DRINK_RESTAURANT", "FOOD_AND_DRINK_FAST_FOOD",
        "FOOD_AND_DRINK_BEER_WINE_AND_LIQUOR", "GENERAL_MERCHANDISE_ELECTRONICS",
        "GENERAL_MERCHANDISE_CLOTHING_AND_ACCESSORIES", "GENERAL_MERCHANDISE_ONLINE_MARKETPLACES",
        "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", "HOME_IMPROVEMENT_FURNITURE", "HOME_IMPROVEMENT_HARDWARE",
        "MEDICAL_DENTAL_CARE", "MEDICAL_PHARMACIES_AND_SUPPLEMENTS", "MEDICAL_PRIMARY_CARE",
        "PERSONAL_CARE_GYMS_AND_FITNESS_CENTERS", "PERSONAL_CARE_HAIR_AND_BEAUTY", "GENERAL_SERVICES_INSURANCE",
        "GENERAL_SERVICES_AUTOMOTIVE", "GENERAL_SERVICES_EDUCATION", "GENERAL_SERVICES_OTHER_GENERAL_SERVICES",
        "GOVERNMENT_AND_NON_PROFIT_DONATIONS", "GOVERNMENT_AND_NON_PROFIT_TAX_PAYMENT",
        "TRANSPORTATION_GAS", "TRANSPORTATION_PARKING", "TRANSPORTATION_PUBLIC_TRANSIT",
        "TRANSPORTATION_TAXIS_AND_RIDE_SHARES", "TRANSPORTATION_TOLLS", "TRAVEL_FLIGHTS", "TRAVEL_LODGING",
        "TRAVEL_RENTAL_CARS", "RENT_AND_UTILITIES_RENT", "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY",
        "RENT_AND_UTILITIES_INTERNET_AND_CABLE", "RENT_AND_UTILITIES_TELEPHONE", "RENT_AND_UTILITIES_WATER",
        "RENT_AND_UTILITIES_SEWAGE_AND_WASTE_MANAGEMENT", "RENT_AND_UTILITIES_OTHER_UTILITIES",
        "INCOME_RETIREMENT_PENSION", "INCOME_UNEMPLOYMENT", "TRANSFER_IN_CASH_ADVANCES_AND_LOANS",
        "TRANSFER_IN_OTHER_TRANSFER_IN", "TRANSFER_OUT_OTHER_TRANSFER_OUT", "LOAN_PAYMENTS_PERSONAL_LOAN_PAYMENT",
        "LOAN_PAYMENTS_OTHER_PAYMENT", "BANK_FEES_FOREIGN_TRANSACTION_FEES", "BANK_FEES_INTEREST_CHARGE",
        "ENTERTAINMENT_CASINOS_AND_GAMBLING", "ENTERTAINMENT_SPORTING_EVENTS_AMUSEMENT_PARKS_AND_MUSEUMS",
        "FOOD_AND_DRINK_VENDING_MACHINES", "GENERAL_MERCHANDISE_GIFTS_AND_NOVELTIES", "GENERAL_MERCHANDISE_SUPERSTORES",
        "HOME_IMPROVEMENT_REPAIR_AND_MAINTENANCE", "MEDICAL_EYE_CARE", "MEDICAL_VETERINARY_SERVICES",
        "PERSONAL_CARE_LAUNDRY_AND_DRY_CLEANING", "GENERAL_SERVICES_CHILDCARE", "GENERAL_SERVICES_POSTAGE_AND_SHIPPING",
        "TRANSPORTATION_BIKES_AND_SCOOTERS", "TRAVEL_OTHER_TRAVEL",
    ]

    @Test func allKnownDetailedValuesMap() {
        #expect(Self.known.count >= 60)
        for d in Self.known { #expect(CategoryMap.category(detailed: d) != nil, "unmapped: \(d)") }
    }

    @Test func everyMappedCategoryIsASeedCategory() {
        let seedIDs = Set(Category.seed.map(\.id))
        for d in CategoryMap.allDetailedValues { #expect(seedIDs.contains(CategoryMap.category(detailed: d)!), "\(d)") }
        #expect(CategoryMap.allDetailedValues.count >= 90)
    }

    @Test func keyMappings() {
        #expect(CategoryMap.category(detailed: "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT", primary: nil) == .cardPayment)
        #expect(CategoryMap.category(detailed: "FOOD_AND_DRINK_GROCERIES", primary: nil) == .groceries)
        #expect(CategoryMap.category(detailed: "FOOD_AND_DRINK_COFFEE", primary: nil) == .dining)
        #expect(CategoryMap.category(detailed: "GENERAL_MERCHANDISE_ELECTRONICS", primary: nil) == .tech)
        #expect(CategoryMap.category(detailed: "GENERAL_MERCHANDISE_PET_SUPPLIES", primary: nil) == .shopping)
        #expect(CategoryMap.category(detailed: "PERSONAL_CARE_GYMS_AND_FITNESS_CENTERS", primary: nil) == .fitness)
        #expect(CategoryMap.category(detailed: "INCOME_WAGES", primary: nil) == .salary)
        #expect(CategoryMap.category(detailed: "INCOME_INTEREST_EARNED", primary: nil) == .interest)
        #expect(CategoryMap.category(detailed: "INCOME_OTHER_INCOME", primary: nil) == .otherIncome)
        #expect(CategoryMap.category(detailed: "TRANSFER_IN_DEPOSIT", primary: nil) == .transfer)
        #expect(CategoryMap.category(detailed: "TRANSFER_OUT_WITHDRAWAL", primary: nil) == .transfer)
        #expect(CategoryMap.category(detailed: "RENT_AND_UTILITIES_WATER", primary: nil) == .household)
    }

    @Test func primaryFallbackAndUnknown() {
        #expect(CategoryMap.category(detailed: "FOOD_AND_DRINK_SOMETHING_NEW", primary: "FOOD_AND_DRINK") == .dining)
        #expect(CategoryMap.category(detailed: nil, primary: "travel") == .travel)
        #expect(CategoryMap.category(detailed: "NOPE_X", primary: "NOPE") == nil)
        #expect(CategoryMap.category(detailed: nil, primary: nil) == nil)
    }

    @Test func catchAllDetection() {
        #expect(CategoryMap.isCatchAll(detailed: "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", primary: nil))
        #expect(CategoryMap.isCatchAll(detailed: "GENERAL_SERVICES_OTHER_GENERAL_SERVICES", primary: nil))
        #expect(CategoryMap.isCatchAll(detailed: "BANK_FEES_ATM_FEES", primary: nil))     // maps to .other
        #expect(!CategoryMap.isCatchAll(detailed: "FOOD_AND_DRINK_COFFEE", primary: nil))
        #expect(!CategoryMap.isCatchAll(detailed: nil, primary: nil))
    }
}

@Suite struct CategorizerTests {
    let d = DayKey(2026, 3, 10)
    let now = Date(timeIntervalSince1970: 0)

    @Test func pipelineOrderFirstMatchWins() {
        var t = Fx.txn("t", d, 450, name: "Blue Bottle #2", detailed: "FOOD_AND_DRINK_COFFEE", primary: "FOOD_AND_DRINK")
        let map = [MerchantMapping(normalizedMerchant: "blue bottle", categoryID: .entertainment, source: .user, updatedAt: now)]

        // Plaid only.
        var r = Categorizer.categorize([t], rules: [], merchantMap: [])
        #expect(r.assignments["t"]?.0 == .dining && r.assignments["t"]?.1 == .plaid)
        // Merchant map beats Plaid.
        r = Categorizer.categorize([t], rules: [], merchantMap: map)
        #expect(r.assignments["t"]?.0 == .entertainment && r.assignments["t"]?.1 == .merchantMap)
        // User override beats merchant map.
        t.userCategoryID = .gifts
        r = Categorizer.categorize([t], rules: [], merchantMap: map)
        #expect(r.assignments["t"]?.0 == .gifts && r.assignments["t"]?.1 == .user)
        // The user override beats a rule too; without it, the rule wins.
        let rule = Rule(matchKind: .merchantContains, matchValue: "bottle", categoryID: .shopping)
        r = Categorizer.categorize([t], rules: [rule], merchantMap: map)
        #expect(r.assignments["t"]?.0 == .gifts && r.assignments["t"]?.1 == .user)
        t.userCategoryID = nil
        r = Categorizer.categorize([t], rules: [rule], merchantMap: map)
        #expect(r.assignments["t"]?.0 == .shopping && r.assignments["t"]?.1 == .rule)
    }

    @Test func rulePriorityLowerWins() {
        let t = Fx.txn("t", d, 1_000, name: "Acme Gym")
        let low = Rule(matchKind: .merchantContains, matchValue: "acme", categoryID: .fitness, priority: 10)
        let high = Rule(matchKind: .merchantEquals, matchValue: "Acme Gym", categoryID: .health, priority: 5)
        let r = Categorizer.categorize([t], rules: [low, high], merchantMap: [])
        #expect(r.assignments["t"]?.0 == .health)
    }

    @Test func allRuleKinds() {
        let t = Fx.txn("t", d, 2_500, account: "card", name: "SQ *Corner Deli #9", detailed: "FOOD_AND_DRINK_RESTAURANT")
        func cat(_ rule: Rule) -> CategoryID? { Categorizer.categorize([t], rules: [rule], merchantMap: []).assignments["t"]?.0 }
        #expect(cat(Rule(matchKind: .merchantEquals, matchValue: "corner deli", categoryID: .groceries)) == .groceries)
        #expect(cat(Rule(matchKind: .merchantEquals, matchValue: "corner", categoryID: .groceries)) == .dining)
        #expect(cat(Rule(matchKind: .merchantContains, matchValue: "DELI", categoryID: .groceries)) == .groceries)
        #expect(cat(Rule(matchKind: .pfcDetailed, matchValue: "food_and_drink_restaurant", categoryID: .gifts)) == .gifts)
        #expect(cat(Rule(matchKind: .account, matchValue: "card", categoryID: .work)) == .work)
        #expect(cat(Rule(matchKind: .account, matchValue: "chk", categoryID: .work)) == .dining)
        #expect(cat(Rule(matchKind: .amountRange, matchValue: "2000...3000", categoryID: .travel)) == .travel)
        #expect(cat(Rule(matchKind: .amountRange, matchValue: "2500...2500", categoryID: .travel)) == .travel)
        #expect(cat(Rule(matchKind: .amountRange, matchValue: "2501...3000", categoryID: .travel)) == .dining)
        #expect(cat(Rule(matchKind: .amountRange, matchValue: "garbage", categoryID: .travel)) == .dining)
        #expect(cat(Rule(matchKind: .merchantContains, matchValue: "", categoryID: .travel)) == .dining)
    }

    @Test func negativeAmountRange() {
        #expect(Categorizer.parseAmountRange("-500...-100") == (-500)...(-100))
        #expect(Categorizer.parseAmountRange("500...100") == 100...500)
    }

    @Test func needsModelForCatchAllsAndUnknowns() {
        let txns = [
            Fx.txn("a", d, 900, name: "Mystery Shop #1", detailed: "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", primary: "GENERAL_MERCHANDISE"),
            Fx.txn("b", d, 900, name: "Unknown Co"),
            Fx.txn("c", d, 900, name: "Coffee Place", detailed: "FOOD_AND_DRINK_COFFEE"),
            Fx.txn("e", d, 900, name: "Bank Thing", detailed: "BANK_FEES_OTHER_BANK_FEES"),
        ]
        let r = Categorizer.categorize(txns, rules: [], merchantMap: [])
        #expect(r.assignments["a"]?.0 == .shopping)
        #expect(r.assignments["b"]?.0 == .uncategorized && r.assignments["b"]?.1 == CategorySource.none)
        #expect(r.needsModel == ["bank thing", "mystery shop", "unknown co"])
        #expect(r.assignments.count == 4)
    }

    @Test func mappedMerchantsNeverNeedModel() {
        let t = Fx.txn("a", d, 900, name: "Mystery Shop", detailed: "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE")
        let map = [MerchantMapping(normalizedMerchant: "mystery shop", categoryID: .gifts, source: .model, updatedAt: now)]
        let r = Categorizer.categorize([t], rules: [], merchantMap: map)
        #expect(r.needsModel.isEmpty)
        #expect(r.assignments["a"]?.0 == .gifts)
    }

    @Test func incomeHookRunsBeforePlaid() {
        let t = Fx.txn("a", d, -250_000, name: "ACME CONSULTING PMT", detailed: "TRANSFER_IN_DEPOSIT", primary: "TRANSFER_IN")
        let hook: Categorizer.IncomeHook = { $0.name.contains("CONSULTING") ? .contractor : nil }
        #expect(Categorizer.categorize([t], rules: [], merchantMap: [], incomeHook: hook).assignments["a"]?.0 == .contractor)
        #expect(Categorizer.categorize([t], rules: [], merchantMap: []).assignments["a"]?.0 == .transfer)
    }

    @Test func alwaysRuleRoundTrips() {
        let rule = Categorizer.ruleForAlways(merchant: "SQ *Blue Bottle #3 Chicago IL", category: .dining)
        #expect(rule.matchKind == .merchantEquals && rule.matchValue == "blue bottle" && rule.categoryID == .dining)
        let t = Fx.txn("t", d, 500, name: "Blue Bottle Coffee", merchant: "Blue Bottle")
        #expect(Categorizer.categorize([t], rules: [rule], merchantMap: []).assignments["t"]?.1 == .rule)
    }
}
