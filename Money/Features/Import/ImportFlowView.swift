import MoneyCore
import PDFKit
import SwiftUI

/// Import a CSV or PDF statement. The first file from a bank: check two rows against the statement, fix anything
/// wrong, name the layout, and it's saved as a template. Later files from that bank parse with the template and only
/// need the same two-row spot check. Before saving: the balance check and duplicate skipping.
struct ImportFlowView: View {
    let url: URL
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = ImportFlowModel()

    var body: some View {
        NavigationStack {
            Group {
                switch model.step {
                case .reading:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Reading the statement").font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    Page(title: "Import") {
                        Callout { Text(message) }
                    }
                case .check:
                    ImportCheckStep(model: model)
                case .review:
                    ImportReviewStep(model: model) { Task { if await save() { dismiss() } } }
                case .value:
                    ImportValueStep(model: model) { Task { if await saveValues() { dismiss() } } }
                }
            }
            .background(Theme.page.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .task { await model.start(url: url, app: app) }
    }

    private func saveValues() async -> Bool {
        guard let v = model.valueResult() else { return false }
        model.saving = true
        defer { model.saving = false }
        return await app.importStatementValues(closing: v.closing, opening: v.opening, into: v.target, layout: v.layout,
                                               fingerprint: model.fingerprint)
    }

    private func save() async -> Bool {
        guard let template = model.template, let target = model.target else { return false }
        model.saving = true
        defer { model.saving = false }
        return await app.importStatement(rows: model.newRows, into: target, closingCents: model.balances.closing,
                                         template: template, fingerprint: model.fingerprint)
    }
}

// MARK: Model

@Observable
@MainActor
final class ImportFlowModel {
    enum Step: Equatable { case reading, failed(String), check, review, value }
    /// Transactions: a table of rows. Balance only: an investment statement's value on a date.
    enum Mode: Hashable { case transactions, value }

    /// The fields of a balance-only import.
    struct ValueForm: Equatable {
        var closingID: Int?
        var closingDate = Date()
        var closingText = ""
        var includeOpening = false
        var openingID: Int?
        var openingDate = Date()
        var openingText = ""
        var layoutName = ""
        var accountChoice = "new"
        var newAccountName = ""
    }

    /// One of the two rows the user checks. Edits here teach the template.
    struct Sample: Identifiable, Equatable {
        var id: Int { rowID }
        let rowID: Int
        var date: Date
        var description: String
        var amountText: String
        var moneyOut: Bool
        let sourceText: String
        let page: Int?
        let y: Double?

        var confirmed: ConfirmedSample? {
            let cleaned = amountText.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")
                .trimmingCharacters(in: .whitespaces)
            guard let dec = Decimal(string: cleaned), dec >= 0 else { return nil }
            let cents = Cents(truncating: NSDecimalNumber(decimal: dec * 100))
            let day = DayKey.today(now: date, timeZone: .gmt)
            return ConfirmedSample(rowID: rowID, day: day, description: description.trimmingCharacters(in: .whitespaces),
                                   amountCents: moneyOut ? cents : -cents)
        }
    }

    var step: Step = .reading
    var loaded: StatementFileReader.Loaded?
    var fingerprint = ""
    var alreadyImported = false
    /// The saved template this file matched, if any.
    var matched: StatementTemplate?
    var template: StatementTemplate?
    var rows: [ParsedRow] = []
    var samples: [Sample] = []
    private var originalSamples: [Sample] = []

    // New template and account choices.
    var templateName = ""
    var accountChoice = "new"          // "new" or an imported account id
    var newAccountName = ""
    var newAccountKind: AccountKind = .depository

    var balances: (opening: Cents?, closing: Cents?) = (nil, nil)
    var check = BalanceCheckResult(status: .unavailable, openingCents: nil, closingCents: nil)
    var newRows: [ParsedRow] = []
    var duplicates: [ParsedRow] = []
    var learnError: String?
    var saving = false

    var mode: Mode = .transactions
    var valueDraft: ValueStatementDraft?
    var valueMatched: ValueLayout?
    var form = ValueForm()
    private var originalForm = ValueForm()
    /// Both readings found something, so the user can switch between them.
    var canSwitchMode: Bool { !rows.isEmpty && !(valueDraft?.figures.isEmpty ?? true) }
    private var today = DayKey.today()
    private weak var app: AppModel?

    var isNewTemplate: Bool { matched == nil }
    var edited: Bool { samples != originalSamples }

