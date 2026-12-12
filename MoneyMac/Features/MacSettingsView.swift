import MoneyCore
import SwiftUI
import UniformTypeIdentifiers

/// Finances > Settings (⌘,): the iPhone's Settings screen as a Mac settings window, one tab per kind of setting.
struct MacSettingsView: View {
    @Environment(AppLock.self) private var lock
    /// The tab showing, kept so Ask can open Settings at Intelligence.
    @AppStorage(MacSettingsView.tabKey) private var tab = "general"

    static let tabKey = "settings.tab"
    static let intelligenceTab = "intelligence"

    var body: some View {
        Group {
            if lock.isLocked {
                VStack(spacing: 14) {
                    Image(systemName: "lock.fill").font(.system(size: 28)).foregroundStyle(Theme.muted)
                    Text("Finances is locked").font(.system(size: 15, weight: .semibold))
                    Button("Unlock") { Task { await lock.unlock() } }
                        .keyboardShortcut(.defaultAction)
                }
                .frame(width: 560, height: 320)
            } else {
                TabView(selection: $tab) {
                    SwiftUI.Tab("General", systemImage: "gearshape", value: "general") { MacGeneralSettings() }
                    SwiftUI.Tab("Notifications", systemImage: "bell.badge", value: "notifications") { MacNotificationSettings() }
                    SwiftUI.Tab("Intelligence", systemImage: "sparkles", value: Self.intelligenceTab) { MacIntelligenceSettings() }
                    SwiftUI.Tab("Banks", systemImage: "building.columns", value: "banks") { MacBankSettings() }
                    SwiftUI.Tab("Sync", systemImage: "arrow.triangle.2.circlepath", value: "sync") { MacDeviceSyncSettings() }
                    SwiftUI.Tab("Data", systemImage: "externaldrive", value: "data") { MacDataSettings() }
                }
                .frame(width: 560)
            }
        }
        .tint(Theme.accent)
    }
}

// MARK: General

