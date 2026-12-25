import AppIntents
import MoneyCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(AppLock.self) private var lock

    @State private var showExport = false
    @State private var showDataExport = false
    @State private var showImporter = false
    @State private var importURL: URL?
    @State private var importPassword = ""
    @State private var showDelete = false
    @State private var showResync = false
    @State private var confirmDeleteOldChats = false
    @State private var confirmDeleteConversations = false
    @State private var confirmForgetWordings = false
    /// This device's "Sync Ask conversations" (Settings › Sync with Mac): what deleting and forgetting reach.
    @AppStorage(AskChatStore.syncKey) private var syncAsk = true
    @AppStorage(SyncedSetting.backfillPrices.rawValue) private var backfillPrices = false

    /// What deleting and forgetting here reach: nothing beyond this device while device sync or Ask's switch is off,
    /// nor until sync has read Ask again after it was off (`AskChatStore.deletesReach`).
    private var askReach: AskConversationsNote.Reach {
        guard syncAsk else { return .thisDevice }
        return AskChatStore.deletesReach(syncOn: app.deviceSync.isOn, state: app.deviceSync.state)
    }

    var body: some View {
        @Bindable var lock = lock
        @Bindable var app = app
        Page(title: "Settings") {
            demoCard
            if !app.isDemo { SettingsKeysCard(environment: .production) }
            Card("Security") {
                EmptyView()
            } content: {
                // Turning the lock off asks for Face ID or the passcode first.
                Toggle("Lock with Face ID", isOn: Binding(
                    get: { lock.isEnabled },
                    set: { on in
                        if on { lock.isEnabled = true; return }
                        Task { if await lock.confirmIdentity(reason: "Turn off the lock") { lock.isEnabled = false } }
                    }))
                    .font(Typography.body).tint(Theme.accent)
            }
            Card("Widgets", info: "Widgets read a small summary the app saves after each sync: net worth, this month's budget and the next few bills. It holds no bank sign-ins or account numbers.\n\nHome Screen widgets show amounts without Face ID, so turn this off if others see your phone. On the Lock Screen, amounts are hidden until you unlock.") {
                EmptyView()
            } content: {
                Toggle("Show amounts in widgets", isOn: $app.widgetsEnabled)
                    .font(Typography.body).tint(Theme.accent)
            }
            SettingsNotificationsCard()
            Card("Sync", info: "The first time you connect an account, the app downloads its full history, up to two years. After that it downloads only what changed since the last sync, so nothing is missed if you sync in the middle of the day.\n\nDownload again if something looks wrong. Your categories, notes and rules are kept.") {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    NavigationLink { AccountHistoryView() } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Account history").font(Typography.body).foregroundStyle(Theme.ink)
                                Text("How far back each account goes, and reset one")
                                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if app.isSyncing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Syncing\u{2026}").font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                    } else {
                        Button("Resync all history") { showResync = true }
                            .buttonStyle(.pillGhost)
                            .disabled(app.isDemo)
                    }
                    if app.isDemo {
                        Text("Demo data doesn't sync.").font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                }
            }
            #if os(iOS)
            // Sync between this iPhone and the Mac (the Mac has its own, in Settings › Sync).
            DeviceSyncSection()
            #endif
            Card("Siri & Shortcuts", info: "Siri and the Shortcuts app can answer from the same numbers you see here: spending, net worth, bills due and your budget, or any question you'd ask in Ask.\n\nSiri reads amounts out loud, so it answers only while your iPhone is unlocked. Nothing leaves your phone.") {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Say \u{201C}What's my net worth in Privvy\u{201D}, \u{201C}How much did I spend in Privvy\u{201D}, \u{201C}What's due in Privvy\u{201D}, \u{201C}Am I on budget in Privvy\u{201D} or \u{201C}Ask Privvy\u{201D}.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                    #if os(iOS)
                    ShortcutsLink()
                        .shortcutsLinkStyle(.automaticOutline)
                    #endif
                }
            }
            Card("Ask", info: "Type a question or pick one. Every figure is worked out on this phone from your own numbers. Apple Intelligence may add a short friendly line to a reply; it never adds a figure.") {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    Text(AskConversationsNote.text(reach: askReach, other: app.deviceSync.otherDevice))
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if app.typingAvailable { LanguageAssetSettingsRow() }
                    if !app.isDemo {
                        Button("Delete all conversations") { confirmDeleteConversations = true }
                            .buttonStyle(.pillGhost)
                            .disabled(app.askChats.conversations.isEmpty && !app.askChats.hasUnreadableCopy)
                        Button("Forget learned wordings") { confirmForgetWordings = true }
                            .buttonStyle(.pillGhost)
                            .disabled(app.askChats.learned.isEmpty)
                    }
                    if app.oldChats.exist && !app.isDemo {
                        Button("Delete old chats") { confirmDeleteOldChats = true }
                            .buttonStyle(.pillGhost)
                    }
                }
            }
            .confirmationDialog("Delete all conversations?", isPresented: $confirmDeleteConversations, titleVisibility: .visible) {
                Button("Delete All Conversations", role: .destructive) { app.askChats.deleteAll() }
            } message: {
                Text(AskConversationsNote.deleteAllMessage(reach: askReach, other: app.deviceSync.otherDevice))
            }
            .confirmationDialog("Forget learned wordings?", isPresented: $confirmForgetWordings, titleVisibility: .visible) {
                Button("Forget Wordings", role: .destructive) { app.askChats.forgetWordings() }
            } message: {
                Text(AskConversationsNote.forgetMessage(reach: askReach, other: app.deviceSync.otherDevice))
            }
            .confirmationDialog("Delete old chats?", isPresented: $confirmDeleteOldChats, titleVisibility: .visible) {
                Button("Delete Old Chats", role: .destructive) { app.oldChats.delete() }
            } message: {
                Text("Every saved chat on this phone is deleted. This can't be undone.")
            }
            Card("Investment history", info: "Before your first sync, the app rebuilds what your investments were worth from your holdings and the trades your broker reports, priced with each fund's daily closing price.\n\nOff by default. When on, the ticker symbols of the funds you hold, and of ones you've sold, are sent to Yahoo Finance to get prices; amounts and account details never are. With it off, past values are estimated from the S&P 500 and shown dashed.\n\nWhenever you have an investment account, the S&P 500's daily closes come from Yahoo Finance too. That request carries only the index ticker.") {
                EmptyView()
            } content: {
                Toggle("Look up prices for my funds", isOn: $backfillPrices)
                    .font(Typography.body).tint(Theme.accent)
                    .onChange(of: backfillPrices) { Task { await app.refreshPrices(recomputeAnyway: true) } }
            }
            Card("Export", info: "Saves your transactions, accounts, holdings, investment activity, net worth or bills as a CSV or Excel file, for a spreadsheet, your accountant or your taxes. Pick the dates, accounts, a merchant, a category or an investment.\n\nThe file isn't encrypted, so anyone you send it to can read it. It never holds full account numbers, only the last 4 digits. You can also ask for one in Ask, like \u{201C}Export my Starbucks transactions from last year to Excel\u{201D}.") {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    Text(app.isDemo ? "Exports the demo's made-up data." : "Your data as a CSV or Excel file.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                    Button("Export data") { showDataExport = true }.buttonStyle(.pill)
                }
            }
            if app.isDemo {
                Callout { Text("Backup and Delete everything are off during a demo, so they can't touch your real data.") }
            } else {
            Card("Backup", info: "A backup holds your transactions, rules, budgets and manual assets, encrypted with the password you choose.\n\nIt does not include Plaid keys or bank sign-ins, so you sign in to each bank again after restoring.") {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Button("Export") { showExport = true }.buttonStyle(.pill)
                        Button("Import") { showImporter = true }.buttonStyle(.pillGhost)
                    }
                    Text("Importing replaces what is on this phone.").font(Typography.tiny).foregroundStyle(Theme.muted)
                }
            }
            Card("Delete everything") {
                EmptyView()
            } content: {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Removes all data and Keychain items from this phone and disconnects every bank.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                    Button("Delete all data", role: .destructive) { showDelete = true }
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.rust)
                }
            }
            }
            Callout {
                // With the recovery key on, the main's bank sign-ins also go to iCloud, sealed to it (design §8).
                let sync = app.deviceSync
                let signIns = sync.isMain && sync.isRecoveryOn
                    ? DeviceSyncWording.Keys.signIns(recoveryOn: true, this: "phone")
                    : "Plaid keys and bank sign-ins are kept in the Keychain and never leave the device."
                Text(DeviceSyncWording.Keys.dataStays(this: "phone") + " " + signIns + " The app has no analytics.")
            }
        }
        .inlineTitle()
        .confirmationDialog("Download all history again?", isPresented: $showResync, titleVisibility: .visible) {
            Button("Download again") { Task { await app.resyncAllHistory() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every linked account downloads up to two years of transactions and investment activity again, and your history is rebuilt. Your categories, notes and rules are kept. This can take a few minutes.")
        }
        .sheet(isPresented: $showExport) { SettingsExportSheet() }
        .sheet(isPresented: $showDataExport) { ExportView() }
        .sheet(isPresented: $showDelete) { SettingsDeleteSheet() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { importPassword = ""; importURL = url }
            else if case .failure(let e) = result { app.show("Couldn't open the file: \(e.localizedDescription)") }
        }
        .alert("Backup password", isPresented: Binding(get: { importURL != nil }, set: { if !$0 { importURL = nil } })) {
            SecureField("Password", text: $importPassword)
            Button("Cancel", role: .cancel) { importURL = nil }
            Button("Restore") {
                guard let url = importURL else { return }
                let pw = importPassword
                importPassword = ""
                importURL = nil
                Task { await app.importBackup(from: url, password: pw) }
            }
        } message: {
            Text("Enter the password you used when you exported this backup. It replaces the data on this phone.")
        }
    }

    private var demoCard: some View {
        Card("Demo", info: "Shows made-up banks, transactions and investments so you can show the app to someone without showing your money.\n\nYour real data stays on this phone unchanged, keeps syncing in the background, and comes back when you end the demo.\n\nWidgets show the demo numbers while it's on.") {
            if app.isDemo { StatusTag(text: "On", tone: .warn) }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if app.isDemo {
                    Button("End demo") { Task { await app.endDemo() } }.buttonStyle(.pill)
                    Text("You're looking at made-up data.").font(Typography.tiny).foregroundStyle(Theme.muted)
                } else {
                    Button("Start demo") { Task { await app.startDemo() } }.buttonStyle(.pill)
                        .disabled(app.isSyncing)
                }
            }
        }
    }
}

