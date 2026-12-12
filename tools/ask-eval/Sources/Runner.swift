import Foundation
@testable import MoneyCore

/// One line of a results file: the outcome, its grade, and the question's id and skill.
struct ResultLine: Codable, Sendable {
    var kind = "result"
    var skill: String
    var style: String
    var outcome: Outcome
    var grade: Grade
}

/// A batch's start and end, so the full set's cost can be worked out.
struct BatchLine: Codable, Sendable {
    var kind = "batch"
    var engine: String
    var modes: [String]
    var model: String?
    var questions: Int
    var runs: Int
    var answers: Int
    var started: String
    var seconds: Double
    var setupSeconds: Double
    /// `--state`: which version of the Ask code this batch measured.
    var state: String? = nil
}

/// Runs questions through the app's Ask engine (`AskEngine.ask`), strictly one model call at a time. For each question the modes alternate run
/// by run (A1, B1, A2, B2...), so a cold first call (a phrase's places being judged) lands on both modes alike.
struct Runner {
    let insights: Insights
    let engine: String
    let model: String
    /// The most one answer may take (`--limit`). The app has no limit of its own beyond Ollama's 300 s per request.
    var limit: Double = 300
    /// `--state`, written into each batch line.
    var state: String? = nil

    @MainActor
    func run(_ qs: [Question], modes: [String], runs: Int, out: String?) async throws {
        // The Apple engine's harness path copied the app's Apple session by hand; `AskEngine` can't drive it headless.
        guard engine == "ollama" else { throw HarnessError("only --engine ollama runs here; the Apple engine isn't ported") }
        let ollama = true
        let clock = ContinuousClock()
        let setupStart = clock.now
        let expected = Expected(ins: insights)

        // The app's demo matcher (memory only), with the last year's merchants described, as after a reload.
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))

        // Warm the model once, untimed: Ollama loads the model into memory.
        try await OllamaClient().load(model)
        let setup = (clock.now - setupStart).seconds

        let path = Self.outPath(out, engine: engine, modes: modes)
        FileManager.default.createFile(atPath: path, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func write(_ line: some Encodable) throws {
            handle.write(try encoder.encode(line))
            handle.write(Data("\n".utf8))
        }

        let started = Date()
        let t0 = clock.now
        var answers = 0
        var figuresByID: [String: [String: Cents]] = [:]
        for q in qs {
            for k in q.allKeys { figuresByID[q.id, default: [:]][k] = try expected.resolve(k) }
        }
        // Run by run through the whole list, as a person asking one question after another would: the same question
        // twice in a row would find its whole prompt already cached.
        for r in 1...runs {
            for (n, q) in qs.enumerated() {
                let figures = figuresByID[q.id] ?? [:]
                // With two modes in one batch: A then B on odd runs, B then A on even ones, so a cold first call
                // doesn't always land on A. (The report's runs give each mode its own batch.)
                for mode in (r % 2 == 1 ? modes : modes.reversed()) {
                    let only: Set<String>? = mode == "B" ? Set(q.oracleTools(ollama: ollama) + (!q.oracleTools(ollama: true).isEmpty ? ["calculate"] : [])) : nil
                    let askStart = clock.now
                    let question = q.question, engineModel = model
                    var o = await Self.limited(seconds: limit, engine: engine) {
                        await AskPath.ollama(question, insights: insights, matcher: matcher, model: engineModel, only: only)
                    }
                    o.seconds = (clock.now - askStart).seconds
                    o.id = q.id
                    o.mode = mode
                    o.run = r
                    let g = Checks.grade(q, o, ollama: ollama, expected: figures)
                    try write(ResultLine(skill: q.skill, style: q.style, outcome: o, grade: g))
                    answers += 1
                    let mark = (g.rightTools ? "T" : "t") + (g.exact.map { $0 ? "F" : "f" } ?? "-") + (g.honesty.isEmpty ? "H" : "h")
                    print(String(format: "[%3d/%d] %@ %@%d %5.1fs %@ %@ %@ | %@", n + 1, qs.count, q.id, mode, r, o.seconds, mark,
                                 o.route, o.tools.joined(separator: ","), String(o.answer.replacingOccurrences(of: "\n", with: " ").prefix(110))))
                    fflush(stdout)
                }
            }
        }
        let seconds = (clock.now - t0).seconds
        try write(BatchLine(engine: engine, modes: modes, model: ollama ? model : nil, questions: qs.count, runs: runs, answers: answers,
                            started: ISO8601DateFormatter().string(from: started), seconds: seconds, setupSeconds: setup, state: state))
        print(String(format: "Done: %d answers in %.0f s (%.1f s each; setup %.0f s). %@", answers, seconds, seconds / Double(max(answers, 1)), setup, path))
    }

    /// Runs `body`, or gives up after `seconds` (the body is cancelled and waited for, so nothing overlaps the
    /// next question).
    @MainActor
    static func limited(seconds: Double, engine: String, _ body: @escaping @MainActor @Sendable () async -> Outcome) async -> Outcome {
        await withTaskGroup(of: Outcome?.self) { group in
            group.addTask { await body() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let first { return first }
            var o = Outcome(id: "", engine: engine, mode: "", run: 0)
            o.route = "timeout"
            o.error = "no answer in \(Int(seconds)) s"
            o.modelSeconds = seconds
            return o
        }
    }

    /// `--out` names a file, or a folder (made if need be) that gets `ollama-AB.jsonl`; none means tools/ask-eval/results.
    static func outPath(_ out: String?, engine: String, modes: [String]) -> String {
        let name = "\(engine)-\(modes.joined()).jsonl"
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("results")
        if let out {
            guard !out.hasSuffix(".jsonl") else { return out }
            dir = URL(fileURLWithPath: out, isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name).path
    }
}
