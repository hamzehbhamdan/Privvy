import Foundation
@testable import MoneyCore

/// The Ask eval harness. Synthetic data only (`World`), local models only (Apple Intelligence on this Mac). Model runs
/// are strictly one at a time. The questions are answered by MoneyCore's own code (`Questions`, `TypedAsk`, `TypoFixer`)
/// with `AppleQuestionModel`, the same model the app uses.
///
///   ask-eval facts                       what the synthetic world holds on the fixed day
///   ask-eval expect                      works out every question's expected figures and writes them into the set
///   ask-eval narrow [--out F] [--only a,b]  N: the typed Ask over the set with Apple Intelligence (`narrow_summary.py` reads F)
///   ask-eval tap-answers --in F --out F  the tap-only answers for {key, type, question} items, no model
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
            default:
                print("usage: ask-eval facts | expect | narrow [--out F] [--only a,b] | tap-answers --in F --out F")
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
