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
    @State private var smart = SmartSearchState()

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
                case .transactions: SpendingTransactionsSection(query: query, smart: smart)
                case .recurring: SpendingRecurringSection()
                case .reports: SpendingReportsSection()
                }
            }
            #if DEBUG
            .offset(y: -SpendingView.debugSkip)
            #endif
        }
        .modifier(SpendingSearch(enabled: section == .transactions, text: $query))
        .onSubmit(of: .search) { Task { await smart.interpret(query, insights: app.insights) } }
        .onChange(of: query) { if query != smart.sourceText { smart.clear() } }
        .spendingDestinations()
        .askButton()
        .toolbar {
            ToolbarItem(placement: .barTrailing) {
                Menu {
                    NavigationLink(value: SpendingRoute.rules) { Label("Category rules", systemImage: "list.bullet.rectangle") }
                    NavigationLink(value: SpendingRoute.review) { Label("Apple Intelligence categories", systemImage: "sparkles") }
                } label: {
                    Image(systemName: "tag")
                }
                .accessibilityLabel("Categorization")
            }
        }
    }
}

/// Screens pushed from Spending.
enum SpendingRoute: Hashable {
    case merchant(String)
    case bill(String)
    case rules
    case review
}

extension View {
    /// The screens a Spending page can open: a merchant, a bill, the rules, Apple Intelligence's categories.
    func spendingDestinations() -> some View {
        navigationDestination(for: SpendingRoute.self) { route in
            switch route {
            case .merchant(let key): MerchantDetailView(merchant: key)
            case .bill(let id): BillDetailView(id: id)
            case .rules: RulesView()
            case .review: AIReviewView()
            }
        }
    }
}

/// A typed search turned into filters, by Apple Intelligence or the built-in parser.
@Observable
@MainActor
final class SmartSearchState {
    var query: TransactionQuery?
    private(set) var usedModel = false
    private(set) var interpreting = false
    /// The text that produced `query`; editing the search field away from it clears the result.
    private(set) var sourceText = ""

    func interpret(_ text: String, insights: Insights) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !interpreting else { return }
        interpreting = true
        defer { interpreting = false }
        let outcome = await SmartSearch.interpret(trimmed, insights: insights)
        sourceText = text
        usedModel = outcome.usedModel
        query = outcome.query
    }

    func clear() {
        query = nil
        sourceText = ""
    }
}

private struct SpendingSearch: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if enabled {
            #if os(iOS)
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Try \u{201C}coffee over $5 last month\u{201D}")
            #else
            content.searchable(text: $text, prompt: "Try \u{201C}coffee over $5 last month\u{201D}")
            #endif
        } else {
            content
        }
    }
}