    var target: ImportTarget? {
        if accountChoice != "new" { return .existing(accountID: accountChoice) }
        let name = newAccountName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : .new(name: name, kind: newAccountKind)
    }

    /// Cards and loans print what you owe, so their balances move the other way.
    var owed: Bool {
        switch accountChoice {
        case "new": return newAccountKind == .credit
        default:
            let kind = app?.ledger.account(accountChoice)?.kind
            return kind == .credit || kind == .loan
        }
    }

    func start(url: URL, app: AppModel) async {
        self.app = app
        today = app.today
        do {
            let loaded = try await StatementFileReader.read(url)
            self.loaded = loaded
            fingerprint = ImportDedup.fileFingerprint(loaded.data)
            let lib = ImportLibrary.load()
            alreadyImported = lib.importedFiles.contains(fingerprint)
            let source = loaded.source
            let today = self.today
            let valueDraft = await Task.detached(priority: .userInitiated) { ValueStatementReader.draft(source, today: today) }.value
            self.valueDraft = valueDraft
            if let layout = ValueStatementReader.match(source, layouts: lib.valueLayouts) {
                valueMatched = layout
                self.valueDraft = ValueStatementReader.apply(layout, to: valueDraft)
                setUpValueForm()
                mode = .value
                step = .value
                return
            }
            if let t = StatementReader.match(source, templates: lib.templates) {
                matched = t
                template = t
                rows = await Task.detached { StatementReader.parse(source, with: t, today: today) }.value
                templateName = t.name
                if let id = t.accountID, app.ledger.account(id) != nil { accountChoice = id }
            } else if let d = await Task.detached(priority: .userInitiated, operation: { StatementReader.draft(source, today: today) }).value {
                template = d.template
                rows = d.rows
                templateName = suggestedName(d.template.markers, fileName: loaded.fileName)
            }
            // Few or no rows and it reads like an investment statement: start in balance-only mode.
            if matched == nil, valueDraft.closing != nil,
               rows.isEmpty || (rows.count < 3 && valueDraft.looksLikeInvestment) {
                setUpValueForm()
                mode = .value
                step = .value
                return
            }
            guard !rows.isEmpty else {
                step = .failed("Couldn't find transactions or an account value in this file. If it's a scanned statement, try a clearer copy, or download a CSV from your bank instead.")
                return
            }
            if accountChoice == "new" {
                newAccountName = templateName
                if let first = app.importedAccounts.first(where: { $0.name.localizedCaseInsensitiveContains(templateName) && !templateName.isEmpty }) {
                    accountChoice = first.id
                }
            }
            pickSamples()
            step = .check
        } catch {
            step = .failed(error.localizedDescription)
        }
    }

    private func suggestedName(_ markers: [String], fileName: String) -> String {
        let banks = ["hsbc", "chase", "citi", "wells fargo", "bank of america", "capital one", "amex", "american express",
                     "barclays", "santander", "lloyds", "natwest", "td", "pnc", "us bank", "ally", "discover", "schwab",
                     "fidelity", "vanguard", "merrill"]
        let hay = (markers.joined(separator: " ") + " " + fileName).lowercased()
        if let bank = banks.first(where: { hay.contains($0) }) {
            return bank.count <= 4 ? bank.uppercased() : bank.capitalized
        }
        return ""
    }

    /// Two rows to check: prefer one money out and one money in, from different parts of the statement.
    private func pickSamples() {
        guard let loaded else { return }
        let outs = rows.filter { $0.amountCents > 0 }
        let ins = rows.filter { $0.amountCents < 0 }
        var chosen: [ParsedRow] = []
        if let a = outs.first { chosen.append(a) }
        if let b = ins.first ?? outs.dropFirst(outs.count / 2).first, !chosen.contains(b) { chosen.append(b) }
        if chosen.count < 2, let c = rows.last, !chosen.contains(c) { chosen.append(c) }
        let lines: [TextLine] = { if case .pdf(let l) = loaded.source { return l } else { return [] } }()
        samples = chosen.sorted { $0.id < $1.id }.map { r in
            let line = r.id < lines.count ? lines[r.id] : nil
            return Sample(rowID: r.id, date: r.day.utcDate, description: r.description,
                          amountText: Self.plain(abs(r.amountCents)), moneyOut: r.amountCents > 0,
                          sourceText: StatementReader.sourceText(loaded.source, rowID: r.id),
                          page: line?.page ?? r.page, y: line?.y)
        }
        originalSamples = samples
    }

