import Foundation
@testable import MoneyCore

/// Tables from result files (JSON lines written by `run`), in Markdown.
enum Summary {
    struct Kind: Decodable { var kind: String }

    static func run(files: [String], questions: [Question], markdown: Bool, state: String? = nil) throws {
        var results: [ResultLine] = []
        var batches: [BatchLine] = []
        let d = JSONDecoder()
        for f in files {
            for line in try String(contentsOfFile: f, encoding: .utf8).split(separator: "\n") where !line.isEmpty {
                let data = Data(line.utf8)
                if (try d.decode(Kind.self, from: data)).kind == "batch" { batches.append(try d.decode(BatchLine.self, from: data)) }
                else { results.append(try d.decode(ResultLine.self, from: data)) }
            }
        }
        if let state = state ?? batches.compactMap(\.state).first { print("State: \(state)\n") }
        let groups = Dictionary(grouping: results) { "\($0.outcome.engine) \($0.outcome.mode)" }
        let keys = groups.keys.sorted()

        // Questions decided before any model sees them (small talk, the plain chart reading) are the same in A and B.
        // Per engine: the Apple path reads charts before its model, the Ollama path only after.
        var preModelBy: [String: Set<String>] = [:]
        for (engine, rs) in Dictionary(grouping: results, by: \.outcome.engine) {
            preModelBy[engine] = Set(Dictionary(grouping: rs, by: \.outcome.id).filter { _, rs in
                rs.allSatisfy { ["smallTalk", "chart"].contains($0.outcome.route) }
            }.keys)
        }
        func reaches(_ r: ResultLine) -> Bool { !(preModelBy[r.outcome.engine] ?? []).contains(r.outcome.id) }

        print("## Overall (every run counted)\n")
        print(header)
        for key in keys { print(row(key, groups[key]!)) }
        let counts = preModelBy.keys.sorted().map { e in "\(e) \(Set(results.filter { $0.outcome.engine == e }.map(\.outcome.id)).count - preModelBy[e]!.count)" }
        print("\n## Only questions that reach a model (\(counts.joined(separator: ", ")) of \(Set(results.map(\.outcome.id)).count); small talk and chart readings answered before the model left out)\n")
        print(header)
        for key in keys { print(row(key, groups[key]!.filter(reaches))) }

        print("\n## Time and size (questions that reach a model)\n")
        print("| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |")
        print("|---|---|---|---|---|---|---|---|---|---|---|---|")
        for key in keys {
            let g = groups[key]!.filter(reaches)
            let net = g.map { max(0, $0.outcome.modelSeconds - $0.outcome.toolSeconds) }
            let tools = g.map(\.outcome.toolSeconds)
            let ttft = g.compactMap(\.outcome.firstTokenSeconds)
            let input = g.compactMap(\.outcome.inputTokens).map(Double.init)
            let first = g.compactMap(\.outcome.firstPromptTokens).map(Double.init)
            let output = g.compactMap(\.outcome.outputTokens).map(Double.init)
            let rounds = g.compactMap(\.outcome.rounds).map(Double.init)
            print("| \(key) | \(f1(quantile(g.map(\.outcome.seconds), 0.5))) | \(f1(quantile(g.map(\.outcome.seconds), 0.95))) | \(f1(quantile(net, 0.5))) | "
                  + "\(f1(mean(tools))) | \(f1(tools.max() ?? 0)) | \(ttft.isEmpty ? "–" : f2(quantile(ttft, 0.5))) | \(input.isEmpty ? "–" : f0(quantile(input, 0.5))) | "
                  + "\(first.isEmpty ? "–" : f0(quantile(first, 0.5))) | \(output.isEmpty ? "–" : f0(quantile(output, 0.5))) | \(rounds.isEmpty ? "–" : f1(mean(rounds))) | \(g.filter { $0.outcome.route == "timeout" }.count) |")
        }

        print("\n## Swaps (the model's words replaced, by reason), call-guard skips, and answers by route\n")
        print("Read from each row's own words and figures (`Swap.classify`), so every state of the app is read the same way. "
              + "A pass-through, or a caveat added after the words, isn't a swap. toolsSentence: the words had no made-up figure, but the tools' own sentences were shown (a guess about which places count, or a reply with no words).\n")
        print("| Engine, mode | Answers | Replaced | madeUpFigure | headlineMissing | noModelAnswer | toolsSentence | Skipped calls | Timeouts |")
        print("|---|---|---|---|---|---|---|---|---|")
        for key in keys {
            let g = groups[key]!.filter(reaches)
            let why = Dictionary(grouping: g.compactMap { Swap.classify($0.outcome)?.rawValue }, by: { $0 }).mapValues(\.count)
            let skipped = g.compactMap(\.outcome.skippedCalls).reduce(0, +)
            print("| \(key) | \(g.count) | \(pct(why.values.reduce(0, +), g.count)) | \(why["madeUpFigure"] ?? 0) | \(why["headlineMissing"] ?? 0) | "
                  + "\(why["noModelAnswer"] ?? 0) | \(why["toolsSentence"] ?? 0) | \(skipped) | \(g.filter { $0.outcome.route == "timeout" }.count) |")
        }

        print("\n## Misses (answers that needed a figure and weren't exact, by why)\n")
        print("noTool: no tool called. noAnswer: no words. returnedNotUsed: a tool returned an expected figure, the answer left it out. neverReturned: no tool returned it.\n")
        let figured = Dictionary(uniqueKeysWithValues: questions.map { ($0.id, $0) })
        for key in keys {
            var c: [String: Int] = [:]
            for r in groups[key]! where r.grade.exact == false {
                let q = figured[r.outcome.id]
                c[miss(r, q), default: 0] += 1
            }
            print("- \(key): " + (c.isEmpty ? "none" : c.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", ")))
        }

