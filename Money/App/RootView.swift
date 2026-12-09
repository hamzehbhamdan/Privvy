import MoneyCore
import SwiftUI

/// Tab bar with the five sections plus Ask (spec 9).
struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var tab: Tab = RootView.launchTab
    @State private var showAsk = RootView.launchAsk
    /// The charge a tapped alert points at.
    @State private var alertTransaction: Transaction?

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
        // Ask is a sparkles button at the top right of every tab (`askButton()`), so it never covers amounts (spec 8.4).
        TabView(selection: $tab) {
            SwiftUI.Tab("Home", systemImage: "house", value: Tab.home) { NavigationStack { HomeView(tab: $tab).askButton() } }
            SwiftUI.Tab("Spending", systemImage: "creditcard", value: Tab.spending) { NavigationStack { SpendingView() } }
            SwiftUI.Tab("Budget", systemImage: "chart.bar.doc.horizontal", value: Tab.budget) { NavigationStack { BudgetView() } }
            SwiftUI.Tab("Invest", systemImage: "chart.pie", value: Tab.investments) { NavigationStack { InvestmentsView().askButton() } }
            SwiftUI.Tab("Accounts", systemImage: "building.columns", value: Tab.accounts) { NavigationStack { AccountsView() } }
        }
        .tint(Theme.accent)
        .environment(\.openAsk, AskAction { showAsk = true })
        // Widgets open money://home, money://budget, money://spending. Only switches tabs; carries no data.
        .onOpenURL { url in
            guard url.scheme == "money", let target = Tab(rawValue: url.host() ?? "") else { return }
            showAsk = false
            tab = target
        }
        .sheet(isPresented: $showAsk) { AskView() }
        // A tapped notification: the recap opens Home, an alert opens Spending with its charge.
        .task(id: app.openRequest?.id) {
            guard let request = app.openRequest else { return }
            await app.load()
            showAsk = false
            tab = request.tab
            if let id = request.transactionID {
                alertTransaction = app.ledger.transactions.first { $0.id == id || $0.pendingTransactionID == id }
            }
            app.openRequest = nil
        }
        .sheet(item: $alertTransaction) { SpendingEditSheet(txn: $0) }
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
        .onChange(of: app.toast) { _, new in
            if let new { AccessibilityNotification.Announcement(new).post() }
        }
        // What the first sync with the Mac did, once.
        .deviceSyncFirstSyncToast()
    }
}
