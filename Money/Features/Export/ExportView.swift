import MoneyCore
import SwiftUI

/// The dates an export covers, as the picker offers them.
enum ExportPeriod: String, CaseIterable, Identifiable {
    case all, thisMonth, lastMonth, last3Months, thisYear, lastYear, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All dates"
        case .thisMonth: "This month"
        case .lastMonth: "Last month"
        case .last3Months: "Last 3 months"
        case .thisYear: "This year"
        case .lastYear: "Last year"
        case .custom: "Custom"
        }
    }

    /// nil for all dates and for custom, whose days come from the date pickers.
    func range(today: DayKey) -> DayRange? {
        let month = today.monthKey
        switch self {
        case .all, .custom: return nil
        case .thisMonth: return DayRange(month.firstDay, today)
        case .lastMonth: return DayRange(month.previous.firstDay, month.previous.lastDay)
        case .last3Months: return DayRange(month.adding(months: -2).firstDay, today)
        case .thisYear: return DayRange(DayKey(today.year, 1, 1), today)
        case .lastYear: return DayRange(DayKey(today.year - 1, 1, 1), DayKey(today.year - 1, 12, 31))
        }
    }

    static func matching(_ range: DayRange?, today: DayKey) -> ExportPeriod {
        guard let range else { return .all }
        return allCases.first { $0 != .all && $0.range(today: today) == range } ?? .custom
    }
}

