import Foundation
@testable import MoneyCore

/// One line of a template file (`kind<TAB>sentence with {slots}`). The family is the file and line, so a whole
/// template can be held out: the dev score then measures wording the classifier never saw, not just new store names.
struct Template: Sendable {
    var kind: String
    var text: String
    var family: String
}

/// One labelled question, generated.
struct Example: Codable, Sendable {
    var text: String
    var kind: String
    var family: String
}

/// A seeded random source, so the same templates and seed always give the same set.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Builds labelled questions from templates. The wording lives in data files only (templates and phrases); this code
/// adds the synthetic world's names, the app's own category words, and character-level noise.
struct Generator {
    /// Slot name to its choices.
    var pools: [String: [String]]
    var rng: SplitMix64

    /// The world's names and the app's own words. `phrases` (slot<TAB>phrase lines) adds the wording-only slots:
    /// period, span, window, prefix, suffix, and any extra forms of the others.
    /// The app's own bill words and account short names in the pools (off with `--plain-pools`, to compare).
    nonisolated(unsafe) static var richPools = true
    /// Placeholders for named things (`--delex names|all`), applied after the noise.
    nonisolated(unsafe) static var delex: Delex?
    /// The app's typo reading first (`--typofix`).
    nonisolated(unsafe) static var typofix: ((String) -> String)?
    /// Types trained as another (`--merge budgetCategory=budgetLeft,...`): for types the app's code tells apart
    /// afterwards (`Questions.fitted`), so the classifier needn't.
    nonisolated(unsafe) static var merge: [String: String] = [:]

    static func pools(_ ins: Insights, phrases: [String: [String]]) -> [String: [String]] {
        var p: [String: [String]] = [:]
        let year = DayRange(ins.today.adding(days: -364), ins.today)
        let stores = ins.summary.merchantCandidates(in: year).prefix(40).map(\.name)
        p["store"] = stores + stores.map { $0.lowercased() }
        let spending = ins.ledger.categories.filter { $0.kind == .spending }
        p["category"] = spending.map { $0.name.lowercased() } + spending.map(\.id.rawValue)
            + QueryParser.aliases.keys.sorted() + QuestionWords.categoryWords.map(\.word)
        let bills = ins.bills.filter { $0.isActive && $0.direction == .outflow }.map(\.merchant)
        p["bill"] = bills + bills.map { $0.lowercased() }
        if richPools {
            // The kinds of bill the app reads by name (QuestionWords.streamsNamed).
            p["bill"]! += ["rent", "the rent", "landlord", "phone", "phone bill", "cell", "cell phone", "internet", "wifi",
                           "internet bill", "electric", "electric bill", "electricity", "power bill", "gym", "gym membership",
                           "water bill", "insurance"]
        }
        let accounts = ins.ledger.accounts
        p["account"] = accounts.map(\.name) + accounts.map { $0.name.lowercased() }
            + Array(Set(accounts.compactMap(\.subtype))).sorted()
        if richPools {
            // Short names: the first word, and "<first word> card" for credit cards.
            for a in accounts {
                let first = a.name.split(separator: " ").first.map(String.init) ?? a.name
                p["account"]! += [first, first.lowercased()]
                if a.kind == .credit { p["account"]! += ["\(first) card", "the \(first.lowercased()) card"] }
            }
            p["account"]! += ["checking", "my checking", "savings", "my savings", "credit card", "my card", "retirement",
                              "brokerage"]
        }
        p["month"] = QuestionWords.monthNames + QuestionWords.monthShort
        p["amount"] = [25, 40, 50, 75, 100, 150, 200, 250, 300, 500, 750, 1000, 2000].flatMap { ["$\($0)", "\($0)"] }
        p["days"] = ["3", "5", "7", "10", "14", "21", "30", "45", "60", "90"]
        p["n"] = (2...12).map(String.init)
        for (slot, list) in phrases { p[slot, default: []] += list }
        return p
    }

    /// `kind<TAB>text` lines from every `.tsv` file in `dir`; `#` starts a comment.
    static func templates(in dir: URL) throws -> [Template] {
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "tsv" && !$0.lastPathComponent.hasPrefix("phrases") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var out: [Template] = []
        for f in files {
            for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: .newlines).enumerated() {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, !t.hasPrefix("#") else { continue }
                let parts = t.split(separator: "\t", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { throw ToolError("\(f.lastPathComponent):\(i + 1): expected kind<TAB>text") }
                guard parts[0] == "none" || QuestionKind.named(parts[0]) != nil else {
                    throw ToolError("\(f.lastPathComponent):\(i + 1): unknown kind \(parts[0])")
                }
                out.append(Template(kind: parts[0], text: parts[1], family: "\(f.lastPathComponent):\(i + 1)"))
            }
        }
        return out
    }