private struct MacGeneralSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(AppLock.self) private var lock

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                LabeledContent {
                    if app.isDemo {
                        Button("End Demo") { Task { await app.endDemo() } }
                    } else {
                        Button("Start Demo") { Task { await app.startDemo() } }.disabled(app.isSyncing)
                    }
                } label: {
                    Text("Demo")
                    Text(app.isDemo ? "You're looking at made-up data." : "Made-up banks and spending, to show the app without showing your money.")
                }
            } footer: {
                Text("Your real data stays on this Mac unchanged and comes back when you end the demo.")
                    .settingsFooter()
            }

            Section("Privacy") {
                Toggle(isOn: Binding(
                    get: { lock.isEnabled },
                    set: { on in
                        if on { lock.isEnabled = true; return }
                        Task { if await lock.confirmIdentity(reason: "turn off the lock") { lock.isEnabled = false } }
                    })) {
                    Text("Lock with Touch ID")
                    Text("At launch, when your Mac sleeps or locks, and after \(CLIAccess.shared.settings.lockAfter.label) in another app. Lock any time with ⌃⌘L.")
                }
                MacLockAfterRow()
                Toggle(isOn: $app.widgetsEnabled) {
                    Text("Show amounts in widgets")
                    Text("Desktop and Notification Center widgets show amounts without Touch ID.")
                }
            }

            MacCommandLineSection()

            Section("Siri & Shortcuts") {
                Text("Ask Siri \u{201C}What's my net worth in Finances\u{201D}, \u{201C}How much did I spend in Finances\u{201D}, \u{201C}What's due in Finances\u{201D} or \u{201C}Ask Finances\u{201D}. The same questions are in the Shortcuts app.")
                    .foregroundStyle(Theme.muted)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Notifications

private struct MacNotificationSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    private static let thresholds: [Cents] = [10_000, 25_000, 50_000, 100_000, 250_000]

    var body: some View {
        let prefs = app.notificationPrefs
        Form {
            Section {
                Toggle(isOn: bind(\.recap)) {
                    Text("Weekly recap")
                    Text("Sundays at 6 PM: what you spent, bills due next week and how net worth moved.")
                }
                Toggle(isOn: bind(\.alerts)) {
                    Text("Alerts")
                    Text("Large or unusual charges, new subscriptions and price increases.")
                }
            }
            if prefs.alerts {
                Section("Alert me about") {
                    Toggle("Large charges", isOn: kind(.largeCharge))
                    if prefs.kinds.contains(.largeCharge) {
                        Picker("Larger than", selection: bind(\.largeChargeCents)) {
                            ForEach(Self.thresholds, id: \.self) { Text(Fmt.money($0, cents: false)).tag($0) }
                        }
                    }
                    Toggle("Unusual charges", isOn: kind(.unusualCharge))
                    Toggle("New subscriptions", isOn: kind(.newSubscription))
                    Toggle("Price increases", isOn: kind(.priceIncrease))
                }
            }
            if prefs.recap || prefs.alerts {
                Section {
                    Toggle(isOn: bind(\.hideDetails)) {
                        Text("Hide amounts and merchants")
                        Text("Notifications only say there's something to look at.")
                    }
                } footer: {
                    Text("Worked out on this Mac after each sync; nothing is sent to a server. Notifications never show account numbers.")
                        .settingsFooter()
                }
            }
            if app.notificationsDenied {
                Section {
                    LabeledContent("Notifications for Finances are off in System Settings.") {
                        Button("Open System Settings") { if let url = PlatformLinks.notificationSettings { openURL(url) } }
                    }
                    .foregroundStyle(Theme.rust)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .task { await app.refreshNotificationStatus() }
    }

    private func bind<V>(_ path: WritableKeyPath<NotificationPrefs, V>) -> Binding<V> {
        Binding(get: { app.notificationPrefs[keyPath: path] }, set: { value in
            var p = app.notificationPrefs
            p[keyPath: path] = value
            Task { await app.setNotificationPrefs(p) }
        })
    }

    private func kind(_ k: MoneyAlert.Kind) -> Binding<Bool> {
        Binding(get: { app.notificationPrefs.kinds.contains(k) }, set: { on in
            var p = app.notificationPrefs
            if on { p.kinds.insert(k) } else { p.kinds.remove(k) }
            Task { await app.setNotificationPrefs(p) }
        })
    }
}

// MARK: Banks

private struct MacBankSettings: View {
    @Environment(AppModel.self) private var app
    @AppStorage(SyncedSetting.backfillPrices.rawValue) private var backfillPrices = false
    @State private var clientID = ""
    @State private var secret = ""
    @State private var saved = false
    @State private var showHistory = false
    @State private var confirmResync = false

    var body: some View {
        Form {
            Section {
                TextField("Client ID", text: $clientID)
                SecureField(saved ? "Secret (saved; enter a new one to replace it)" : "Secret", text: $secret)
                LabeledContent {
                    Button(saved ? "Replace Keys" : "Save Keys") {
                        app.saveCredentials(clientID: clientID, secret: secret, environment: .production)
                        clientID = ""; secret = ""
                        saved = app.hasCredentials(.production)
                    }
                    .disabled(app.isDemo || clientID.trimmingCharacters(in: .whitespaces).isEmpty
                              || secret.trimmingCharacters(in: .whitespaces).isEmpty)
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(saved ? Theme.accent : Theme.faint).frame(width: 7, height: 7)
                        Text(saved ? "Keys saved in the Keychain" : "No keys saved")
                    }
                }
            } header: {
                Text("Plaid keys")
            } footer: {
                Text("From your Plaid dashboard. Kept in this Mac's Keychain only; the secret is never shown again.")
                    .settingsFooter()
            }

            Section {
                LabeledContent {
                    Button("Show\u{2026}") { showHistory = true }
                } label: {
                    Text("Account history")
                    Text("How far back each account goes, and reset one.")
                }
                LabeledContent {
                    Button("Download Again\u{2026}") { confirmResync = true }
                        .disabled(app.isDemo || app.isSyncing || !app.hasLinkedItems)
                } label: {
                    Text("Resync all history")
                    Text("Downloads up to two years again. Categories, notes and rules are kept.")
                }
                Toggle(isOn: $backfillPrices) {
                    Text("Look up prices for my funds")
                    Text("Sends only ticker symbols to Yahoo Finance, to rebuild past investment values.")
                }
                .onChange(of: backfillPrices) { Task { await app.refreshPrices(recomputeAnyway: true) } }
            } header: {
                Text("Sync")
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { saved = app.hasCredentials(.production) }
        .confirmationDialog("Download all history again?", isPresented: $confirmResync) {
            Button("Download Again") { Task { await app.resyncAllHistory() } }
        } message: {
            Text("Every linked account downloads up to two years of transactions again and your history is rebuilt. This can take a few minutes.")
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                AccountHistoryView()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showHistory = false } } }
            }
            .frame(width: 620, height: 640)
        }
    }
}

// MARK: Data