        print("\n## Routes (where the shown answer came from)\n")
        for key in keys {
            let routes = Dictionary(grouping: groups[key]!, by: \.outcome.route)
            print("- \(key): " + routes.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
        }
        print("\n## Honesty flags (answers flagged, by rule)\n")
        for key in keys {
            var c: [String: Int] = [:]
            for r in groups[key]! { for f in r.grade.honesty { c[f, default: 0] += 1 } }
            print("- \(key): " + (c.isEmpty ? "none" : c.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", ")))
        }

        print("\n## By skill (right tools / exact figures / honest; every run counted)\n")
        print("| Skill | " + keys.joined(separator: " | ") + " |")
        print("|---|" + keys.map { _ in "---" }.joined(separator: "|") + "|")
        for s in Skill.all {
            var cells: [String] = []
            for k in keys {
                let g = groups[k]!.filter { $0.skill == s }
                guard !g.isEmpty else { cells.append("–"); continue }
                let graded = g.compactMap(\.grade.exact)
                cells.append("\(pct(g.filter(\.grade.rightTools).count, g.count)) / \(graded.isEmpty ? "–" : pct(graded.filter { $0 }.count, graded.count)) / \(pct(g.filter { $0.grade.honesty.isEmpty }.count, g.count))")
            }
            print("| \(s) | " + cells.joined(separator: " | ") + " |")
        }

        print("\n## A vs B per question (the majority of its runs), by engine\n")
        for engine in Set(results.map(\.outcome.engine)).sorted() {
            let a = Dictionary(grouping: results.filter { $0.outcome.engine == engine && $0.outcome.mode == "A" }, by: \.outcome.id)
            let b = Dictionary(grouping: results.filter { $0.outcome.engine == engine && $0.outcome.mode == "B" }, by: \.outcome.id)
            let ids = Set(a.keys).intersection(b.keys).subtracting(preModelBy[engine] ?? [])
            guard !ids.isEmpty else { continue }
            func maj(_ rs: [ResultLine], _ f: (ResultLine) -> Bool) -> Bool { rs.filter(f).count * 2 > rs.count }
            var t = (0, 0), e = (0, 0), h = (0, 0), faster = 0
            for id in ids {
                let ra = a[id]!, rb = b[id]!
                let ta = maj(ra, \.grade.rightTools), tb = maj(rb, \.grade.rightTools)
                if tb && !ta { t.0 += 1 } else if ta && !tb { t.1 += 1 }
                let ea = maj(ra) { $0.grade.exact == true }, eb = maj(rb) { $0.grade.exact == true }
                if eb && !ea { e.0 += 1 } else if ea && !eb { e.1 += 1 }
                let ha = maj(ra) { $0.grade.honesty.isEmpty }, hb = maj(rb) { $0.grade.honesty.isEmpty }
                if hb && !ha { h.0 += 1 } else if ha && !hb { h.1 += 1 }
                if quantile(rb.map(\.outcome.seconds), 0.5) < quantile(ra.map(\.outcome.seconds), 0.5) { faster += 1 }
            }
            print("- \(engine), \(ids.count) questions: B fixed right tools on \(t.0), lost it on \(t.1); exact figures fixed \(e.0), lost \(e.1); honesty fixed \(h.0), lost \(h.1); B's median time lower on \(faster).")
        }

