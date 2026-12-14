import Foundation
@testable import MoneyCore

/// The Ask eval harness. Synthetic data only (`World`), local models only (Apple Intelligence on this Mac, and
/// Ollama at 127.0.0.1). Model runs are strictly one at a time.
///
///   ask-eval facts                       what the synthetic world holds on the fixed day
///   ask-eval expect                      works out every question's expected figures and writes them into the set
///   ask-eval router [--out FILE]         C: the deterministic router prototype over the whole set (no model)
///   ask-eval pick --engine E [--out F]   D: a tiny model call that only picks a skill, over the whole set
///   ask-eval run --engine ollama --mode A|B [--runs 3] [--ids a,b] [--first N] [--all] [--out DIR|FILE] [--state NAME]
///                                        A: today's path (all tools); B: oracle routing (the expected tools only).
///                                        --out DIR writes DIR/ollama-A.jsonl (or -B, -AB); --state names the version measured
///                                        (the Apple engine isn't ported: `AskEngine` can't drive it headless)
///   ask-eval skills [--picks F] [--out F]  S: the skills prototype: code answers each skill in play (Apple's picks from F)
///   ask-eval prompt                      prompt sizes (instructions + tool definitions) for each engine and mode
///   ask-eval summarize [--state NAME] FILE...   tables from result files
@main
struct AskEval {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let file = value("--questions") { QuestionFile.override = URL(fileURLWithPath: file) }
        do {
            switch args.first ?? "help" {
            case "facts":
                await Facts.print(try await World.insights())
            case "expect":
                let ins = try await World.insights()
                let filled = try Expected(ins: ins).fill(try QuestionFile.load())
                try QuestionFile.save(filled)
                print("Filled expected figures for \(filled.count) questions.")
            case "router":
                let ins = try await World.insights()
                try RouterEval.run(questions: try QuestionFile.load(), insights: ins, out: value("--out"))
            case "pick":
                let ins = try await World.insights()
                try await PickEval.run(questions: try QuestionFile.load(), insights: ins, engine: value("--engine") ?? "apple",
                                       model: value("--model") ?? "llama3.1:8b", out: value("--out"))
            case "run":
                let ins = try await World.insights()
                var qs = try QuestionFile.load()
                let check = Expected(ins: ins)
                for q in qs { for k in q.allKeys where MoneyFormat.string(try check.resolve(k)) != q.expected?[k] {
                    throw HarnessError("\(q.id): \(k) is \(MoneyFormat.string(try check.resolve(k))) now, the set says \(q.expected?[k] ?? "nothing"); run expect")
                } }
                if let ids = value("--ids") { let set = Set(ids.split(separator: ",").map(String.init)); qs = qs.filter { set.contains($0.id) } }
                else if !args.contains("--all") { qs = qs.filter(\.subset) }
                if let n = value("--first").flatMap(Int.init) { qs = Array(qs.prefix(n)) }
                if let skills = value("--skills") { let set = Set(skills.split(separator: ",").map(String.init)); qs = qs.filter { set.contains($0.skill) } }
                var runner = Runner(insights: ins, engine: value("--engine") ?? "ollama", model: value("--model") ?? "llama3.1:8b")
                runner.state = value("--state")
                if let limit = value("--limit").flatMap(Double.init) { runner.limit = limit }
                try await runner.run(qs, modes: (value("--mode") ?? "A").split(separator: ",").map(String.init),
                                     runs: Int(value("--runs") ?? "3") ?? 3, out: value("--out"))
            case "skills":
                let ins = try await World.insights()
                try await SkillsEval.run(questions: try QuestionFile.load(), insights: ins, picks: value("--picks"), out: value("--out"),
                                       appleSlots: args.contains("--apple-slots"))
            case "narrow":
                let ins = try await World.insights()
                let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
                try await NarrowEval.run(questions: try QuestionFile.load(), insights: ins, out: value("--out"), only: only)
            case "tap-answers":
                let ins = try await World.insights()
                guard let input = value("--in"), let output = value("--out") else { throw HarnessError("usage: ask-eval tap-answers --in F --out F") }
                try await TapAnswers.run(input: input, output: output, insights: ins)
            case "confirm-variants":
                let files = args.dropFirst().filter { !$0.hasPrefix("--") }
                try await NarrowConfirm.run(file: files[files.startIndex], only: value("--only").map { $0.split(separator: ",").map(String.init) })
            case "judge":
                let files = args.dropFirst().filter { !$0.hasPrefix("--") }
                guard files.count == 2 else { throw HarnessError("usage: ask-eval judge IN OUT") }
                try await SkillsJudge.run(input: files[files.startIndex], output: files[files.startIndex + 1])
            case "prompt":
                let ins = try await World.insights()
                try await PromptSize.report(questions: try QuestionFile.load(), insights: ins, out: value("--out"))
            case "regrade":
                // Grades again from saved outcomes with the current checks, in place (answers aren't re-asked).
                let expected = Expected(ins: try await World.insights())
                let qs = Dictionary(uniqueKeysWithValues: try QuestionFile.load().map { ($0.id, $0) })
                for file in args.dropFirst() where !file.hasPrefix("--") {
                    let d = JSONDecoder(), e = JSONEncoder()
                    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                    var out: [String] = []
                    var changed = 0
                    for line in try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n") where !line.isEmpty {
                        guard var r = try? d.decode(ResultLine.self, from: Data(line.utf8)), r.kind == "result", let q = qs[r.outcome.id] else {
                            out.append(String(line)); continue
                        }
                        var figures: [String: Cents] = [:]
                        for k in q.allKeys { figures[k] = try expected.resolve(k) }
                        let g = Checks.grade(q, r.outcome, ollama: r.outcome.engine == "ollama", expected: figures)
                        if String(decoding: try e.encode(g), as: UTF8.self) != String(decoding: try e.encode(r.grade), as: UTF8.self) { changed += 1 }
                        r.grade = g
                        out.append(String(decoding: try e.encode(r), as: UTF8.self))
                    }
                    try (out.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
                    print("\(file): \(changed) grades changed")
                }
            case "summarize":
                let state = value("--state")
                try Summary.run(files: Array(args.dropFirst()).filter { !$0.hasPrefix("--") && $0 != state }, questions: try QuestionFile.load(),
                                markdown: args.contains("--md"), state: state)
            default:
                print("usage: ask-eval facts | expect | router | pick --engine apple|ollama | run --engine ollama --mode A|B | prompt | summarize FILE...")
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }
}

struct HarnessError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}
