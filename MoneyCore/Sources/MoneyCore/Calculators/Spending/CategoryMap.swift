import Foundation

/// Maps Plaid personal-finance-category v2 values onto app categories (spec 7.3, step 4).
public enum CategoryMap {
    /// App category for a detailed value, falling back to the primary group. Nil when neither is known.
    public static func category(detailed: String?, primary: String?) -> CategoryID? {
        if let d = detailed?.uppercased(), let c = detailedMap[d] { return c }
        if let p = primary?.uppercased(), let c = primaryMap[p] { return c }
        return nil
    }

    /// App category for a transaction's Plaid fields (or nil when Plaid gave nothing usable).
    public static func category(for txn: Transaction) -> CategoryID? {
        category(detailed: txn.pfcDetailed, primary: txn.pfcPrimary)
    }

    /// Category for a detailed value only.
    public static func category(detailed: String) -> CategoryID? { detailedMap[detailed.uppercased()] }

    /// Category for a primary group only.
    public static func category(primary: String) -> CategoryID? { primaryMap[primary.uppercased()] }

    /// Every detailed value this map knows.
    public static var allDetailedValues: [String] { detailedMap.keys.sorted() }

    /// True when the Plaid mapping is a weak catch-all and the on-device model may do better.
    public static func isCatchAll(detailed: String?, primary: String?) -> Bool {
        guard let category = category(detailed: detailed, primary: primary) else { return false }
        if category == .other { return true }
        if let d = detailed?.uppercased(), catchAllDetailed.contains(d) { return true }
        return false
    }

    /// Detailed values that carry little information (Plaid's "other" buckets for merchandise and services).
    public static let catchAllDetailed: Set<String> = [
        "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", "GENERAL_SERVICES_OTHER_GENERAL_SERVICES",
    ]

    // MARK: - Tables

    private static let detailedMap: [String: CategoryID] = {
        var m: [String: CategoryID] = [:]
        for (primary, entries) in taxonomy {
            for (detail, category) in entries { m["\(primary)_\(detail)"] = category }
        }
        return m
    }()

    private static let primaryMap: [String: CategoryID] = [
        "INCOME": .otherIncome, "TRANSFER_IN": .transfer, "TRANSFER_OUT": .transfer,
        "LOAN_PAYMENTS": .other, "BANK_FEES": .other, "ENTERTAINMENT": .entertainment,
        "FOOD_AND_DRINK": .dining, "GENERAL_MERCHANDISE": .shopping, "HOME_IMPROVEMENT": .household,
        "MEDICAL": .health, "PERSONAL_CARE": .fitness, "GENERAL_SERVICES": .other,
        "GOVERNMENT_AND_NON_PROFIT": .other, "TRANSPORTATION": .transport, "TRAVEL": .travel,
        "RENT_AND_UTILITIES": .household,
    ]