// MARK: Plaid keys

private struct SettingsKeysCard: View {
    @Environment(AppModel.self) private var app
    let environment: PlaidEnvironment
    @State private var clientID = ""
    @State private var secret = ""
    @State private var saved = false

    var body: some View {
        Card("Plaid keys · \(environment.rawValue.capitalized)",
             info: "Keys come from your Plaid dashboard. They are stored in the Keychain on this phone only, and the secret is never shown again after saving.") {
            if saved { StatusTag(text: "Saved", tone: .good) } else { StatusTag(text: "Not set", tone: .neutral) }
        } content: {
            VStack(spacing: 10) {
                TextField("Client ID", text: $clientID)
                    .autocaps(.never).autocorrectionDisabled()
                    .textFieldStyle(.plain)
                    .padding(12).background(Theme.fill, in: .rect(cornerRadius: 12))
                SecureField(saved ? "Secret (saved, enter to replace)" : "Secret", text: $secret)
                    .autocaps(.never).autocorrectionDisabled()
                    .textFieldStyle(.plain)
                    .padding(12).background(Theme.fill, in: .rect(cornerRadius: 12))
                Button(saved ? "Replace keys" : "Save keys") {
                    app.saveCredentials(clientID: clientID, secret: secret, environment: environment)
                    clientID = ""; secret = ""
                    saved = app.hasCredentials(environment)
                }
                .buttonStyle(.pill)
                .disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty || secret.trimmingCharacters(in: .whitespaces).isEmpty)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { saved = app.hasCredentials(environment) }
    }
}

// MARK: Export

private struct SettingsExportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var url: URL?
    @State private var error: String?