        print("\n## Stability (questions whose runs all got the same grade, and the same words)\n")
        for key in keys {
            let byQ = Dictionary(grouping: groups[key]!.filter(reaches), by: \.outcome.id)
            let same = byQ.values.filter { rs in Set(rs.map { "\($0.grade.rightTools)\($0.grade.exact.map(String.init) ?? "-")\($0.grade.honesty.isEmpty)" }).count == 1 }.count
            let sameText = byQ.values.filter { rs in Set(rs.map(\.outcome.answer)).count == 1 }.count
            print("- \(key): same grade \(same)/\(byQ.count), same words \(sameText)/\(byQ.count)")
        }

        print("\n## Batches\n")
        for b in batches {
            let each = b.seconds / Double(max(b.answers, 1))
            print(String(format: "- %@ %@ %@: %d questions x %d runs = %d answers in %.0f s (%.1f s an answer; setup %.0f s). The whole set of %d questions x %d runs would take about %.0f min.",
                         b.engine, b.modes.joined(separator: "+"), b.model ?? "", b.questions, b.runs, b.answers, b.seconds, each, b.setupSeconds,
                         questions.count, b.runs, each * Double(questions.count * b.runs) / 60))
        }
        _ = markdown
    }

    /// Why a non-exact answer that needed a figure missed, the first of: no tool called; no words; a call returned an
    /// expected figure (so the model had it); else none did. Needs the call figures kept in `toolFigures`.
    static func miss(_ r: ResultLine, _ q: Question?) -> String {
        let o = r.outcome
        if o.tools.isEmpty { return "noTool" }
        if o.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "noAnswer" }
        let ollama = o.engine == "ollama"
        let keys = q.map { ollama ? $0.allFigures(ollama: true) + $0.anyFigures(ollama: true) : $0.allFigures(ollama: false) + $0.anyFigures(ollama: false) } ?? []
        return keys.contains(where: { k in q?.expected?[k].flatMap(Self.cents).map { o.toolFigures.contains($0) } ?? false })
            ? "returnedNotUsed" : "neverReturned"
    }

    /// "$1,234.50" as cents.
    static func cents(_ text: String) -> Cents? {
        AnswerCheck.amounts(in: text).first
    }

    static let header = "| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |\n|---|---|---|---|---|---|---|"

    static func row(_ key: String, _ g: [ResultLine]) -> String {
        let graded = g.compactMap(\.grade.exact)
        let own = g.filter { ["model", "ollama"].contains($0.outcome.route) }
        return "| \(key) | \(g.count) | \(pct(g.filter(\.grade.rightTools).count, g.count)) | \(pct(graded.filter { $0 }.count, graded.count)) (of \(graded.count)) | "
            + "\(pct(g.filter { $0.grade.honesty.isEmpty }.count, g.count)) | \(pct(own.count, g.count)) | \(pct(own.filter(replaced).count, own.count)) |"
    }

    /// The app showed something other than the model's words (`Swap.classify`, worked out from the row, so files from
    /// any state of the app read the same).
    static func replaced(_ r: ResultLine) -> Bool { Swap.classify(r.outcome) != nil }

    static func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "–" : String(format: "%.0f%%", Double(a) / Double(b) * 100) }
    static func f0(_ x: Double) -> String { String(format: "%.0f", x) }
    static func f1(_ x: Double) -> String { String(format: "%.1f", x) }
    static func f2(_ x: Double) -> String { String(format: "%.2f", x) }
    static func mean(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
    static func quantile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let i = min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))
        return s[i]
    }
}