    /// Plaid personal finance categories v2: primary, then (detail, app category).
    private static let taxonomy: [(String, [(String, CategoryID)])] = [
        ("INCOME", [
            ("WAGES", .salary), ("INTEREST_EARNED", .interest), ("DIVIDENDS", .otherIncome),
            ("RETIREMENT_PENSION", .otherIncome), ("TAX_REFUND", .otherIncome),
            ("UNEMPLOYMENT", .otherIncome), ("OTHER_INCOME", .otherIncome),
        ]),
        ("TRANSFER_IN", [
            ("CASH_ADVANCES_AND_LOANS", .transfer), ("DEPOSIT", .transfer),
            ("INVESTMENT_AND_RETIREMENT_FUNDS", .transfer), ("SAVINGS", .transfer),
            ("ACCOUNT_TRANSFER", .transfer), ("OTHER_TRANSFER_IN", .transfer),
        ]),
        ("TRANSFER_OUT", [
            ("INVESTMENT_AND_RETIREMENT_FUNDS", .transfer), ("SAVINGS", .transfer),
            ("WITHDRAWAL", .transfer), ("ACCOUNT_TRANSFER", .transfer), ("OTHER_TRANSFER_OUT", .transfer),
        ]),
        ("LOAN_PAYMENTS", [
            ("CREDIT_CARD_PAYMENT", .cardPayment), ("CAR_PAYMENT", .transport),
            ("MORTGAGE_PAYMENT", .household), ("STUDENT_LOAN_PAYMENT", .household),
            ("PERSONAL_LOAN_PAYMENT", .other), ("OTHER_PAYMENT", .other),
        ]),
        ("BANK_FEES", [
            ("ATM_FEES", .other), ("FOREIGN_TRANSACTION_FEES", .other), ("INSUFFICIENT_FUNDS", .other),
            ("INTEREST_CHARGE", .other), ("OVERDRAFT_FEES", .other), ("OTHER_BANK_FEES", .other),
        ]),
        ("ENTERTAINMENT", [
            ("CASINOS_AND_GAMBLING", .entertainment), ("MUSIC_AND_AUDIO", .entertainment),
            ("SPORTING_EVENTS_AMUSEMENT_PARKS_AND_MUSEUMS", .entertainment), ("TV_AND_MOVIES", .entertainment),
            ("VIDEO_GAMES", .entertainment), ("OTHER_ENTERTAINMENT", .entertainment),
        ]),
        ("FOOD_AND_DRINK", [
            ("BEER_WINE_AND_LIQUOR", .dining), ("COFFEE", .dining), ("FAST_FOOD", .dining),
            ("GROCERIES", .groceries), ("RESTAURANT", .dining), ("VENDING_MACHINES", .dining),
            ("OTHER_FOOD_AND_DRINK", .dining),
        ]),
        ("GENERAL_MERCHANDISE", [
            ("BOOKSTORES_AND_NEWSSTANDS", .shopping), ("CLOTHING_AND_ACCESSORIES", .shopping),
            ("CONVENIENCE_STORES", .shopping), ("DEPARTMENT_STORES", .shopping), ("DISCOUNT_STORES", .shopping),
            ("ELECTRONICS", .tech), ("GIFTS_AND_NOVELTIES", .gifts), ("OFFICE_SUPPLIES", .shopping),
            ("ONLINE_MARKETPLACES", .shopping), ("PET_SUPPLIES", .shopping), ("SPORTING_GOODS", .shopping),
            ("SUPERSTORES", .shopping), ("TOBACCO_AND_VAPE", .shopping), ("OTHER_GENERAL_MERCHANDISE", .shopping),
        ]),
        ("HOME_IMPROVEMENT", [
            ("FURNITURE", .household), ("HARDWARE", .household), ("REPAIR_AND_MAINTENANCE", .household),
            ("SECURITY", .household), ("OTHER_HOME_IMPROVEMENT", .household),
        ]),
        ("MEDICAL", [
            ("DENTAL_CARE", .health), ("EYE_CARE", .health), ("NURSING_CARE", .health),
            ("PHARMACIES_AND_SUPPLEMENTS", .health), ("PRIMARY_CARE", .health),
            ("VETERINARY_SERVICES", .health), ("OTHER_MEDICAL", .health),
        ]),
        ("PERSONAL_CARE", [
            ("GYMS_AND_FITNESS_CENTERS", .fitness), ("HAIR_AND_BEAUTY", .fitness),
            ("LAUNDRY_AND_DRY_CLEANING", .fitness), ("OTHER_PERSONAL_CARE", .fitness),
        ]),
        ("GENERAL_SERVICES", [
            ("ACCOUNTING_AND_FINANCIAL_PLANNING", .other), ("AUTOMOTIVE", .transport), ("CHILDCARE", .other),
            ("CONSULTING_AND_LEGAL", .other), ("EDUCATION", .other), ("INSURANCE", .household),
            ("POSTAGE_AND_SHIPPING", .other), ("STORAGE", .household), ("OTHER_GENERAL_SERVICES", .other),
        ]),
        ("GOVERNMENT_AND_NON_PROFIT", [
            ("DONATIONS", .gifts), ("GOVERNMENT_DEPARTMENTS_AND_AGENCIES", .other), ("TAX_PAYMENT", .other),
            ("OTHER_GOVERNMENT_AND_NON_PROFIT", .other),
        ]),
        ("TRANSPORTATION", [
            ("BIKES_AND_SCOOTERS", .transport), ("GAS", .transport), ("PARKING", .transport),
            ("PUBLIC_TRANSIT", .transport), ("TAXIS_AND_RIDE_SHARES", .transport), ("TOLLS", .transport),
            ("OTHER_TRANSPORTATION", .transport),
        ]),
        ("TRAVEL", [
            ("FLIGHTS", .travel), ("LODGING", .travel), ("RENTAL_CARS", .travel), ("OTHER_TRAVEL", .travel),
        ]),
        ("RENT_AND_UTILITIES", [
            ("GAS_AND_ELECTRICITY", .household), ("INTERNET_AND_CABLE", .household), ("RENT", .household),
            ("SEWAGE_AND_WASTE_MANAGEMENT", .household), ("TELEPHONE", .household), ("WATER", .household),
            ("OTHER_UTILITIES", .household),
        ]),
    ]
}
