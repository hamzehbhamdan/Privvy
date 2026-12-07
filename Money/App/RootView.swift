import MoneyCore
import SwiftUI

enum Tab: String, Hashable { case home, spending, budget, investments, accounts }

/// Tab bar with the five sections plus the floating Ask button (spec 9).
struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var tab: Tab = RootView.launchTab
    @State private var showAsk = RootView.launchAsk

    /// Debug builds only: `-tab spending` opens a tab and `-ask` opens Ask at launch, for simulator screenshots.
    private static var launchTab: Tab {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count, let t = Tab(rawValue: args[i + 1]) { return t }
        #endif
        return .home
    }

    private static var launchAsk: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-ask")
        #else
        return false
        #endif
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            TabView(selection: $tab) {
                SwiftUI.Tab("Home", systemImage: "house", value: Tab.home) { NavigationStack { HomeView(tab: $tab) } }
                SwiftUI.Tab("Spending", systemImage: "creditcard", value: Tab.spending) { NavigationStack { SpendingView() } }
                SwiftUI.Tab("Budget", systemImage: "chart.bar.doc.horizontal", value: Tab.budget) { NavigationStack { BudgetView() } }
                SwiftUI.Tab("Invest", systemImage: "chart.pie", value: Tab.investments) { NavigationStack { InvestmentsView() } }
                SwiftUI.Tab("Accounts", systemImage: "building.columns", value: Tab.accounts) { NavigationStack { AccountsView() } }
            }
            .tint(Theme.accent)

            AskButton { showAsk = true }
                .padding(.trailing, 18)
                .padding(.bottom, 92)
        }
        .sheet(isPresented: $showAsk) { AskView() }
        .overlay(alignment: .top) {
            if let toast = app.toast {
                Text(toast)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background(Theme.ink.opacity(0.92), in: .capsule)
                    .padding(.top, 8).padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { app.toast = nil }
            }
        }
        .animation(.snappy, value: app.toast)
    }
}
