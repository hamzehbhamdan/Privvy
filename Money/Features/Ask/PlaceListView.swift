import MoneyCore
import SwiftUI

/// The places that count for a phrase like "coffee". Until the person saves a list, answers about the phrase use
/// the places the app matched by itself and say they can't be sure; once saved, answers use exactly this list.
struct PlaceListView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let review: AskReview
    /// Called after the list is saved or forgotten, so the answer can be worked out again.
    var onChange: () -> Void = {}

    struct Row: Identifiable, Equatable {
        var place: MerchantCandidate
        var counts: Bool
        /// Looks like a match, but the person hasn't decided (only once they have a list).
        var suggested: Bool
        var id: String { place.key }
    }

    @State private var rows: [Row] = []
    @State private var others: [MerchantCandidate] = []
    @State private var kinds: [String: String] = [:]
    @State private var search = ""
    @State private var loaded = false
    @State private var checking = false
    @State private var rechecking = false
    @State private var saving = false
    @State private var confirmForget = false

    private var found: [MerchantCandidate] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return Array(others.filter { $0.name.localizedCaseInsensitiveContains(q) }.prefix(8))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($rows) { $row in placeRow($row) }
                    if !loaded || checking {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Checking your merchants from the last year…")
                                .font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                    } else if rows.isEmpty {
                        Text("No places yet. Add the ones that count below.")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                } header: {
                    Text("Places that count as \(review.name)")
                } footer: {
                    Text(review.reviewed
                         ? "Answers about \(review.name) use exactly this list. Places marked Suggested look like a match but don't count until you tick them."
                         : "The app picked these by what kind of place each merchant is, without searching the web. It can be wrong or miss places. Once you save, answers about \(review.name) use exactly this list.")
                }
                Section("Add a place") {
                    TextField("Search your merchants", text: $search)
                        .autocaps(.never).autocorrectionDisabled()
                    ForEach(found, id: \.key) { c in
                        Button { add(c) } label: {
                            HStack {
                                Text(c.name).foregroundStyle(Theme.ink).lineLimit(1)
                                Spacer()
                                Text(Fmt.money(c.cents)).foregroundStyle(Theme.muted).monospacedDigit()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Theme.accent)
                            }
                            .font(Typography.sub)
                        }
                        .buttonStyle(.plain)
                    }
                    if !search.trimmingCharacters(in: .whitespaces).isEmpty, found.isEmpty {
                        Text("None of your other merchants from the last year match.")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                }
                if app.ollama.usable {
                    Section {
                        Button { recheck() } label: {
                            HStack(spacing: 8) {
                                if rechecking { ProgressView().controlSize(.small) } else { Image(systemName: "sparkles") }
                                Text(rechecking ? "Checking with \(app.ollama.engine.name)…" : "Check again with \(app.ollama.engine.name)")
                            }
                        }
                        .disabled(!loaded || checking || rechecking || saving)
                    } footer: {
                        Text("Asks your own model, on this Mac, about every merchant from the last year again."
                             + (review.reviewed ? " Your ticks stay as they are; new places it finds show as Suggested." : ""))
                    }
                }
                if review.reviewed {
                    Section {
                        Button("Forget this list", role: .destructive) { confirmForget = true }
                    } footer: {
                        Text("Answers about \(review.name) go back to the places the app matches by itself.")
                    }
                }
            }
            .navigationTitle(review.title)
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.fontWeight(.semibold).disabled(!loaded || saving)
                }
            }
            .confirmationDialog("Forget your \(review.name) list?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget list", role: .destructive) { forget() }
            } message: {
                Text("Answers will say they can't be sure which places count.")
            }
            .task { await load() }
        }
    }

    private func placeRow(_ row: Binding<Row>) -> some View {
        let r = row.wrappedValue
        let detail = ([kinds[r.place.key], "\(r.place.count) in the last year"].compactMap { $0 }
                      + (r.suggested ? ["Suggested"] : [])).joined(separator: " · ")
        return Button { row.wrappedValue.counts.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: r.counts ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20)).foregroundStyle(r.counts ? Theme.accent : Theme.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.place.name).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(detail).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Fmt.money(r.place.cents)).font(Typography.sub).foregroundStyle(Theme.muted).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(r.counts ? .isSelected : [])
        .accessibilityHint(r.counts ? "Counts as \(review.name). Double-tap to leave it out." : "Double-tap to count it as \(review.name).")
    }

    /// The last year's merchants: what counts now (and, with a list, what's suggested) at the top. What the app
    /// already knows shows at once; then every merchant of the last year not yet asked about is checked, so the
    /// list covers the whole year and not only the dates of the question that opened it.
    private func load() async {
        guard !loaded else { return }
        let ins = app.insights
        let all = ins.summary.merchantCandidates(in: DayRange(ins.today.adding(days: -364), ins.today))
        let matcher = app.merchantMatcher
        show(await matcher.current(for: review.phrase, among: all), among: all)
        kinds = await matcher.kinds(for: rows.map(\.id))
        loaded = true
        checking = true
        let capitalized = review.name.first?.isUppercase ?? false
        // With Ollama on, the person's own model checks the merchants it hasn't judged (Apple Intelligence if it
        // can't start).
        var ownModel = false
        if app.ollama.usable { ownModel = (try? await app.ollama.prepare(.sorting)) != nil }
        show(await matcher.merchants(for: review.phrase, capitalized: capitalized, among: all, history: all,
                                     engine: ownModel ? app.ollama.engine : .apple), among: all)
        if app.ollama.usable { app.ollama.release(.sorting) }
        kinds = await matcher.kinds(for: rows.map(\.id))
        checking = false
    }

    /// Asks the person's own model about every merchant of the last year again. Without a saved list, the rows are
    /// replaced by its answer; with one, the person's ticks stay and anything new shows as Suggested.
    private func recheck() {
        rechecking = true
        let ollama = app.ollama, matcher = app.merchantMatcher
        let all = rows.map(\.place) + others
        Task {
            defer { rechecking = false; ollama.release(.sorting) }
            do {
                try await ollama.prepare(.sorting)
            } catch {
                app.show("Couldn't start \(ollama.engine.name): \(error.localizedDescription)")
                return
            }
            let m = await matcher.recheck(review.phrase, among: all, engine: ollama.engine)
            if !review.reviewed { rows = [] }
            show(m, among: all)
            kinds = await matcher.kinds(for: rows.map(\.id))
        }
    }

    /// Adds the places `match` counts or suggests that aren't rows yet. Rows already shown keep the person's ticks.
    private func show(_ match: PhraseMatch, among all: [MerchantCandidate]) {
        let shown = Set(rows.map(\.id))
        rows += all.filter { !shown.contains($0.key) && (match.counted.contains($0.key) || match.suggested.contains($0.key)) }
            .map { Row(place: $0, counts: match.counted.contains($0.key), suggested: match.suggested.contains($0.key)) }
        let now = Set(rows.map(\.id))
        others = all.filter { !now.contains($0.key) }
    }

    private func add(_ c: MerchantCandidate) {
        rows.append(Row(place: c, counts: true, suggested: false))
        others.removeAll { $0.key == c.key }
        search = ""
        Task { kinds.merge(await app.merchantMatcher.kinds(for: [c.key])) { a, _ in a } }
    }

    /// Saves a decision for every merchant of the last year: the ticked rows count, everything else doesn't. So
    /// later answers only suggest merchants that are new to the list, never ones the person has already passed
    /// over. (If the check is still running, only the rows are saved, so nothing unchecked is ruled out.)
    private func save() {
        saving = true
        let passed = checking ? [] : others.map { ($0.key, false) }
        let decisions = Dictionary(rows.map { ($0.id, $0.counts) } + passed, uniquingKeysWith: { a, _ in a })
        Task {
            await app.merchantMatcher.review(review.phrase, title: review.name, decisions)
            onChange()
            dismiss()
        }
    }

    private func forget() {
        Task {
            await app.merchantMatcher.removeList(review.phrase)
            onChange()
            dismiss()
        }
    }
}
