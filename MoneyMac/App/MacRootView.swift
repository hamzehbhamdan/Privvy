import MoneyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Mac window: sidebar of pages, the page itself, and Ask as a panel on the right that stays open while you
/// look around. Locked, the whole window is the unlock screen.
struct MacRootView: View {
    @Environment(AppModel.self) private var app
    @Environment(AppLock.self) private var lock
    @Environment(MacRouter.self) private var router

    var body: some View {
        Group {
            switch app.phase {
            case .starting:
                Theme.page.overlay(ProgressView())
            case .failed(let message):
                Theme.page.overlay(Text(message).padding(40).multilineTextAlignment(.center))
            case .ready:
                // Swapped out rather than covered: sheets close and nothing behind the lock stays reachable.
                if lock.isLocked {
                    LockScreen(lock: lock)
                } else {
                    MacWindowContent()
                }
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .background(Theme.page.ignoresSafeArea())
    }
}

private struct MacWindowContent: View {
    @Environment(AppModel.self) private var app
    @Environment(MacRouter.self) private var router
    /// The charge a tapped alert points at.
    @State private var alertTransaction: Transaction?
    @State private var dropping = false

    var body: some View {
        @Bindable var router = router
        NavigationSplitView {
            MacSidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 300)
        } detail: {
            NavigationStack(path: $router.path) {
                MacPage(section: router.section)
                    // The page shows its own serif title; the toolbar keeps the window title out of the way.
                    .toolbar(removing: .title)
                    .toolbar {
                        // Pushes the window's buttons to the trailing edge, where Mac apps keep them.
                        ToolbarSpacer(.flexible)
                        ToolbarItemGroup {
                            syncButton
                            Button {
                                router.showAsk.toggle()
                            } label: {
                                Label("Ask", systemImage: "sparkles")
                            }
                            .help("Ask about your money (⌘K)")
                        }
                    }
            }
            // A new page starts at its top, not on whatever the last page had pushed.
            .id(router.section)
        }
        .inspector(isPresented: $router.showAsk) {
            AskView()
                .buttonStyle(.borderless)
                .inspectorColumnWidth(min: 340, ideal: 400, max: 560)
        }
        // A hidden inspector keeps its view alive, so Ask's own onDisappear doesn't run: closing the panel (or the
        // window going away, as when Finances locks) is what frees the person's Ollama model.
        .onChange(of: router.showAsk) { _, open in
            if !open { app.ollama.release(.ask) }
        }
        .onDisappear { app.ollama.release(.ask) }
        .tint(Theme.accent)
        .environment(\.openAsk, AskAction { router.showAsk = true })
        // Widgets open money://home, money://budget, money://spending. Only switches pages; carries no data.
        .onOpenURL { url in
            guard url.scheme == "money", let target = Tab(rawValue: url.host() ?? "") else { return }
            router.section = MacSection(target)
        }
        // A clicked notification: the recap opens Home, an alert opens Transactions with its charge.
        .task(id: app.openRequest?.id) {
            guard let request = app.openRequest else { return }
            await app.load()
            router.section = request.transactionID == nil ? MacSection(request.tab) : .transactions
            if let id = request.transactionID {
                alertTransaction = app.ledger.transactions.first { $0.id == id || $0.pendingTransactionID == id }
            }
            app.openRequest = nil
        }
        .sheet(item: $alertTransaction) { SpendingEditSheet(txn: $0).macSheet(width: 460, height: 620) }
        .fileImporter(isPresented: $router.pickingStatement, allowedContentTypes: [.pdf, .commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result { router.importFile = ImportFile(url: url) }
        }
        .sheet(item: $router.importFile) { ImportFlowView(url: $0.url).macSheet(width: 640, height: 720) }
        .sheet(isPresented: $router.exporting) { ExportView().macSheet(width: 520, height: 700) }
        // Drop a statement anywhere on the window to import it.
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { ["pdf", "csv", "txt"].contains($0.pathExtension.lowercased()) }) else { return false }
            guard !app.isDemo else {
                app.show("End the demo to import a statement.")
                return false
            }
            router.importFile = ImportFile(url: url)
            return true
        } isTargeted: { dropping = $0 }
        .overlay { if dropping { MacDropHint() } }
        .overlay(alignment: .top) { MacToast() }
        // Debug, `-syncTestStore`: says the window shows the sync test profile's made-up data.
        .overlay(alignment: .bottomTrailing) { DeviceSyncTestProfileBanner().padding(12).allowsHitTesting(false) }
        // What the first sync with the iPhone did, once.
        .deviceSyncFirstSyncToast()
    }

    @ViewBuilder private var syncButton: some View {
        if app.isSyncing {
            ProgressView().controlSize(.small).help("Syncing…")
        } else {
            Button {
                Task { await app.refresh() }
            } label: {
                Label("Sync", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!(app.hasLinkedItems || app.banksLiveOnPhone))
            .help(app.banksLiveOnPhone ? "Sync with your iPhone (⌘R)"
                  : app.hasLinkedItems ? "Sync your banks (⌘R)" : "No linked banks to sync")
        }
    }
}

/// One sidebar page, with the screens it can push.
struct MacPage: View {
    @Environment(MacRouter.self) private var router
    let section: MacSection

    var body: some View {
        page
            // Buttons written into cards read as tinted text, as on the iPhone; the Mac would draw gray bezels.
            // Buttons with their own style (the pills) keep it.
            .buttonStyle(.borderless)
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .home:
            HomeView(tab: Binding(get: { router.section.tab }, set: { router.section = MacSection($0) }))
        case .overview:
            MacSpendingPage(title: "Spending") { SpendingOverviewSection() }
        case .transactions:
            MacTransactionsView()
        case .recurring:
            MacSpendingPage(title: "Recurring") { SpendingRecurringSection() }
        case .reports:
            MacSpendingPage(title: "Reports") { SpendingReportsSection() }
        case .rules:
            RulesView().spendingDestinations()
        case .budget:
            BudgetView()
        case .investments:
            InvestmentsView()
        case .accounts:
            AccountsView()
        }
    }
}

/// A Spending page on its own (the iPhone shows these as segments of one screen).
struct MacSpendingPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        Page(title: title) { content() }
            .spendingDestinations()
    }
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

private struct MacDropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18)
            .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
            .background(Theme.accentSoft.opacity(0.55), in: .rect(cornerRadius: 18))
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "doc.badge.plus").font(.system(size: 34, weight: .light))
                    Text("Drop a statement to import it").font(.system(size: 15, weight: .semibold))
                    Text("PDF or CSV. It's read on this Mac.").font(Typography.sub).foregroundStyle(Theme.muted)
                }
                .foregroundStyle(Theme.accent)
            }
            .padding(14)
            .allowsHitTesting(false)
    }
}

struct MacToast: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let toast = app.toast {
                Text(toast)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Theme.ink.opacity(0.92), in: .capsule)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { app.toast = nil }
            }
        }
        .animation(.snappy, value: app.toast)
        .onChange(of: app.toast) { _, new in
            if let new { AccessibilityNotification.Announcement(new).post() }
        }
    }
}
