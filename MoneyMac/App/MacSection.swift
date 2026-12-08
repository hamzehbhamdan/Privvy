import SwiftUI

/// The Mac sidebar. Spending's four views each get a row, so a page never hides behind a segmented control.
enum MacSection: String, Hashable, CaseIterable, Identifiable {
    case home, overview, transactions, recurring, reports, rules, budget, investments, accounts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .overview: "Overview"
        case .transactions: "Transactions"
        case .recurring: "Recurring"
        case .reports: "Reports"
        case .rules: "Categories"
        case .budget: "Budget"
        case .investments: "Investments"
        case .accounts: "Accounts"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .overview: "chart.bar.xaxis"
        case .transactions: "list.bullet.rectangle"
        case .recurring: "calendar"
        case .reports: "chart.line.uptrend.xyaxis"
        case .rules: "tag"
        case .budget: "chart.bar.doc.horizontal"
        case .investments: "chart.pie"
        case .accounts: "building.columns"
        }
    }

    /// ⌘1 to ⌘9, in sidebar order.
    var shortcut: KeyEquivalent { KeyEquivalent(Character(String((Self.allCases.firstIndex(of: self) ?? 0) + 1))) }

    /// The iPhone tab this page belongs to (for widget links and notifications).
    var tab: Tab {
        switch self {
        case .home: .home
        case .overview, .transactions, .recurring, .reports, .rules: .spending
        case .budget: .budget
        case .investments: .investments
        case .accounts: .accounts
        }
    }

    init(_ tab: Tab) {
        switch tab {
        case .home: self = .home
        case .spending: self = .overview
        case .budget: self = .budget
        case .investments: self = .investments
        case .accounts: self = .accounts
        }
    }
}

/// What the window shows, shared by the window, its menus and its toolbar.
@Observable
@MainActor
final class MacRouter {
    var section: MacSection = MacRouter.launchSection {
        didSet { if section != oldValue { path = NavigationPath() } }
    }
    /// Screens pushed on the current page (a merchant, an account).
    var path = NavigationPath()
    var showAsk = MacRouter.launchAsk
    /// Asks the window to open the file picker for a statement (File > Import Statement).
    var pickingStatement = false
    var importFile: ImportFile?
    /// Asks the window to open Export Data (File > Export Data…).
    var exporting = false

    /// Debug builds only: `-section transactions` opens a page and `-ask` opens Ask at launch, for screenshots.
    private static var launchSection: MacSection {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-section"), i + 1 < args.count, let s = MacSection(rawValue: args[i + 1]) { return s }
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count, let t = Tab(rawValue: args[i + 1]) { return MacSection(t) }
        #endif
        return .home
    }

    private static var launchAsk: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-ask")
        #else
        false
        #endif
    }
}