    private var valid: Bool { password.count >= 10 && password == confirm }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                    SecureField("Confirm password", text: $confirm)
                } footer: {
                    Text(password.isEmpty || password.count >= 10
                         ? "At least 10 characters. If you lose it, the backup cannot be opened."
                         : "Use at least 10 characters.")
                }
                if let error { Section { Text(error).foregroundStyle(Theme.rust) } }
                Section {
                    if let url {
                        ShareLink(item: url) { Label("Share backup file", systemImage: "square.and.arrow.up") }
                    } else {
                        Button {
                            working = true
                            error = nil
                            Task {
                                do { url = try await app.exportBackup(password: password) }
                                catch { self.error = "Couldn't create the backup: \(error.localizedDescription)" }
                                working = false
                            }
                        } label: {
                            HStack { Text("Create encrypted backup"); if working { Spacer(); ProgressView() } }
                        }
                        .disabled(!valid || working)
                    }
                }
            }
            .navigationTitle("Export backup")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: Delete

private struct SettingsDeleteSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This permanently deletes every account, transaction, budget and manual asset on this phone, and removes your Plaid keys and bank sign-ins from the Keychain. It cannot be undone.")
                    Text("Each linked bank is disconnected at Plaid. That does not free the slot: Plaid Trial allows 10 Items in total and a removed one still counts.")
                        .foregroundStyle(Theme.rust)
                    // Sync has been on: the Mac lets the iPhone's banks go too.
                    if let note = DeviceSyncWording.deleteAllNote(thisDevice: "iPhone", syncWasSetUp: app.deviceSync.syncWasSetUp) {
                        Text(note)
                    }
                }
                Section("Type DELETE to confirm") {
                    TextField("DELETE", text: $typed).autocaps(.characters).autocorrectionDisabled()
                }
                Section {
                    Button("Delete all data", role: .destructive) {
                        Task { await app.deleteAllData() }
                        dismiss()
                    }
                    .disabled(typed != "DELETE")
                }
            }
            .navigationTitle("Delete all data")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}