    /// `slot<TAB>phrase` lines from every `phrases*.tsv` file in `dir`.
    static func phrases(in dir: URL) throws -> [String: [String]] {
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "tsv" && $0.lastPathComponent.hasPrefix("phrases") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var out: [String: [String]] = [:]
        for f in files {
            for line in try String(contentsOf: f, encoding: .utf8).components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, !t.hasPrefix("#") else { continue }
                let parts = t.split(separator: "\t", maxSplits: 1).map(String.init)
                if parts.count == 2 { out[parts[0], default: []].append(parts[1]) }
            }
        }
        return out
    }

    /// Up to `per` different questions from one template, or none when it names a slot with no choices.
    mutating func expand(_ t: Template, per: Int) -> [Example] {
        var seen = Set<String>()
        var out: [Example] = []
        for _ in 0..<(per * 3) where out.count < per {
            guard let filled = fill(t.text, depth: 0) else { return [] }
            var text = noisy(filled)
            if let fix = Self.typofix { text = fix(text) }
            if let d = Self.delex { text = d.apply(text) }
            if seen.insert(text.lowercased()).inserted {
                out.append(Example(text: text, kind: Self.merge[t.kind] ?? t.kind, family: t.family))
            }
        }
        return out
    }

    /// Fills `{slot}` and `{slot2}` (a different choice from the same pool). Phrases may hold slots one level deep.
    mutating func fill(_ text: String, depth: Int) -> String? {
        var result = ""
        var used: [String: String] = [:]
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            result += rest[..<open]
            let name = String(rest[rest.index(after: open)..<close])
            let base = name.hasSuffix("2") ? String(name.dropLast()) : name
            guard let pool = pools[base], !pool.isEmpty else { return nil }
            var value = pool.randomElement(using: &rng)!
            if name.hasSuffix("2"), let first = used[base], pool.count > 1 {
                while value.lowercased() == first.lowercased() { value = pool.randomElement(using: &rng)! }
            }
            used[base] = value
            if depth == 0, value.contains("{") { guard let inner = fill(value, depth: 1) else { return nil }; value = inner }
            result += value
            rest = rest[rest.index(after: close)...]
        }
        result += rest
        if let prefix = pools["prefix"], !prefix.isEmpty, Double.random(in: 0..<1, using: &rng) < 0.15 {
            result = prefix.randomElement(using: &rng)! + " " + result
        }
        if let suffix = pools["suffix"], !suffix.isEmpty, Double.random(in: 0..<1, using: &rng) < 0.1 {
            result += " " + suffix.randomElement(using: &rng)!
        }
        return result
    }

    /// Character-level noise only, no new words: case, end punctuation, one typo, spacing.
    mutating func noisy(_ s: String) -> String {
        var t = s
        if Double.random(in: 0..<1, using: &rng) < 0.5 { t = t.lowercased() }
        if Double.random(in: 0..<1, using: &rng) < 0.3 { t = t.trimmingCharacters(in: CharacterSet(charactersIn: "?.!")) }
        else if Double.random(in: 0..<1, using: &rng) < 0.1 { t = t.trimmingCharacters(in: CharacterSet(charactersIn: "?.!")) + "??" }
        if Double.random(in: 0..<1, using: &rng) < 0.15 {
            var words = t.split(separator: " ").map(String.init)
            let long = words.indices.filter { words[$0].count >= 4 && words[$0].allSatisfy(\.isLetter) }
            if let i = long.randomElement(using: &rng) {
                var c = Array(words[i])
                let j = Int.random(in: 1..<(c.count - 1), using: &rng)
                switch Int.random(in: 0..<3, using: &rng) {
                case 0: c.remove(at: j)
                case 1: c.swapAt(j, j + 1 < c.count ? j + 1 : j - 1)
                default: c.insert(c[j], at: j)
                }
                words[i] = String(c)
            }
            t = words.joined(separator: " ")
        }
        return t.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Splits by template: about `devShare` of each kind's templates go to dev (at least one when it has three or more;
    /// none when `devShare` is 0). With `fold` (i of k), every k-th template of each kind's shuffled list, starting at
    /// the i-th, goes to dev instead, so k runs with the same seed hold out every template exactly once.
    mutating func split(_ templates: [Template], devShare: Double, fold: (i: Int, k: Int)? = nil) -> (train: [Template], dev: [Template]) {
        var train: [Template] = [], dev: [Template] = []
        for kind in Set(templates.map(\.kind)).sorted() {
            let mine = templates.filter { $0.kind == kind }.shuffled(using: &rng)
            if let fold {
                for (j, t) in mine.enumerated() { if j % fold.k == fold.i { dev.append(t) } else { train.append(t) } }
                continue
            }
            let n = mine.count >= 3 && devShare > 0 ? max(1, Int((Double(mine.count) * devShare).rounded())) : 0
            dev += mine.prefix(n)
            train += mine.dropFirst(n)
        }
        return (train, dev)
    }
}

struct ToolError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}
