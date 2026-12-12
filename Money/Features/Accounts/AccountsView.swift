import MoneyCore
import SwiftUI
import UniformTypeIdentifiers

struct AccountsView: View {
    @Environment(AppModel.self) private var app
    @State private var itemToRemove: Item?
    @State private var manualSheet: AccountsManualDraft?
    @State private var pickingStatement = false
    @State private var importFile: ImportFile?

    private var ledger: Ledger { app.ledger }

    var body: some View {
        Page(title: "Accounts") {
            // The Mac keeps Sync in the toolbar and the last update in the sidebar, and can't link a bank yet.
            if !Device.isMac { summaryRow }
            if ledger.items.isEmpty {
                Card("Institutions") {
                    Callout {
                        if Device.isMac {
                            Text("No institutions yet. Import a statement, or restore a backup from your iPhone in Finances > Settings > Data. Your data stays on this Mac.")
                        } else {
                            Text("No institutions yet. Link a bank to start. Your data stays on this \(Device.noun).")
                        }
                    }
                }
                .slot(.main)
            }
            ForEach(ledger.items) { item in
                AccountsInstitutionCard(item: item) { itemToRemove = item }.slot(.main)
            }
            AccountsStatementsCard { pickingStatement = true }.slot(.side)
            AccountsManualAssetsCard(sheet: $manualSheet).slot(.side)
            // The Mac has its own Settings window (Finances > Settings).
            if !Device.isMac {
            NavigationLink(value: "settings") {
                Card("Settings") {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.faint)
                } content: {
                    Text("Demo, Plaid keys, Face ID lock, notifications, Siri, backup and delete.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                }
            }
            .buttonStyle(.plain)
            }
        }
        .navigationDestination(for: String.self) { id in
            if id == "settings" { SettingsView() } else { AccountDetailView(accountID: id) }
        }
        .navigationDestination(for: UUID.self) { ManualAssetDetailView(assetID: $0) }
        .askButton()
        .toolbar {
            if !Device.isMac {
                ToolbarItem(placement: .barTrailing) {
                    NavigationLink(value: "settings") { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
        }
        .sheet(item: $manualSheet) { _ in AccountsManualAssetSheet().macSheet(width: 460, height: 540) }
        .fileImporter(isPresented: $pickingStatement, allowedContentTypes: [.pdf, .commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result { importFile = ImportFile(url: url) }
        }
        .sheet(item: $importFile) { ImportFlowView(url: $0.url).macSheet(width: 640, height: 720) }
        #if DEBUG
        .task {
            // `-importFile name.pdf` opens a file from the app's Documents folder in the import flow (simulator testing).
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-importFile"), i + 1 < args.count,
               let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                importFile = ImportFile(url: docs.appendingPathComponent(args[i + 1]))
            }
        }
        #endif
        .confirmationDialog("Remove \(itemToRemove?.institutionName ?? "institution")?",
                            isPresented: Binding(get: { itemToRemove != nil }, set: { if !$0 { itemToRemove = nil } }),
                            titleVisibility: .visible, presenting: itemToRemove) { item in
            Button("Remove institution", role: .destructive) { Task { await app.removeItem(id: item.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            // Says what `removeItem` will do with it (`ItemOwnership.removal`).
            switch app.ownership(of: item.id) {
            case .imported:
                Text("This deletes the imported account and its transactions from this \(Device.noun). Your saved statement layout stays.")
            case .demo:
                Text("This removes it from the demo. Your own data isn't touched.")
            case .linkedHere:
                Text("This disconnects the bank and deletes its accounts and transactions from this \(Device.noun).\n\nIt does not free the Plaid slot: Trial allows 10 Items in total, and a removed one still counts.")
            case .othersCopy:
                Text("This deletes its accounts and transactions from this \(Device.noun). Finances has no sign-in for this bank here, so it stays connected at Plaid.")
            }
        }
    }

    private var summaryRow: some View {
        HStack(spacing: 10) {
            if !app.banksLiveOnPhone {
                Button {
                    Task { await app.linkNewInstitution() }
                } label: {
                    Label("Link a bank", systemImage: "plus").lineLimit(1).fixedSize()
                }
                .buttonStyle(.pill)
                .disabled(app.isDemo || app.isLinking)
            }
            Button {
                Task { await app.refresh() }
            } label: {
                Label("Sync", systemImage: "arrow.triangle.2.circlepath").lineLimit(1).fixedSize()
            }
            .buttonStyle(.pillGhost)
            // On the Mac with sync on, Sync reaches the iPhone, even before its banks have arrived.
            .disabled(app.isSyncing || !(app.hasLinkedItems || app.banksLiveOnPhone))
            Spacer()
            if app.isSyncing {
                ProgressView().controlSize(.small)
                Text("Syncing…").font(Typography.tiny).foregroundStyle(Theme.muted)
            } else {
                Text("Updated \(Fmt.ago(app.lastSyncAt))").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: Institutions

private struct AccountsInstitutionCard: View {
    @Environment(AppModel.self) private var app
    let item: Item
    let remove: () -> Void

    var body: some View {
        let accounts = app.ledger.accounts.filter { $0.itemID == item.id }
        Card(item.institutionName) {
            if item.isImported { StatusTag(text: "Imported", tone: .neutral) } else { AccountsItemTag(status: item.status) }
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                Text(item.isImported ? "Last import \(Fmt.ago(item.lastSyncAt))"
                     : item.lastSyncAt == nil ? "Not synced yet" : "Last sync \(Fmt.ago(item.lastSyncAt))")
                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                if item.status == .loginRequired || item.status == .pendingExpiration {
                    WarningBox(text: item.status == .loginRequired
                               ? "Sign in again to keep these accounts syncing."
                               : "Access to this bank expires soon. Reconnect to avoid a gap.")
                    if app.banksLiveOnPhone {
                        Text(Self.onIPhone).font(Typography.tiny).foregroundStyle(Theme.muted)
                    } else if Device.isMac {
                        // Plaid Link runs on the iPhone only for now.
                        Text("Sign in again from Finances on your iPhone.").font(Typography.tiny).foregroundStyle(Theme.muted)
                    } else {
                        Button("Relink") { Task { await app.relink(itemID: item.id) } }
                            .buttonStyle(.pill)
                            .disabled(app.isLinking)
                    }
                } else if item.status == .error {
                    WarningBox(text: item.lastErrorCode.map { "This bank reported an error (\($0))." } ?? "This bank reported an error.")
                }
                VStack(spacing: 0) {
                    ForEach(accounts) { a in
                        NavigationLink(value: a.id) { AccountsAccountRow(account: a) }
                            .buttonStyle(.plain)
                        if a.id != accounts.last?.id { Divider().overlay(Theme.line) }
                    }
                }
                if app.ownership(of: item.id).removal(plaidHere: app.plaidHere) == .onIPhone {
                    Text(Self.onIPhone).font(Typography.tiny).foregroundStyle(Theme.muted).padding(.top, 4)
                } else {
                    Button(item.isImported ? "Remove account" : "Remove institution", role: .destructive, action: remove)
                        .font(Typography.sub)
                        .foregroundStyle(Theme.rust)
                        .padding(.top, 4)
                }
            }
        }
    }

    /// On the Mac with sync on, banks belong to the iPhone.
    static let onIPhone = "Linking, fixing and removing banks happens on your iPhone."
}

struct AccountsItemTag: View {
    let status: ItemStatus
    var body: some View {
        switch status {
        case .ok: StatusTag(text: "Connected", tone: .good)
        case .loginRequired: StatusTag(text: "Login required", tone: .warn)
        case .pendingExpiration: StatusTag(text: "Expires soon", tone: .warn)
        case .error: StatusTag(text: "Error", tone: .bad)
        }
    }
}

private struct AccountsAccountRow: View {
    let account: Account

    var body: some View {
        HStack(spacing: 12) {
            InitialDot(name: account.name, color: account.kind.isLiability ? Theme.rust : Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(accountsSubtitle(account)).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(account.currentCents == nil ? "–" : Fmt.money(account.netWorthCents))
                    .font(Typography.amount)
                    .foregroundStyle(account.kind.isLiability ? Theme.rust : Theme.ink)
                if !account.isCounted {
                    Text(account.isHidden ? "Hidden" : "Not counted").font(Typography.tiny).foregroundStyle(Theme.muted)
                }
            }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
        }
        .padding(.vertical, 9)
        .contentShape(.rect)
        .opacity(account.isHidden ? 0.6 : 1)
    }
}

func accountsSubtitle(_ a: Account) -> String {
    var parts: [String] = []
    let kind = (a.subtype?.isEmpty == false ? a.subtype! : a.kind.rawValue).capitalized
    parts.append(kind)
    if let mask = a.mask, !mask.isEmpty { parts.append("••\(mask)") }
    return parts.joined(separator: " · ")
}

// MARK: Manual assets

struct AccountsManualDraft: Identifiable {
    let id = UUID()
}

private struct AccountsManualAssetsCard: View {
    @Environment(AppModel.self) private var app
    @Binding var sheet: AccountsManualDraft?
    @State private var assetToDelete: ManualAsset?

    var body: some View {
        let assets = app.ledger.manualAssets
        Card("Manual assets", info: "Things the bank does not report, like cash or a car. Give each one a value as of a date, and add new values as it changes; net worth uses the latest value on or before each day.") {
            Button { sheet = AccountsManualDraft() } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(Theme.accent)
            .accessibilityLabel("Add manual asset")
        } content: {
            if assets.isEmpty {
                Callout { Text("No manual assets.") }
            } else {
                VStack(spacing: 0) {
                    ForEach(assets) { a in
                        NavigationLink(value: a.id) {
                            MoneyRow(title: a.name, subtitle: app.ledger.manualValues(a).last.map { "As of \(Fmt.dated($0.day))" }
                                     ?? "Updated \(Fmt.ago(a.updatedAt))") {
                                Text(Fmt.money(a.valueCents)).font(Typography.amount).foregroundStyle(Theme.ink)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Delete", role: .destructive) { assetToDelete = a }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Delete \(assetToDelete?.name ?? "asset")?",
                            isPresented: Binding(get: { assetToDelete != nil }, set: { if !$0 { assetToDelete = nil } }),
                            titleVisibility: .visible, presenting: assetToDelete) { asset in
            Button("Delete asset", role: .destructive) { Task { await app.deleteManualAsset(asset.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This deletes the asset and all its values from this \(Device.noun), and it stops counting in past net worth.")
        }
    }
}

private struct AccountsManualAssetSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var value = ""
    @State private var asOf = Date()
    @State private var included = true

    private var parsed: Cents? { Cents(dollars: value) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("Value", text: $value).keypad(.decimal)
                    DatePicker("As of", selection: $asOf, in: ...Date(), displayedComponents: .date)
                    Toggle("Include in net worth", isOn: $included)
                } footer: {
                    Text("Net worth counts this asset from the date you pick. You can add later values on its page.")
                }
            }
            .navigationTitle("Add asset")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || parsed == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        guard let cents = parsed else { return }
        let asset = ManualAsset(name: name.trimmingCharacters(in: .whitespaces), valueCents: cents,
                                includeInNetWorth: included, updatedAt: Date())
        let day = DayKey.today(now: asOf)
        Task { await app.saveManualAsset(asset, day: day) }
        dismiss()
    }
}


// MARK: Statements

struct ImportFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// Import CSV or PDF statements for banks Plaid can't reach, and manage the layouts learned from them.
private struct AccountsStatementsCard: View {
    @Environment(AppModel.self) private var app
    let pick: () -> Void
    @State private var templates: [StatementTemplate] = []
    @State private var valueLayouts: [ValueLayout] = []

    var body: some View {
        Card("Statements", info: "For a bank Plaid can't connect, download a PDF or CSV statement from its website and import it here. Everything is read on this \(Device.noun).\n\nThe first time, you check two rows and name the layout. After that, statements from that bank import with a quick spot check.\n\nInvestment, retirement and policy statements (a 401(k) or a life policy, say) import as balance only: their value on the statement date fixes that account's history in net worth.") {
            Button(action: pick) {
                Image(systemName: "square.and.arrow.down").font(.system(size: 15, weight: .semibold))
            }
            .tint(Theme.accent)
            .disabled(app.isDemo)
            .accessibilityLabel("Import a statement")
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                Button("Import a statement", action: pick).buttonStyle(.pillGhost).disabled(app.isDemo)
                // The person's own, synced: a demo neither shows them nor forgets them.
                if !app.isDemo, !templates.isEmpty || !valueLayouts.isEmpty {
                    Text("Saved layouts").font(Typography.tiny).foregroundStyle(Theme.muted)
                    ForEach(templates) { t in
                        HStack {
                            Image(systemName: t.kind == .pdf ? "doc.richtext" : "tablecells")
                                .foregroundStyle(Theme.muted).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                                Text(t.accountID.flatMap { app.ledger.account($0)?.name }.map { "Imports into \($0)" } ?? t.kind.rawValue.uppercased())
                                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Menu {
                                Button("Forget layout", systemImage: "trash", role: .destructive) { forget(t) }
                            } label: {
                                Image(systemName: "ellipsis").frame(width: 32, height: 32)
                            }
                            .tint(Theme.muted)
                            .inlineMenu()
                        }
                    }
                    ForEach(valueLayouts) { v in
                        HStack {
                            Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Theme.muted).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(v.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                                Text(v.accountID.flatMap { app.ledger.account($0)?.name }.map { "Values for \($0)" } ?? "Balance only")
                                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Menu {
                                Button("Forget layout", systemImage: "trash", role: .destructive) { forget(v) }
                            } label: {
                                Image(systemName: "ellipsis").frame(width: 32, height: 32)
                            }
                            .tint(Theme.muted)
                            .inlineMenu()
                        }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: app.ledger.transactions.count) { reload() }
        .onChange(of: app.ledger.snapshots.count) { reload() }
    }

    private func reload() {
        let lib = ImportLibrary.load()
        templates = lib.templates
        valueLayouts = lib.valueLayouts
    }

    private func forget(_ v: ValueLayout) {
        var lib = ImportLibrary.load()
        lib.valueLayouts.removeAll { $0.id == v.id }
        try? lib.save()
        valueLayouts = lib.valueLayouts
        app.deviceSync.noteLocalChange()
    }

    private func forget(_ t: StatementTemplate) {
        var lib = ImportLibrary.load()
        lib.templates.removeAll { $0.id == t.id }
        try? lib.save()
        templates = lib.templates
        app.deviceSync.noteLocalChange()
    }
}
