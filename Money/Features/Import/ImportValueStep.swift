import MoneyCore
import PDFKit
import SwiftUI

/// Transactions or balance only, when a file reads both ways.
struct ImportModePicker: View {
    @Bindable var model: ImportFlowModel

    var body: some View {
        Picker("Statement type", selection: Binding(get: { model.mode }, set: { model.switchMode(to: $0) })) {
            Text("Transactions").tag(ImportFlowModel.Mode.transactions)
            Text("Balance only").tag(ImportFlowModel.Mode.value)
        }
        .pickerStyle(.segmented)
    }
}

/// Balance-only import: an investment, retirement or policy statement's value on its date (and optionally its
/// starting value). Saved as checked balances that the account's history passes through.
struct ImportValueStep: View {
    @Bindable var model: ImportFlowModel
    let save: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        Page(title: "Check the value") {
            if model.alreadyImported {
                Callout { Text("You've imported this file before. Saving again replaces the same dates' values.") }
            }
            if model.canSwitchMode { ImportModePicker(model: model) }
            Callout(accent: true) {
                if let m = model.valueMatched {
                    Text("This looks like \u{201C}\(m.name)\u{201D}. Check the value and date, then save.")
                } else {
                    Text("Investment, retirement and policy statements add their value to your history, so past net worth is right.\n\nCheck the date and the value. The app remembers which number to use for this layout.")
                }
            }
            ValueFigureCard(title: "Ending value", dateLabel: "As of", figureID: $model.form.closingID,
                            date: $model.form.closingDate, amount: $model.form.closingText, model: model)
            Card("Starting value") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Also add the starting value", isOn: $model.form.includeOpening)
                        .font(Typography.body).tint(Theme.accent)
                    if model.form.includeOpening {
                        ValueFigureFields(dateLabel: "On", figureID: $model.form.openingID, date: $model.form.openingDate,
                                          amount: $model.form.openingText, model: model)
                    }
                }
            }
            Card("Save to") {
                VStack(alignment: .leading, spacing: 12) {
                    if model.figure(model.form.closingID) != nil {
                        if model.valueMatched == nil || model.valuePicksChanged {
                            labeled("Layout name") {
                                TextField("e.g. Summit 401(k)", text: $model.form.layoutName)
                                    .autocaps(.words)
                            }
                        } else {
                            Text("Layout: \(model.form.layoutName)").font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                    }
                    labeled("Account") {
                        Picker("Account", selection: $model.form.accountChoice) {
                            ForEach(app.investmentAccounts) { a in Text(a.name).tag(a.id) }
                            Text("New investment account").tag("new")
                        }
                        .pickerStyle(.menu)
                        .tint(Theme.accent)
                    }
                    if model.form.accountChoice == "new" {
                        labeled("Account name") {
                            TextField(model.form.layoutName.isEmpty ? "e.g. Summit 401(k)" : model.form.layoutName,
                                      text: $model.form.newAccountName)
                                .autocaps(.words)
                        }
                    } else if app.ledger.account(model.form.accountChoice).map({ !$0.itemID.hasPrefix(Item.importPrefix) }) == true {
                        Text("This account is linked, so its balance still comes from the bank. The statement's value fixes its history.")
                            .font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                }
            }
            if let e = model.learnError {
                Text(e).font(Typography.sub).foregroundStyle(Theme.rust)
            }
            Button(action: save) {
                HStack(spacing: 6) {
                    if model.saving { ProgressView().controlSize(.small).tint(.white) }
                    Text("Add to history")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.pill)
            .disabled(model.saving)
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

/// A card for one value: where it is on the page, then its date and amount.
private struct ValueFigureCard: View {
    let title: String
    let dateLabel: String
    @Binding var figureID: Int?
    @Binding var date: Date
    @Binding var amount: String
    let model: ImportFlowModel

    var body: some View {
        Card(title) {
            ValueFigureFields(dateLabel: dateLabel, figureID: $figureID, date: $date, amount: $amount, model: model)
        }
    }
}

/// The page snippet (or line text) for the chosen figure, a menu to pick another figure, and the date and amount.
private struct ValueFigureFields: View {
    let dateLabel: String
    @Binding var figureID: Int?
    @Binding var date: Date
    @Binding var amount: String
    let model: ImportFlowModel
    @State private var snippet: PlatformImage?

    var body: some View {
        let chosen = model.figure(figureID)
        VStack(alignment: .leading, spacing: 12) {
            if let snippet {
                Image(platformImage: snippet).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                    .accessibilityLabel(chosen?.label ?? "")
            } else if let chosen {
                Text("\(chosen.label)  \(Fmt.money(chosen.cents))")
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.ink)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.fill, in: .rect(cornerRadius: 8))
            }
            if let figures = model.valueDraft?.figures, !figures.isEmpty {
                Menu {
                    ForEach(figures.prefix(40)) { f in
                        Button("\(f.label) · \(Fmt.money(f.cents))") {
                            figureID = f.id
                            amount = ImportFlowModel.plain(f.cents)
                        }
                    }
                } label: {
                    Label(chosen == nil ? "Pick the number on the statement" : "Use a different number",
                          systemImage: "list.bullet")
                        .font(Typography.sub)
                }
                .tint(Theme.accent)
                .inlineMenu()
            }
            Text("Read as").font(Typography.tiny).foregroundStyle(Theme.muted)
            DatePicker(dateLabel, selection: $date, displayedComponents: .date)
                .environment(\.timeZone, .gmt)
                .font(Typography.body)
            TextField("Value", text: $amount)
                .keypad(.decimal)
                .font(Typography.body.monospacedDigit())
                .padding(.horizontal, 12).padding(.vertical, 9)
                .textFieldStyle(.plain)
                .background(Theme.fill, in: .rect(cornerRadius: 10))
        }
        .task(id: figureID) {
            snippet = nil
            if let doc = model.loaded?.document, let f = model.figure(figureID), let page = f.page, let y = f.y {
                snippet = StatementFileReader.snippet(doc, page: page, y: y)
            }
        }
    }
}
