import Foundation

extension CategoryID {
    // Spending
    public static let household: CategoryID = "household"
    public static let dining: CategoryID = "dining"
    public static let groceries: CategoryID = "groceries"
    public static let shopping: CategoryID = "shopping"
    public static let fitness: CategoryID = "fitness"
    public static let software: CategoryID = "software"
    public static let work: CategoryID = "work"
    public static let entertainment: CategoryID = "entertainment"
    public static let travel: CategoryID = "travel"
    public static let transport: CategoryID = "transport"
    public static let health: CategoryID = "health"
    public static let tech: CategoryID = "tech"
    public static let gifts: CategoryID = "gifts"
    public static let other: CategoryID = "other"
    public static let uncategorized: CategoryID = "uncategorized"
    // Income
    public static let salary: CategoryID = "salary"
    public static let contractor: CategoryID = "contractor"
    public static let interest: CategoryID = "interest"
    public static let otherIncome: CategoryID = "otherIncome"
    // Not spending
    public static let transfer: CategoryID = "transfer"
    public static let cardPayment: CategoryID = "cardPayment"
}

extension Category {
    /// Seed categories (spec 7.3). Editable by the user after first launch.
    public static let seed: [Category] = [
        Category(id: .household, name: "Household", colorHex: "#4F5D6B", kind: .spending, isFixed: true, sortOrder: 0),
        Category(id: .dining, name: "Drinks & dining", colorHex: "#B06A4A", kind: .spending, sortOrder: 1),
        Category(id: .groceries, name: "Groceries", colorHex: "#6B8A3E", kind: .spending, sortOrder: 2),
        Category(id: .shopping, name: "Shopping", colorHex: "#A47722", kind: .spending, sortOrder: 3),
        Category(id: .fitness, name: "Personal care & fitness", colorHex: "#A2526E", kind: .spending, sortOrder: 4),
        Category(id: .software, name: "AI & software", colorHex: "#2F7C78", kind: .spending, sortOrder: 5),
        Category(id: .work, name: "Work", colorHex: "#7A6AA6", kind: .spending, countsInBudget: false, sortOrder: 6),
        Category(id: .entertainment, name: "Entertainment", colorHex: "#8A5A9E", kind: .spending, sortOrder: 7),
        Category(id: .travel, name: "Travel", colorHex: "#4C7FAE", kind: .spending, sortOrder: 8),
        Category(id: .transport, name: "Auto & transport", colorHex: "#7A8591", kind: .spending, sortOrder: 9),
        Category(id: .health, name: "Health", colorHex: "#4F8F6A", kind: .spending, sortOrder: 10),
        Category(id: .tech, name: "Tech", colorHex: "#4F5D6B", kind: .spending, sortOrder: 11),
        Category(id: .gifts, name: "People & gifts", colorHex: "#B06A4A", kind: .spending, sortOrder: 12),
        Category(id: .other, name: "Other", colorHex: "#8B867E", kind: .spending, sortOrder: 13),
        Category(id: .uncategorized, name: "Uncategorized", colorHex: "#9FA1A6", kind: .spending, sortOrder: 14),
        Category(id: .salary, name: "Salary", colorHex: "#487265", kind: .income, sortOrder: 20),
        Category(id: .contractor, name: "Contract & side income", colorHex: "#487265", kind: .income, sortOrder: 21),
        Category(id: .interest, name: "Interest", colorHex: "#487265", kind: .income, sortOrder: 22),
        Category(id: .otherIncome, name: "Other income", colorHex: "#487265", kind: .income, sortOrder: 23),
        Category(id: .transfer, name: "Transfers", colorHex: "#9FA1A6", kind: .transfer, countsInBudget: false, sortOrder: 30),
        Category(id: .cardPayment, name: "Card payments", colorHex: "#9FA1A6", kind: .transfer, countsInBudget: false, sortOrder: 31),
    ]
}
