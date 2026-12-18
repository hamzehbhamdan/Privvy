import Foundation
import CoreML
@testable import MoneyCore

/// The Ask eval harness. Synthetic data only (`World`), local models only (Apple Intelligence on this Mac). Model runs
/// are strictly one at a time. The questions are answered by MoneyCore's own code (`Questions`, `TypedAsk`, `TypoFixer`)
/// with `AppleQuestionModel`, the same model the app uses.
///
///   ask-eval facts                       what the synthetic world holds on the fixed day
///   ask-eval expect                      works out every question's expected figures and writes them into the set
///   ask-eval narrow [--out F] [--only a,b]  N: the typed Ask over the set with Apple Intelligence (`narrow_summary.py` reads F)
///   ask-eval tap-answers --in F --out F  the tap-only answers for {key, type, question} items, no model
///   ask-eval cards --out F.json          every question type's answer card (words, green words, rows, chart), free
///   ask-eval search-agent --model ID --questions F --out O.jsonl [--only a,b] [--max-dollars D] [--effort E] [--jobs N]
///                                        PAID: Claude with one tool, none of Ask's: --tool search (transactions) or
///                                        all (AllDataTool: every transaction, account, bill, budget, holding, history)
///   ask-eval pipeline --items I.json (--preds P.jsonl | --model-dir DIR | --classifier M [--placeholders] [--head H.json])
///                     --out O.jsonl
///                     [--apple-cache F.json [--apple-cache-only]]
///                                        dev sets through TypedAsk with saved predictions replayed (versions 2, and
///                                        with --apple-cache 1 and 4; Apple's answers kept in F). `pipeline.py` reads O.
///   ask-eval trace --model-dir DIR --out O.jsonl   each question step by step (typos fixed, placeholders, each
///                                        model's top three, the combined score, what was read, the reply), no Apple
///   ask-eval versions (--model-dir DIR [--cutoff C] | --classifier M --cutoff C [--placeholders] [--head H.json
///                     [--head-weight 0.5]]) [--cutoff-classifier M3] [--rescue-floor F] [--out F] [--only a,b] [--no-apple]
///                                        DIR is a typed Ask model folder (manifest.json), loaded as the app loads it; its
///                                        cutoff is version 3's, and its Apple rescue floor (or --rescue-floor) adds
///                                        version 5: the classifier, with Apple's agreeing pick showing answers below the
///                                        cutoff.
///                                        the four typed versions in one pass (Apple; classifier; classifier with cutoff C;
///                                        both agree). M is a compiled .mlmodelc or an .mlmodel; version 3 uses M3 when
///                                        given. `versions_summary.py` reads F. --no-apple runs the two classifier versions only.
///   ask-eval chat --questions F --out O          each question once through AskChat (fresh state), beside typed Ask's outcome
///   ask-eval followups --pairs F --out O         conversations (Fixtures/followups1.json) through AskChat, turn by turn
///   ask-eval phrasing --questions F [--n 60] [--lines] --out O   the friendly line (Money/AI/AppleChatPhrasing) on turns that get one
@main
struct AskEval {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        /// A Create ML model (`.mlmodel` or compiled), with `--placeholders` read first, and with `--head H.json` (a
        /// contextual-embedding head from tools/kind-classifier) averaged in at `--head-weight` (default 0.5).
        /// `--model-dir DIR`: a typed Ask model folder (manifest.json and its files), loaded the app's way (`KindModels`).
        func setupFrom(_ dir: String) async throws -> KindModels.Setup {
            guard let s = await KindModels.load(folder: URL(fileURLWithPath: dir)) else {
                throw HarnessError("can't load the model folder at \(dir)")
            }
            guard s.loadedParts == s.manifest.parts.count else {
                throw HarnessError("only \(s.loadedParts) of \(s.manifest.parts.count) parts loaded from \(dir)")
            }
            return s
        }
        func classifierFrom(_ path: String, _ ins: Insights) async throws -> any KindClassifier {
            var url = URL(fileURLWithPath: path)
            if url.pathExtension == "mlmodel" { url = try await MLModel.compileModel(at: url) }
            let headPath = value("--head")
            guard let nl = NLKindClassifier(compiledAt: url, count: headPath == nil ? 3 : 40) else {
                throw HarnessError("can't open the classifier at \(path)")
            }
            var c: any KindClassifier = nl
            if args.contains("--placeholders") { c = PlaceholderClassifier(c, placeholders: KindPlaceholders(insights: ins)) }
            if let headPath {
                guard let head = ContextualKindHead(weightsAt: URL(fileURLWithPath: headPath)) else {
                    throw HarnessError("can't open the head at \(headPath) (or the contextual embedding isn't on this Mac)")
                }
                let w = Double(value("--head-weight") ?? "0.5") ?? 0.5
                c = AveragedClassifier([(c, 1 - w), (head, w)])
            }
            return c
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
            case "narrow":
                let ins = try await World.insights()
                let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
                try await NarrowEval.run(questions: try QuestionFile.load(), insights: ins, out: value("--out"), only: only)
            case "search-agent" where value("--peek") != nil:
                // Free: print what the all-data tool returns for one input, without calling Claude.
                let data = AllDataTool.data(try await World.insights())
                print(AllDataTool.call(data, JSONValue.parse(value("--peek") ?? "") ?? [:]))
            case "search-agent":
                // Claude with one transaction-search tool and none of Ask's tools (SearchAgentEval). PAID.
                guard let model = value("--model"), let out = value("--out") else {
                    throw HarnessError("usage: ask-eval search-agent --model ID --questions F --out O.jsonl [--only a,b] [--max-dollars D] [--effort E] [--jobs N] [--tool search|all]")
                }
                let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
                try await SearchAgentEval.run(questions: try QuestionFile.load(), insights: try await World.insights(),
                                              model: model, out: out, only: only,
                                              maxDollars: Double(value("--max-dollars") ?? "5") ?? 5,
                                              effort: value("--effort") ?? "low", jobs: Int(value("--jobs") ?? "4") ?? 4,
                                              toolSet: value("--tool") ?? "search")
            case "cards":
                guard let output = value("--out") else { throw HarnessError("usage: ask-eval cards --out F.json") }
                try await Cards.run(output: output, insights: try await World.insights())
            case "tap-answers":
                let ins = try await World.insights()
                guard let input = value("--in"), let output = value("--out") else { throw HarnessError("usage: ask-eval tap-answers --in F --out F") }
                try await TapAnswers.run(input: input, output: output, insights: ins)
            case "pipeline":
                guard let itemsPath = value("--items"), let out = value("--out") else {
                    throw HarnessError("usage: ask-eval pipeline --items I.json (--preds P.jsonl | --classifier M ...) --out O.jsonl [--apple-cache F.json]")
                }
                let items = try JSONDecoder().decode([PipelineEval.Item].self, from: Data(contentsOf: URL(fileURLWithPath: itemsPath)))
                let ins = try await World.insights()
                var live: (any KindClassifier)?
                var preds: [PipelineEval.Pred] = []
                if let predsPath = value("--preds") {
                    preds = try String(contentsOfFile: predsPath, encoding: .utf8).split(separator: "\n")
                        .map { try JSONDecoder().decode(PipelineEval.Pred.self, from: Data($0.utf8)) }
                } else if let dir = value("--model-dir") {
                    live = try await setupFrom(dir).classifier(ins)
                } else if let path = value("--classifier") {
                    live = try await classifierFrom(path, ins)
                } else {
                    throw HarnessError("give --preds or --classifier")
                }
                // --apple-cache-only: Apple's cached answers only, never a live call (a miss reads as Apple failing).
                try await PipelineEval.run(items: items, preds: preds, live: live, insights: ins, out: out,
                                           apple: value("--apple-cache").map { URL(fileURLWithPath: $0) },
                                           model: args.contains("--apple-cache-only") ? PipelineEval.Never() : AppleQuestionModel())
            case "strategies":
                // Every part of the strategies round per question, every candidate graded (tools/ask-eval/strategies).
                guard let dir = value("--model-dir"), let index = value("--index"), let out = value("--out") else {
                    throw HarnessError("usage: ask-eval strategies --questions F --model-dir DIR --index DIR --out O.jsonl [--no-apple] [--tagger M] [--only ids]")
                }
                let ins = try await World.insights()
                var tagger: StrategyTagger?
                if let t = value("--tagger") { tagger = try await StrategyTagger(modelAt: URL(fileURLWithPath: t)) }
                let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
                try await StrategyEval.run(questions: try QuestionFile.load(), insights: ins, setup: try await setupFrom(dir),
                                           indexDir: URL(fileURLWithPath: index), apple: !args.contains("--no-apple"),
                                           tagger: tagger, out: out, only: only)
            case "grade-all":
                // Every question under every type, code only (tools/ask-eval/strategies/overnight).
                guard let out = value("--out") else { throw HarnessError("usage: ask-eval grade-all --questions F --out O.jsonl") }
                try await GradeAll.run(questions: try QuestionFile.load(), insights: try await World.insights(), out: out)
            case "probs":
                // Every type's confidence per question from a model folder (tools/ask-eval/strategies/overnight).
                guard let dir = value("--model-dir"), let out = value("--out") else {
                    throw HarnessError("usage: ask-eval probs --questions F --model-dir DIR --out O.jsonl")
                }
                try await GradeAll.probs(questions: try QuestionFile.load(), insights: try await World.insights(),
                                         setup: try await setupFrom(dir), out: out)
            case "checks":
                // Apple's three checks for (question, type) pairs, one JSON object per line in --pairs.
                guard let pairsPath = value("--pairs"), let index = value("--index"), let out = value("--out") else {
                    throw HarnessError("usage: ask-eval checks --questions F --pairs P.jsonl --index DIR --out O.jsonl")
                }
                let pairs = try String(contentsOfFile: pairsPath, encoding: .utf8).split(separator: "\n")
                    .map { try JSONDecoder().decode(GradeAll.Pair.self, from: Data($0.utf8)) }
                try await GradeAll.checks(questions: try QuestionFile.load(), insights: try await World.insights(), pairs: pairs,
                                          indexDir: URL(fileURLWithPath: index), out: out)
            case "trace":
                // Each question step by step through the bundled model folder, no Apple (tools/ask-eval/explain).
                guard let dir = value("--model-dir"), let out = value("--out") else {
                    throw HarnessError("usage: ask-eval trace --questions F --model-dir DIR --out O.jsonl")
                }
                let ins = try await World.insights()
                try await TraceEval.run(questions: try QuestionFile.load(), insights: ins, setup: try await setupFrom(dir), out: out)
            case "versions":
                let ins = try await World.insights()
                let classifier: any KindClassifier
                let cutoff: Double
                var rescueFloor: Double?
                if let dir = value("--model-dir") {
                    // The model folder the app bundles: its classifier, its cutoff, and (version 5) its Apple rescue.
                    let setup = try await setupFrom(dir)
                    guard let c = setup.classifier(ins) else { throw HarnessError("no classifier in \(dir)") }
                    classifier = c
                    cutoff = value("--cutoff").flatMap(Double.init) ?? setup.manifest.cutoff
                    rescueFloor = setup.manifest.appleRescueFloor
                    print("model \(setup.manifest.name): \(setup.loadedParts) parts, cutoff \(cutoff)"
                          + (rescueFloor.map { ", Apple rescue from \($0)" } ?? ""))
                } else {
                    guard let path = value("--classifier"), let c = value("--cutoff"), let cut = Double(c) else {
                        throw HarnessError("usage: ask-eval versions (--model-dir DIR | --classifier M --cutoff C) [--cutoff-classifier M3] [--out F] [--only a,b] [--no-apple]")
                    }
                    classifier = try await classifierFrom(path, ins)
                    cutoff = cut
                }
                if let f = value("--rescue-floor") { rescueFloor = Double(f) }
                var cutoffClassifier: (any KindClassifier)?
                if let p = value("--cutoff-classifier") { cutoffClassifier = try await classifierFrom(p, ins) }
                let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
                try await VersionsEval.run(questions: try QuestionFile.load(), insights: ins, classifier: classifier, cutoff: cutoff,
                                           cutoffClassifier: cutoffClassifier, rescueFloor: rescueFloor, out: value("--out"), only: only,
                                           appleToo: !args.contains("--no-apple"))
            case "chat", "followups", "phrasing":
                // The chat engine over a set (tools/ask-eval/strategies/results/CHAT.md): the app's classifier folder
                // (default Money/AI/TypedAskModel) and Apple model, learned wordings empty.
                guard let out = value("--out") else { throw HarnessError("usage: ask-eval chat|phrasing --questions F [--n 60] [--lines] --out O.jsonl | followups --pairs F --out O.jsonl [--model-dir DIR]") }
                let ins = try await World.insights()
                let setup = try await setupFrom(value("--model-dir") ?? "Money/AI/TypedAskModel")
                if args.first == "chat" {
                    try await ChatEval.runChat(questions: try QuestionFile.load(), insights: ins, setup: setup, out: out)
                } else if args.first == "phrasing" {
                    try await ChatEval.runPhrasing(questions: try QuestionFile.load(), insights: ins, setup: setup,
                                                   n: value("--n").flatMap(Int.init) ?? 60, lines: args.contains("--lines"), out: out)
                } else {
                    guard let pairs = value("--pairs") else { throw HarnessError("followups needs --pairs F") }
                    let list = try JSONDecoder().decode([ChatEval.Conversation].self, from: Data(contentsOf: URL(fileURLWithPath: pairs)))
                    try await ChatEval.runFollowups(conversations: list, insights: ins, setup: setup, out: out)
                }
            default:
                print("usage: ask-eval facts | expect | narrow [--out F] [--only a,b] | tap-answers --in F --out F"
                      + " | chat --questions F --out O | followups --pairs F --out O | phrasing --questions F [--n 60] [--lines] --out O"
                      + " | versions --classifier M --cutoff C [--cutoff-classifier M3] [--out F] [--only a,b] [--no-apple]")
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
