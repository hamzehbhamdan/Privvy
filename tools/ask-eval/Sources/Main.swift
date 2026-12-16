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
///   ask-eval pipeline --items I.json --preds P.jsonl --out O.jsonl [--apple-cache F.json]
///                                        dev sets through TypedAsk with saved predictions replayed (versions 2, and
///                                        with --apple-cache 1 and 4; Apple's answers kept in F). `pipeline.py` reads O.
///   ask-eval versions --classifier M --cutoff C [--cutoff-classifier M3] [--out F] [--only a,b] [--no-apple]
///                                        the four typed versions in one pass (Apple; classifier; classifier with cutoff C;
///                                        both agree). M is a compiled .mlmodelc or an .mlmodel; version 3 uses M3 when
///                                        given. `versions_summary.py` reads F. --no-apple runs the two classifier versions only.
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
            case "narrow":
                let ins = try await World.insights()
                let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
                try await NarrowEval.run(questions: try QuestionFile.load(), insights: ins, out: value("--out"), only: only)
            case "tap-answers":
                let ins = try await World.insights()
                guard let input = value("--in"), let output = value("--out") else { throw HarnessError("usage: ask-eval tap-answers --in F --out F") }
                try await TapAnswers.run(input: input, output: output, insights: ins)
            case "pipeline":
                guard let itemsPath = value("--items"), let predsPath = value("--preds"), let out = value("--out") else {
                    throw HarnessError("usage: ask-eval pipeline --items I.json --preds P.jsonl --out O.jsonl [--apple-cache F.json]")
                }
                let items = try JSONDecoder().decode([PipelineEval.Item].self, from: Data(contentsOf: URL(fileURLWithPath: itemsPath)))
                let preds = try String(contentsOfFile: predsPath, encoding: .utf8).split(separator: "\n")
                    .map { try JSONDecoder().decode(PipelineEval.Pred.self, from: Data($0.utf8)) }
                try await PipelineEval.run(items: items, preds: preds, insights: try await World.insights(), out: out,
                                           apple: value("--apple-cache").map { URL(fileURLWithPath: $0) })
            case "versions":
                guard let path = value("--classifier"), let c = value("--cutoff"), let cutoff = Double(c) else {
                    throw HarnessError("usage: ask-eval versions --classifier M --cutoff C [--cutoff-classifier M3] [--out F] [--only a,b] [--no-apple]")
                }
                func open(_ path: String) async throws -> NLKindClassifier {
                    var url = URL(fileURLWithPath: path)
                    if url.pathExtension == "mlmodel" { url = try await MLModel.compileModel(at: url) }
                    guard let c = NLKindClassifier(compiledAt: url) else { throw HarnessError("can't open the classifier at \(path)") }
                    return c
                }
                let classifier = try await open(path)
                var cutoffClassifier: NLKindClassifier?
                if let p = value("--cutoff-classifier") { cutoffClassifier = try await open(p) }
                let ins = try await World.insights()
                let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
                try await VersionsEval.run(questions: try QuestionFile.load(), insights: ins, classifier: classifier, cutoff: cutoff,
                                           cutoffClassifier: cutoffClassifier, out: value("--out"), only: only, appleToo: !args.contains("--no-apple"))
            default:
                print("usage: ask-eval facts | expect | narrow [--out F] [--only a,b] | tap-answers --in F --out F"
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