/// Pick what to export and how: the tables, CSV or Excel, dates, accounts, a merchant or category, an investment.
/// The counts update as you go. The file is made only when you save or share it. Shared by the iPhone (Settings,
/// Ask) and the Mac (File › Export Data…, Settings › Data, Ask).
struct ExportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var request: ExportRequest
    @State private var period: ExportPeriod
    @State private var from: Date
    @State private var to: Date
    @State private var allAccounts: Bool
    @State private var working = false
    @State private var error: String?
    #if os(macOS)
    @State private var file: URL?
    @State private var saving = false
    #endif

    init(request: ExportRequest = ExportRequest(), today: DayKey = .today()) {
        _request = State(initialValue: request)
        _period = State(initialValue: ExportPeriod.matching(request.range, today: today))
        let range = request.range ?? DayRange(today.monthKey.firstDay, today)
        _from = State(initialValue: spendingDate(range.start))
        _to = State(initialValue: spendingDate(range.end))
        _allAccounts = State(initialValue: request.accountIDs == nil)
    }

    /// The request as the form stands: the picked dates and accounts, trimmed words.
    private var effective: ExportRequest {
        var r = request
        if period == .custom {
            let a = DayKey.today(now: from), b = DayKey.today(now: to)
            r.range = DayRange(min(a, b), max(a, b))
        } else {
            r.range = period.range(today: app.today)
        }
        r.accountIDs = allAccounts ? nil : (request.accountIDs ?? [])
        r.text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        r.investment = r.investment.trimmingCharacters(in: .whitespacesAndNewlines)
        return r
    }

    private func uses(_ flag: KeyPath<ExportRequest.Dataset, Bool>) -> Bool { request.datasets.contains { $0[keyPath: flag] } }

    private var accounts: [Account] {
        app.ledger.accounts.filter { !$0.isHidden }.sorted {
            (institution($0), $0.name) < (institution($1), $1.name)
        }
    }

    private func institution(_ a: Account) -> String {
        app.ledger.items.first { $0.id == a.itemID }?.institutionName ?? ""
    }

    private var categories: [MoneyCore.Category] {
        app.ledger.categories.filter { $0.kind != .excluded }.sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        let export = DataExport(insights: app.insights)
        let r = effective
        let summary = export.summary(r)
        NavigationStack {
            Form {
                Section {
                    ForEach(ExportRequest.Dataset.allCases) { d in
                        Toggle(isOn: datasetBinding(d)) {
                            Text(d.title)
                            Text(rows(export.count(d, r), d))
                        }
                    }
                } header: {
                    Text("Include")
                }

                Section {
                    Picker("Format", selection: $request.format) {
                        ForEach(ExportRequest.Format.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(request.format == .excel
                         ? "One workbook, a sheet for each table, with dates and dollar amounts Excel and Numbers can add up."
                         : request.datasets.count > 1 ? "A CSV file for each table, together in a zip file."
                         : "A CSV file that Excel, Numbers, Google Sheets and other apps open.")
                }

                if uses(\.usesDates) {
                    Section {
                        Picker("Dates", selection: $period) {
                            ForEach(ExportPeriod.allCases) { Text($0.title).tag($0) }
                        }
                        if period == .custom {
                            DatePicker("From", selection: $from, displayedComponents: .date)
                            DatePicker("To", selection: $to, displayedComponents: .date)
                        }
                    } footer: {
                        if request.datasets.contains(.accounts) || request.datasets.contains(.holdings) {
                            Text("Accounts and holdings are as of today.")
                        }
                    }
                }

                if uses(\.usesAccounts) {
                    Section("Accounts") {
                        Toggle("All accounts", isOn: $allAccounts)
                        if !allAccounts {
                            ForEach(accounts) { a in
                                Toggle(isOn: accountBinding(a.id)) {
                                    Text(a.displayName)
                                    // The bank's name, unless the account is named for it already.
                                    if institution(a) != a.name { Text(institution(a)) }
                                }
                            }
                        }
                    }
                }

                if uses(\.usesMerchant) {
                    Section {
                        TextField("Merchant, description or note", text: $request.text)
                            .autocorrectionDisabled()
                        if request.merchantKeys != nil {
                            removable(request.merchantLabel.map { "Places: \($0)" } ?? "Places from Ask") {
                                request.merchantKeys = nil
                                request.merchantLabel = nil
                            }
                        }
                        Picker("Category", selection: categoryBinding) {
                            Text("Any").tag(CategoryID?.none)
                            ForEach(categories) { Text($0.name).tag(CategoryID?.some($0.id)) }
                        }
                        Picker("Money", selection: $request.direction) {
                            ForEach(ExportRequest.Direction.allCases) { Text($0.title).tag($0) }
                        }
                        if let amounts = request.amountsPhrase {
                            removable("Amounts " + amounts) { request.minCents = nil; request.maxCents = nil }
                        }
                    } header: {
                        Text(request.datasets.contains(.transactions) ? "Transactions" : "Bills and income")
                    }
                }

                if uses(\.usesInvestment) {
                    Section("Investments") {
                        TextField("Ticker or fund name", text: $request.investment)
                            .autocorrectionDisabled()
                            .autocaps(.characters)
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(summary.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text(request.datasets.isEmpty ? "Pick at least one table." : summary.detail)
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                        if r.datasets.contains(.transactions), summary.moneyOutCents + summary.moneyInCents > 0 {
                            Text([summary.moneyOutCents > 0 ? "\(Fmt.money(summary.moneyOutCents)) out" : nil,
                                  summary.moneyInCents > 0 ? "\(Fmt.money(summary.moneyInCents)) in" : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                        if !allAccounts, (request.accountIDs ?? []).isEmpty, request.datasets.contains(where: \.usesAccounts) {
                            Text("Pick at least one account.").font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                    }
                    if let error { Text(error).foregroundStyle(Theme.rust) }
                } footer: {
                    Text(app.isDemo ? "This is the demo's made-up data, and the file name says so."
                         : "The file holds your amounts, merchants and account names, but never full account numbers, only the last 4 digits. Anyone you send it to can read it.")
                }
            }
            .formStyle(.grouped)
            .tint(Theme.accent)
            .navigationTitle("Export data")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(working ? "Making file\u{2026}" : "Download") { make(r) }
                        .disabled(working || r.datasets.isEmpty || summary.rowCount == 0)
                }
            }
        }
        #if os(macOS)
        .fileMover(isPresented: $saving, file: file) { result in
            switch result {
            case .success(let url): app.show("Downloaded \(url.lastPathComponent)"); dismiss()
            case .failure(let e): error = "Couldn't save the file: \(e.localizedDescription)"
            }
            file = nil
        }
        .downloadDialog()
        #endif
    }

    private func make(_ r: ExportRequest) {
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let url = try await ExportFiles.write(r, insights: app.insights, demo: app.isDemo)
                #if os(macOS)
                file = url
                saving = true
                #else
                ShareSheet.present(url)
                #endif
            } catch {
                self.error = "Couldn't make the file: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Pieces

    private func rows(_ n: Int, _ d: ExportRequest.Dataset) -> String {
        "\(n.formatted()) \(n == 1 ? d.rowNoun : d.rowNoun + "s")"
    }

    /// A filter Ask set that the form has no field for, with a way to drop it.
    private func removable(_ label: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.ink)
            Spacer()
            Button("Remove", action: remove).foregroundStyle(Theme.accent)
        }
    }

    private func datasetBinding(_ d: ExportRequest.Dataset) -> Binding<Bool> {
        Binding {
            request.datasets.contains(d)
        } set: { on in
            var set = Set(request.datasets)
            if on { set.insert(d) } else { set.remove(d) }
            // Keep the tables in one order, so the sheets and files always come out the same way.
            request.datasets = ExportRequest.Dataset.allCases.filter(set.contains)
        }
    }

    private func accountBinding(_ id: String) -> Binding<Bool> {
        Binding {
            request.accountIDs?.contains(id) ?? false
        } set: { on in
            var ids = request.accountIDs ?? []
            if on { ids.insert(id) } else { ids.remove(id) }
            request.accountIDs = ids
        }
    }

    private var categoryBinding: Binding<CategoryID?> {
        Binding {
            request.categoryIDs.count == 1 ? request.categoryIDs.first : nil
        } set: { id in
            request.categoryIDs = id.map { [$0] } ?? []
        }
    }
}