private struct MacDataSettings: View {
    @Environment(AppModel.self) private var app
    @State private var password = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var exported: URL?
    @State private var saving = false
    @State private var exportError: String?
    @State private var picking = false
    @State private var restoreURL: URL?
    @State private var restorePassword = ""
    @State private var showDelete = false
    @State private var exportingData = false

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Button("Export Data\u{2026}") { exportingData = true }
                        .disabled(app.ledger.accounts.isEmpty)
                } label: {
                    Text("Export to CSV or Excel")
                    Text(app.isDemo ? "Exports the demo's made-up data." : "Transactions, accounts, holdings, investment activity, net worth or bills, for any dates and accounts.")
                }
            } footer: {
                Text("The file isn't encrypted, so anyone you send it to can read it. It never holds full account numbers. Also in File \u{203A} Export Data (\u{21E7}\u{2318}E), or ask for one in Ask.")
                    .settingsFooter()
            }
            if app.isDemo {
                Section {
                    Text("Backup and Delete everything are off during a demo, so they can't touch your real data.")
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Section {
                    SecureField("Password", text: $password)
                    SecureField("Confirm password", text: $confirm)
                    LabeledContent {
                        Button(working ? "Encrypting\u{2026}" : "Export Backup\u{2026}") { export() }
                            .disabled(password.count < 10 || password != confirm || working)
                    } label: {
                        Text(password.isEmpty || password.count >= 10 ? "At least 10 characters. Without it the backup can't be opened."
                             : "Use at least 10 characters.")
                            .foregroundStyle(Theme.muted)
                    }
                    if let exportError { Text(exportError).foregroundStyle(Theme.rust) }
                } header: {
                    Text("Back up")
                } footer: {
                    Text("Transactions, rules, budgets and manual assets, encrypted with your password. Plaid keys and bank sign-ins are never included.")
                        .settingsFooter()
                }

                Section {
                    LabeledContent {
                        Button("Restore\u{2026}") { picking = true }
                    } label: {
                        Text("Restore from a backup")
                        Text("From this Mac or your iPhone. It replaces the data on this Mac.")
                    }
                }

                Section {
                    LabeledContent {
                        Button("Delete All Data\u{2026}", role: .destructive) { showDelete = true }
                    } label: {
                        Text("Delete everything")
                        Text("Removes all data and Keychain items from this Mac and disconnects every bank.")
                    }
                }
            }
            Section {
                // With the recovery key on, the main's bank sign-ins also go to iCloud, sealed to it (design §8).
                let sync = app.deviceSync
                let signIns = sync.isMain && sync.isRecoveryOn
                    ? DeviceSyncWording.Keys.signIns(recoveryOn: true, this: "Mac")
                    : "Plaid keys and bank sign-ins are kept in the Keychain and never leave the device."
                Text(DeviceSyncWording.Keys.dataStays(this: "Mac") + " " + signIns + " Finances has no analytics.")
                    .foregroundStyle(Theme.muted)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .fileMover(isPresented: $saving, file: exported) { result in
            if case .failure(let e) = result { exportError = "Couldn't save the backup: \(e.localizedDescription)" }
            password = ""; confirm = ""; exported = nil
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): restorePassword = ""; restoreURL = url
            case .failure(let e): app.show("Couldn't open the file: \(e.localizedDescription)")
            }
        }
        .alert("Backup password", isPresented: Binding(get: { restoreURL != nil }, set: { if !$0 { restoreURL = nil } })) {
            SecureField("Password", text: $restorePassword)
            Button("Cancel", role: .cancel) { restoreURL = nil }
            Button("Restore") { restore() }
        } message: {
            Text("Enter the password you used when you exported this backup. It replaces the data on this Mac.")
        }
        .sheet(isPresented: $showDelete) { MacDeleteSheet() }
        .sheet(isPresented: $exportingData) { ExportView().macSheet(width: 520, height: 700) }
    }

    private func export() {
        working = true
        exportError = nil
        Task {
            do {
                exported = try await app.exportBackup(password: password)
                saving = true
            } catch {
                exportError = "Couldn't create the backup: \(error.localizedDescription)"
            }
            working = false
        }
    }

    private func restore() {
        guard let url = restoreURL else { return }
        let pw = restorePassword
        restorePassword = ""
        restoreURL = nil
        Task {
            do { try await app.importBackup(from: url, password: pw) }
            catch let error as BackupError {
                switch error {
                case .wrongPassword, .malformed: app.show("Couldn't restore: wrong password or not a Finances backup.")
                case .unsupportedVersion: app.show("Couldn't restore: this backup is from a newer version of Finances.")
                default: app.show("Couldn't restore: \(error.localizedDescription)")
                }
            } catch { app.show("Couldn't restore: \(error.localizedDescription)") }
        }
    }
}

private struct MacDeleteSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    /// Some bank was linked on this Mac (read once, as the sheet opens): only then is anything disconnected at Plaid.
    /// The iPhone's banks are its own.
    @State private var linkedHere = false
    @State private var syncNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete all data?").font(.system(size: 15, weight: .semibold))
            Text("This permanently deletes every account, transaction, budget and manual asset on this Mac, and removes your Plaid keys and bank sign-ins from the Keychain. It can't be undone.")
            if linkedHere {
                Text("Each bank linked on this Mac is disconnected at Plaid. That doesn't free the slot: Plaid Trial allows 10 Items in total and a removed one still counts.")
                    .foregroundStyle(Theme.rust)
            }
            if let syncNote { Text(syncNote) }
            TextField("Type DELETE to confirm", text: $typed)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Delete All Data", role: .destructive) {
                    Task { await app.deleteAllData() }
                    dismiss()
                }
                .disabled(typed != "DELETE")
            }
        }
        .font(.system(size: 13))
        .padding(20)
        .frame(width: 440)
        .onAppear {
            linkedHere = app.hasBanksLinkedHere
            syncNote = DeviceSyncWording.deleteAllNote(thisDevice: "Mac", syncWasSetUp: app.deviceSync.syncWasSetUp)
        }
    }
}

extension Text {
    func settingsFooter() -> some View {
        font(.system(size: 11.5)).foregroundStyle(.secondary)
    }
}