    static func plain(_ cents: Cents) -> String {
        String(format: "%lld.%02lld", cents / 100, cents % 100)
    }

    /// Learns or re-learns the template from the two rows, then runs the checks for review.
    func confirm() async {
        guard let loaded, var t = template else { return }
        learnError = nil
        let confirmed = samples.compactMap(\.confirmed)
        guard confirmed.count == samples.count else {
            learnError = "Enter each amount as a number, like 42.50."
            return
        }
        let name = templateName.trimmingCharacters(in: .whitespaces)
        if isNewTemplate || edited {
            guard !name.isEmpty else { learnError = "Give this layout a name, like \u{201C}Northwind Bank Checking\u{201D}."; return }
            let source = loaded.source, today = self.today, draft = t
            guard let learned = await Task.detached(operation: {
                StatementReader.learn(source, draft: draft, samples: confirmed, name: name, today: today)
            }).value else {
                learnError = "Those fields don't fit one layout. Check that each value matches the statement exactly."
                return
            }
            if let matched { t = learned; t.id = matched.id; t.createdAt = matched.createdAt } else { t = learned }
            template = t
            let parsed = await Task.detached { StatementReader.parse(source, with: t, today: today) }.value
            rows = parsed
        }
        guard target != nil else { learnError = "Name the account these go to."; return }
        runChecks()
        step = .review
    }

    private func runChecks() {
        guard let loaded, let app else { return }
        balances = StatementReader.statementBalances(loaded.source, rows: rows)
        check = StatementReader.checkBalances(rows: rows, opening: balances.opening, closing: balances.closing, owed: owed)
        if accountChoice == "new" {
            newRows = rows
            duplicates = []
        } else {
            let existing = app.ledger.transactions.filter { $0.accountID == accountChoice }
            (newRows, duplicates) = ImportDedup.split(rows, accountID: accountChoice, existing: existing)
        }
    }

    func back() { step = .check }

    // MARK: Balance only

    func switchMode(to new: Mode) {
        guard new != mode else { return }
        learnError = nil
        mode = new
        if new == .value {
            if form == ValueForm() { setUpValueForm() }
            step = .value
        } else {
            step = .check
        }
    }

    func figure(_ id: Int?) -> ValueFigure? {
        guard let id else { return nil }
        return valueDraft?.figures.first { $0.id == id }
    }

    private func setUpValueForm() {
        guard let d = valueDraft, let app else { return }
        var f = ValueForm()
        if let c = d.closing {
            f.closingID = c.id
            f.closingText = Self.plain(c.cents)
        }
        f.closingDate = (d.periodEnd ?? today).utcDate
        if let o = d.opening, let start = d.periodStart {
            f.includeOpening = true
            f.openingID = o.id
            f.openingText = Self.plain(o.cents)
            f.openingDate = start.utcDate
        } else {
            f.openingDate = (d.periodStart ?? today.adding(days: -90)).utcDate
        }
        f.layoutName = valueMatched?.name ?? suggestedName(d.markers, fileName: loaded?.fileName ?? "")
        f.newAccountName = f.layoutName
        if let id = valueMatched?.accountID, app.ledger.account(id) != nil {
            f.accountChoice = id
        } else if !f.layoutName.isEmpty,
                  let a = app.investmentAccounts.first(where: { $0.name.localizedCaseInsensitiveContains(f.layoutName) }) {
            f.accountChoice = a.id
        }
        form = f
        originalForm = f
    }

    /// True when the user picked different figures than the saved layout would, so the layout is relearned.
    var valuePicksChanged: Bool {
        form.closingID != originalForm.closingID || (form.includeOpening && form.openingID != originalForm.openingID)
    }

    private static func cents(_ text: String) -> Cents? {
        let cleaned = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let dec = Decimal(string: cleaned), dec >= 0, dec < 100_000_000_000 else { return nil }
        return Cents(truncating: NSDecimalNumber(decimal: dec * 100))
    }

