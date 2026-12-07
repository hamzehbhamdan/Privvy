import MoneyCore
import SwiftUI

enum SpendingSection: String, CaseIterable, Hashable {
    case overview, transactions, recurring, reports

    var label: String {
        switch self {
        case .overview: "Overview"
        case .transactions: "Transactions"
        case .recurring: "Recurring"
        case .reports: "Reports"
        }
    }
}

struct SpendingView: View {
    @Environment(AppModel.self) private var app
    @State private var section: SpendingSection = SpendingView.launchSection
    @State private var query = ""

    /// Debug builds only: `-spendingSection recurring` opens a section at launch, for simulator screenshots.
    private static var launchSection: SpendingSection {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-spendingSection"), i + 1 < args.count,
           let s = SpendingSection(rawValue: args[i + 1]) { return s }
        #endif
        return .overview
    }

    #if DEBUG
    /// `-spendingSkip 700` shifts the content up so lower cards show in a screenshot.
    private static var debugSkip: CGFloat {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-spendingSkip"), i + 1 < args.count, let v = Double(args[i + 1]) { return CGFloat(v) }
        return 0
    }
    #endif

    var body: some View {
        Page(title: "Spending") {
            SegmentedTrack(options: SpendingSection.allCases.map { ($0, $0.label) }, selection: $section)
            Group {
                switch section {
                case .overview: SpendingOverviewSection()
                case .transactions: SpendingTransactionsSection(query: query)
                case .recurring: SpendingRecurringSection()
                case .reports: SpendingReportsSection()
                }
            }
            #if DEBUG
            .offset(y: -SpendingView.debugSkip)
            #endif
        }
        .refreshable { await app.refresh() }
        .modifier(SpendingSearch(enabled: section == .transactions, text: $query))
    }
}

private struct SpendingSearch: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search merchants and notes")
        } else {
            content
        }
    }
}