// MARK: Notifications

extension AppModel {
    /// A notification setting, for a Settings control: changing it saves the preferences.
    func notificationBinding<V>(_ path: WritableKeyPath<NotificationPrefs, V>) -> Binding<V> {
        Binding(get: { self.notificationPrefs[keyPath: path] }, set: { value in
            var p = self.notificationPrefs
            p[keyPath: path] = value
            Task { await self.setNotificationPrefs(p) }
        })
    }

    /// Whether one kind of alert is on, for a Settings toggle.
    func alertBinding(_ k: MoneyAlert.Kind) -> Binding<Bool> {
        Binding(get: { self.notificationPrefs.kinds.contains(k) }, set: { on in
            var p = self.notificationPrefs
            if on { p.kinds.insert(k) } else { p.kinds.remove(k) }
            Task { await self.setNotificationPrefs(p) }
        })
    }
}

/// Weekly recap and alerts. Everything is worked out on this phone after each sync; no server sends these.
private struct SettingsNotificationsCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    private static let thresholds: [Cents] = [10_000, 25_000, 50_000, 100_000, 250_000]

    var body: some View {
        let prefs = app.notificationPrefs
        Card("Notifications", info: "The weekly recap arrives Sundays at 6 PM: what you spent, where it went, bills due next week and how net worth moved.\n\nAlerts tell you about large charges, a charge several times bigger than usual at a place you shop, a new subscription, or a subscription that got more expensive. Regular bills at their usual amount never count as large.\n\nBoth are worked out on this phone after each sync, so nothing is sent to a server. They never show account numbers, and while your iPhone is locked they say only \u{201C}Open Privvy to see it\u{201D} unless you've changed Show Previews in iOS Settings.") {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                row("Weekly recap", detail: "Sundays at 6 PM", isOn: app.notificationBinding(\.recap))
                row("Alerts", detail: "Large or unusual charges, new subscriptions and price increases",
                    isOn: app.notificationBinding(\.alerts))
                if prefs.alerts {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Large charges", isOn: app.alertBinding(.largeCharge)).font(Typography.body).tint(Theme.accent)
                        if prefs.kinds.contains(.largeCharge) {
                            HStack {
                                Text("Over").font(Typography.sub).foregroundStyle(Theme.muted)
                                Picker("Over", selection: app.notificationBinding(\.largeChargeCents)) {
                                    ForEach(Self.thresholds, id: \.self) { Text(Fmt.money($0, cents: false)).tag($0) }
                                }
                                .pickerStyle(.menu).tint(Theme.accent)
                                Spacer()
                            }
                        }
                        Toggle("Unusual charges", isOn: app.alertBinding(.unusualCharge)).font(Typography.body).tint(Theme.accent)
                        Toggle("New subscriptions", isOn: app.alertBinding(.newSubscription)).font(Typography.body).tint(Theme.accent)
                        Toggle("Price increases", isOn: app.alertBinding(.priceIncrease)).font(Typography.body).tint(Theme.accent)
                    }
                    .padding(.leading, 12)
                }
                if prefs.recap || prefs.alerts {
                    row("Hide amounts and merchants", detail: "Notifications only say there's something to look at",
                        isOn: app.notificationBinding(\.hideDetails))
                }
                if app.notificationsDenied {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Notifications for Privvy are off in iOS Settings.")
                            .font(Typography.sub).foregroundStyle(Theme.rust)
                        Button("Open iOS Settings") {
                            if let url = PlatformLinks.notificationSettings { openURL(url) }
                        }
                        .font(.system(size: 14, weight: .medium)).tint(Theme.accent)
                    }
                }
                if app.isDemo && (prefs.recap || prefs.alerts) {
                    Text("Nothing is sent for demo data. Notifications start again when the demo ends.")
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                }
            }
        }
        .task { await app.refreshNotificationStatus() }
    }

    private func row(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typography.body)
                Text(detail).font(Typography.tiny).foregroundStyle(Theme.muted)
            }
        }
        .tint(Theme.accent)
    }
}