    /// Validated values, target and layout for saving; sets `learnError` and returns nil when something's off.
    func valueResult() -> (closing: (day: DayKey, cents: Cents), opening: (day: DayKey, cents: Cents)?,
                           target: ImportTarget, layout: ValueLayout?)? {
        learnError = nil
        guard let draft = valueDraft else { return nil }
        guard let closingCents = Self.cents(form.closingText) else {
            learnError = "Enter the ending value as a number, like 52632.65."
            return nil
        }
        let closingDay = DayKey.today(now: form.closingDate, timeZone: .gmt)
        guard closingDay <= today else { learnError = "The statement date can't be in the future."; return nil }
        var opening: (day: DayKey, cents: Cents)?
        if form.includeOpening {
            guard let c = Self.cents(form.openingText) else {
                learnError = "Enter the starting value as a number, or turn it off."
                return nil
            }
            let d = DayKey.today(now: form.openingDate, timeZone: .gmt)
            guard d < closingDay else { learnError = "The starting date has to be before the ending date."; return nil }
            opening = (d, c)
        }
        let target: ImportTarget
        if form.accountChoice == "new" {
            // An empty account name takes the layout name, so a new provider needs one name, not two.
            let typed = form.newAccountName.trimmingCharacters(in: .whitespaces)
            let name = typed.isEmpty ? form.layoutName.trimmingCharacters(in: .whitespaces) : typed
            guard !name.isEmpty else { learnError = "Name the account this value belongs to."; return nil }
            target = .new(name: name, kind: .investment)
        } else {
            target = .existing(accountID: form.accountChoice)
        }
        // Remember which figure is the value, when it came from a labeled line on the page.
        var layout: ValueLayout?
        if let closingFigure = figure(form.closingID) {
            let name = form.layoutName.trimmingCharacters(in: .whitespaces)
            if valueMatched == nil || valuePicksChanged {
                guard !name.isEmpty else { learnError = "Give this layout a name, like \u{201C}Summit 401(k)\u{201D}."; return nil }
                var learned = ValueStatementReader.learn(name: name, draft: draft, closing: closingFigure,
                                                         opening: form.includeOpening ? figure(form.openingID) : nil,
                                                         accountID: nil, now: Date())
                if let m = valueMatched { learned.id = m.id; learned.createdAt = m.createdAt }
                layout = learned
            } else {
                layout = valueMatched
            }
        }
        return ((closingDay, closingCents), opening, target, layout)
    }
}

// MARK: Check two rows

private struct ImportCheckStep: View {
    @Bindable var model: ImportFlowModel
    @Environment(AppModel.self) private var app

