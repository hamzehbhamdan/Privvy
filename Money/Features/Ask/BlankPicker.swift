import MoneyCore
import SwiftUI

/// A blank's list: what the green word can be, all from the person's own data, with the current choice ticked.
/// Choosing one changes the question, and the answer is worked out again at once. A sheet on iPhone, a popover
/// beside the word on the Mac.
struct BlankPicker: View {
    let kind: QuestionKind
    let slot: BlankSlot
    let questions: Questions
    let reading: Reading
    var choose: (BlankValue) -> Void
    var close: () -> Void

    /// "Other amount": the box is open, what's typed in it, and whether the last try wasn't an amount.
    @State private var typingAmount = false
    @State private var typed = ""
    @State private var refused = false
    /// "New list…": the box for its word is open, and the word.
    @State private var naming = false
    @State private var word = ""
    @FocusState private var focused: Bool

    struct Choices: Identifiable {
        var title: String?
        var values: [BlankValue]
        var id: String { title ?? "" }
    }

    var body: some View {
        let now = current
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(Self.title(slot, kind))
                    .askFont(17, mac: 14, weight: .semibold)
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Done", action: close)
                    .askFont(15, mac: 13, weight: .semibold)
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    .frame(minHeight: Device.isMac ? 24 : 44)
            }
            .padding(.horizontal, 20).padding(.top, Device.isMac ? 12 : 18).padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            if let title = group.title {
                                Text(title)
                                    .askFont(12, mac: 11, weight: .medium)
                                    .foregroundStyle(Theme.muted)
                                    .padding(.top, 14).padding(.bottom, 4).padding(.horizontal, 4)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(Array(group.values.enumerated()), id: \.offset) { _, v in
                                row(v, on: now.map { Self.isSame($0, v) } ?? false)
                                if v == .newList, naming { newList.id("newList") }
                            }
                        }
                        if offersOtherAmount { otherAmount.id("otherAmount") }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 20)
                }
                .onChange(of: naming) { if naming { withAnimation { proxy.scrollTo("newList", anchor: .bottom) } } }
                .onChange(of: typingAmount) { if typingAmount { withAnimation { proxy.scrollTo("otherAmount", anchor: .bottom) } } }
            }
        }
        .background(Theme.card)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(width: 300, height: macHeight)
        #endif
    }

    // MARK: The list

    /// The choices as `Questions.options` lists them. A category-or-store list is split as it's built: categories,
    /// then stores, then the person's lists and "New list…".
    private var groups: [Choices] {
        let all = questions.options(for: slot, in: kind, reading)
        guard slot == .thing || slot == .thing2 else { return [Choices(title: nil, values: all)] }
        func things(_ test: (Thing?) -> Bool) -> [BlankValue] {
            all.filter { v in if case .thing(let t) = v { test(t) } else { false } }
        }
        return [
            Choices(title: nil, values: things { $0 == nil }),
            Choices(title: "Categories", values: things { if case .category = $0 { true } else { false } }),
            Choices(title: "Stores", values: things { if case .store = $0 { true } else { false } }),
            Choices(title: "Your lists", values: things { if case .list = $0 { true } else { false } } + all.filter { $0 == .newList }),
        ].filter { !$0.values.isEmpty }
    }

    /// The value the sentence shows now.
    private var current: BlankValue? {
        for case .blank(let b) in questions.sentence(kind, reading) where b.slot == slot { return b.value }
        return nil
    }

    private func row(_ v: BlankValue, on: Bool) -> some View {
        Button { pick(v) } label: {
            HStack(spacing: 8) {
                Text(Self.label(v, kind, questions))
                    .askFont(16, mac: 13.5)
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: Device.isMac ? 12 : 14, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 4).padding(.vertical, Device.isMac ? 5 : 10)
            .frame(minHeight: Device.isMac ? 28 : 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Divider().overlay(Theme.line) }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func pick(_ v: BlankValue) {
        if v == .newList {
            naming.toggle()
            return
        }
        choose(v)
    }

    // MARK: New list…

    private var newList: some View {
        HStack(spacing: 10) {
            TextField("A word, like coffee", text: $word)
                .textFieldStyle(.plain)
                .autocaps(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .onSubmit(addList)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.fill, in: .rect(cornerRadius: 10))
            Button("Add", action: addList)
                .askFont(15, mac: 13, weight: .semibold)
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
                .disabled(MerchantMatch.words(word).isEmpty)
        }
        .askFont(16, mac: 13.5)
        .padding(.vertical, 8)
        .onAppear { focused = true }
    }

    /// A list for the word: the person's own when they have one for it, else a new one the matcher's picks fill.
    private func addList() {
        let w = word.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !MerchantMatch.words(w).isEmpty else { return }
        let key = MerchantMatch.key(w)
        if let saved = questions.savedLists.first(where: { MerchantMatch.key($0.phrase) == key }) {
            choose(.thing(.list(phrase: saved.phrase, title: saved.title)))
        } else {
            choose(.thing(.list(phrase: w.lowercased(), title: Self.capitalized(w))))
        }
    }

    // MARK: Other amount

    /// Amounts take any figure typed, as well as the list's.
    private var offersOtherAmount: Bool { slot == .amount || slot == .paying }

    @ViewBuilder private var otherAmount: some View {
        if typingAmount {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    TextField("Other amount", text: $typed)
                        .textFieldStyle(.plain)
                        .keypad(.decimal)
                        .focused($focused)
                        .onSubmit(useAmount)
                        .onChange(of: typed) { refused = false }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Theme.fill, in: .rect(cornerRadius: 10))
                    Button("Use", action: useAmount)
                        .askFont(15, mac: 13, weight: .semibold)
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .askFont(16, mac: 13.5)
                if refused {
                    Text("Type an amount from $1 to $1,000,000.")
                        .askFont(12, mac: 11.5)
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(.vertical, 8)
            .overlay(alignment: .top) { Divider().overlay(Theme.line) }
            .onAppear { focused = true }
        } else {
            Button { typingAmount = true } label: {
                Text("Other amount")
                    .askFont(16, mac: 13.5)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 4).padding(.vertical, Device.isMac ? 5 : 10)
                    .frame(maxWidth: .infinity, minHeight: Device.isMac ? 28 : 46, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .top) { Divider().overlay(Theme.line) }
        }
    }

    /// Only a real amount is used (`BlankOptions.amount`); anything else keeps the amount the question has.
    private func useAmount() {
        guard let cents = BlankOptions.amount(from: typed) else {
            refused = true
            return
        }
        choose(.amount(cents))
    }

    // MARK: Sizes

    #if os(macOS)
    /// The popover fits its rows, up to a tall screenful.
    private var macHeight: CGFloat {
        let g = groups
        let rows = g.reduce(0) { $0 + $1.values.count } + (offersOtherAmount ? 1 : 0)
        let headers = g.filter { $0.title != nil }.count
        let open: CGFloat = naming || typingAmount ? 56 : 0
        return min(480, 64 + CGFloat(rows) * 29 + CGFloat(headers) * 31 + open)
    }
    #endif

    // MARK: Words

    /// The list's title: what kind of thing the blank holds.
    static func title(_ slot: BlankSlot, _ kind: QuestionKind) -> String {
        switch slot {
        case .period: "Period"
        case .thing, .thing2: kind.id == "budgetCategory" || kind.id == "topStores" ? "Category" : "Category or store"
        case .account, .account2: "Account"
        case .stream, .stream2: "Bill or subscription"
        case .paying: "Paying"
        case .amount: "Amount"
        case .month, .month2: ["budgetCategory", "budgetOver"].contains(kind.id) ? "Period" : "Month"
        case .span, .span2: "Time span"
        case .window: "When"
        case .overMonths: "Months"
        case .card: "Card"
        case .count: "How many places"
        case .soFar: "This month"
        }
    }

    /// A choice as its list shows it: as the sentence says it, starting with a capital; a category, store or list
    /// by its name alone.
    static func label(_ v: BlankValue, _ kind: QuestionKind, _ q: Questions) -> String {
        switch v {
        case .thing(.some(.category(let id))): q.data.insights.category(id).name
        case .thing(.some(.store(let name))): name
        case .thing(.some(.list(_, let title))): capitalized(title)
        default: capitalized(q.text(of: v, in: kind))
        }
    }

    static func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// Two choices that stand for the same thing, though what they hold may have moved on (an account's balance,
    /// a period's last day): an account by name and kind, a bill by its id, a period by its words, a list by its
    /// phrase.
    static func isSame(_ a: BlankValue, _ b: BlankValue) -> Bool {
        switch (a, b) {
        case (.period(let x?), .period(let y?)): x.words == y.words
        case (.account(let x), .account(let y)): x.label == y.label && x.kind == y.kind
        case (.accounts(let x), .accounts(let y)): x.map(\.label) == y.map(\.label) && x.map(\.kind) == y.map(\.kind)
        case (.stream(let x), .stream(let y)): x.id == y.id
        case (.thing(.some(.list(let x, _))), .thing(.some(.list(let y, _)))): MerchantMatch.key(x) == MerchantMatch.key(y)
        default: a == b
        }
    }
}
