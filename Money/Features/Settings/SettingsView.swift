import MoneyCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(AppLock.self) private var lock

    @State private var showExport = false
    @State private var showImporter = false
    @State private var importURL: URL?
    @State private var importPassword = ""
    @State private var showDelete = false
    @AppStorage(PriceHistory.backfillKey) private var backfillPrices = false

    var body: some View {
        @Bindable var lock = lock
        @Bindable var app = app
        Page(title: "Settings") {
            demoCard
            SettingsKeysCard(environment: .production)
            Card("Security") {
                EmptyView()
            } content: {
                Toggle("Lock with Face ID", isOn: $lock.isEnabled)
                    .font(Typography.body).tint(Theme.accent)
            }
            Card("Widgets", info: "Widgets read a small summary the app saves after each sync: net worth, this month's budget and the next few bills. It holds no bank sign-ins or account numbers.\n\nHome Screen widgets show amounts without Face ID, so turn this off if others see your phone. On the Lock Screen, amounts are hidden until you unlock.") {
                EmptyView()
            } content: {
                Toggle("Show amounts in widgets", isOn: $app.widgetsEnabled)
                    .font(Typography.body).tint(Theme.accent)
            }
            Card("Investment history", info: "Before your first sync, the app rebuilds what your investments were worth from your holdings and the trades your broker reports, priced with each fund's daily closing price.\n\nOff by default. When on, the ticker symbols of the funds you hold are sent to Yahoo Finance to get prices; amounts and account details never are. With it off, past values are estimated from the S&P 500 and shown dashed.") {
                EmptyView()
            } content: {
                Toggle("Look up prices for my funds", isOn: $backfillPrices)
                    .font(Typography.body).tint(Theme.accent)
                    .onChange(of: backfillPrices) { Task { await app.recompute() } }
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
                Text("Your data stays on this phone. Plaid keys and bank sign-ins are kept in the Keychain and never leave the device. The app has no analytics.")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showExport) { SettingsExportSheet() }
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
                Task {
                    do { try await app.importBackup(from: url, password: pw) }
                    catch { app.show("Couldn't restore: wrong password or not a Money backup.") }
                }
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
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(12).background(Theme.fill, in: .rect(cornerRadius: 12))
                SecureField(saved ? "Secret (saved, enter to replace)" : "Secret", text: $secret)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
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
            .navigationBarTitleDisplayMode(.inline)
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
                }
                Section("Type DELETE to confirm") {
                    TextField("DELETE", text: $typed).textInputAutocapitalization(.characters).autocorrectionDisabled()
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}