    var body: some View {
        Page(title: "Check two rows") {
            if model.alreadyImported {
                Callout { Text("You've imported this file before. Rows already saved will be skipped.") }
            }
            if model.canSwitchMode { ImportModePicker(model: model) }
            Callout(accent: true) {
                if let m = model.matched {
                    Text("This looks like \u{201C}\(m.name)\u{201D}. Check that these two rows match the statement, then continue.")
                } else {
                    Text("First time with this layout. Check each field against the statement and fix anything that's wrong.\n\nThe app learns from your fixes and reads this bank's statements the same way next time.")
                }
            }
            ForEach($model.samples) { $sample in
                SampleCard(sample: $sample, document: model.loaded?.document)
            }
            Card("Save as") {
                VStack(alignment: .leading, spacing: 12) {
                    if model.isNewTemplate || model.edited {
                        labeled("Layout name") {
                            TextField("e.g. Northwind Bank Checking", text: $model.templateName)
                                .autocaps(.words)
                        }
                    } else {
                        Text("Layout: \(model.templateName)").font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                    labeled("Account") {
                        Picker("Account", selection: $model.accountChoice) {
                            ForEach(app.importedAccounts) { a in Text(a.name).tag(a.id) }
                            Text("New account").tag("new")
                        }
                        .pickerStyle(.menu)
                        .tint(Theme.accent)
                    }
                    if model.accountChoice == "new" {
                        labeled("Account name") {
                            TextField("e.g. Northwind Bank Checking", text: $model.newAccountName)
                                .autocaps(.words)
                        }
                        Picker("Type", selection: $model.newAccountKind) {
                            Text("Bank account").tag(AccountKind.depository)
                            Text("Credit card").tag(AccountKind.credit)
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }
            if let e = model.learnError {
                Text(e).font(Typography.sub).foregroundStyle(Theme.rust)
            }
            Button {
                Task { await model.confirm() }
            } label: {
                Text(model.edited ? "Save fixes and continue" : "Looks right, continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.pill)
        }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Typography.tiny).foregroundStyle(Theme.muted)
            content()
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.fill, in: .rect(cornerRadius: 10))
        }
    }
}

/// One row to check: the spot on the page (or the CSV cells) above the fields read from it.
private struct SampleCard: View {
    @Binding var sample: ImportFlowModel.Sample
    let document: PDFDocument?
    @State private var snippet: PlatformImage?

    var body: some View {
        Card("Row on the statement") {
            VStack(alignment: .leading, spacing: 12) {
                if let snippet {
                    Image(platformImage: snippet).resizable().scaledToFit()
                        .clipShape(.rect(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                        .accessibilityLabel(sample.sourceText)
                } else {
                    Text(sample.sourceText).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.ink)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.fill, in: .rect(cornerRadius: 8))
                }
                Text("Read as").font(Typography.tiny).foregroundStyle(Theme.muted)
                DatePicker("Date", selection: $sample.date, displayedComponents: .date)
                    .environment(\.timeZone, .gmt)
                    .font(Typography.body)
                TextField("Description", text: $sample.description, axis: .vertical)
                    .font(Typography.body)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .textFieldStyle(.plain)
                    .background(Theme.fill, in: .rect(cornerRadius: 10))
                HStack(spacing: 10) {
                    TextField("Amount", text: $sample.amountText)
                        .keypad(.decimal)
                        .font(Typography.body.monospacedDigit())
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .textFieldStyle(.plain)
                        .background(Theme.fill, in: .rect(cornerRadius: 10))
                    Picker("Direction", selection: $sample.moneyOut) {
                        Text("Money out").tag(true)
                        Text("Money in").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 200)
                }
            }
        }
        .task {
            if let document, let page = sample.page, let y = sample.y {
                snippet = StatementFileReader.snippet(document, page: page, y: y)
            }
        }
    }
}

// MARK: Review

private struct ImportReviewStep: View {
    @Bindable var model: ImportFlowModel
    let save: () -> Void

    var body: some View {
        Page(title: "Review") {
            balanceCard
            Card("\(model.newRows.count) to import",
                 warning: model.duplicates.isEmpty ? nil : "\(model.duplicates.count) already saved") {
                if model.newRows.isEmpty {
                    Text("Every row in this file is already saved.").font(Typography.sub).foregroundStyle(Theme.muted)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.newRows) { r in
                            row(r)
                            Divider().overlay(Theme.line)
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Button("Back") { model.back() }.buttonStyle(.pillGhost)
                Button {
                    save()
                } label: {
                    HStack(spacing: 6) {
                        if model.saving { ProgressView().controlSize(.small).tint(.white) }
                        Text(model.newRows.isEmpty ? "Nothing new" : "Import \(model.newRows.count)")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.pill)
                .disabled(model.newRows.isEmpty || model.saving)
                .opacity(model.newRows.isEmpty ? 0.45 : 1)
            }
        }
    }

    @ViewBuilder private var balanceCard: some View {
        switch model.check.status {
        case .matches:
            Callout(accent: true) {
                Label("Balances check out: the opening balance plus these transactions equals the closing balance.",
                      systemImage: "checkmark.seal")
            }
        case .mismatch(let diff, let rowID):
            Callout {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Balances are off by \(Fmt.money(abs(diff))).", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.rust)
                    if let rowID, let r = model.rows.first(where: { $0.id == rowID }) {
                        Text("The first row that doesn't add up: \(Fmt.short(r.day)), \(r.description)\(r.page.map { ", page \($0 + 1)" } ?? "").")
                    }
                    Text("You can still import. Go back to check the two rows if the amounts look wrong.")
                }
            }
        case .unavailable:
            Callout { Text("This statement doesn't show both an opening and a closing balance, so the totals can't be checked.") }
        }
    }

    private func row(_ r: ParsedRow) -> some View {
        let bad: Bool = { if case .mismatch(_, let id) = model.check.status { return id == r.id } else { return false } }()
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Fmt.short(r.day)).font(Typography.tiny).foregroundStyle(Theme.muted).frame(width: 48, alignment: .leading)
            Text(r.description).font(.system(size: 14)).foregroundStyle(Theme.ink).lineLimit(2)
            Spacer(minLength: 8)
            Text(Fmt.money(-r.amountCents, signed: true)).font(Typography.sub.monospacedDigit())
                .foregroundStyle(r.amountCents < 0 ? Theme.accent : Theme.ink)
        }
        .padding(.vertical, 8)
        .background(bad ? Theme.rust.opacity(0.08) : .clear)
    }
}
