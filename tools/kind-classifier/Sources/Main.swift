import CoreML
import CreateML
import Foundation
import NaturalLanguage
@testable import MoneyCore

/// The typed Ask's type classifier: generate labelled questions from templates, train with Create ML, score on held-out
/// templates. Synthetic data only (`World`); nothing leaves this Mac. Never reads the eval's question sets.
///
///   kind-classifier generate --templates DIR [--phrases F] --out DIR [--per N] [--seed S] [--dev-share X]
///   kind-classifier train --data DIR --out MODEL.mlmodel [--algorithm bert|maxent]
///   kind-classifier dev --model MODEL.mlmodel --data DIR [--target 0.98]   (writes DIR/cutoff.txt)
///   kind-classifier predict --model MODEL.mlmodel TEXT...
@main
struct KindClassifierTool {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        func need(_ flag: String) throws -> URL {
            guard let v = value(flag) else { throw ToolError("missing \(flag)") }
            return URL(fileURLWithPath: v)
        }
        do {
            switch args.first ?? "help" {
            case "generate":
                let dir = try need("--templates"), out = try need("--out")
                let phrases = try Generator.phrases(value("--phrases").map { URL(fileURLWithPath: $0) }
                                                    ?? dir.appendingPathComponent("phrases.tsv"))
                let templates = try Generator.templates(in: dir)
                guard !templates.isEmpty else { throw ToolError("no templates in \(dir.path)") }
                let ins = try await World.insights()
                var g = Generator(pools: Generator.pools(ins, phrases: phrases),
                                  rng: SplitMix64(seed: UInt64(value("--seed") ?? "1") ?? 1))
                let (trainT, devT) = g.split(templates, devShare: Double(value("--dev-share") ?? "0.2") ?? 0.2)
                let per = Int(value("--per") ?? "20") ?? 20
                let train = trainT.flatMap { g.expand($0, per: per) }, dev = devT.flatMap { g.expand($0, per: per) }
                let skipped = templates.filter { t in !(train + dev).contains { $0.family == t.family } }
                for t in skipped { print("skipped (a slot has no choices): \(t.family) \(t.text)") }
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                let e = JSONEncoder()
                e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try e.encode(train).write(to: out.appendingPathComponent("train.json"))
                try e.encode(dev).write(to: out.appendingPathComponent("dev.json"))
                print("\(templates.count) templates (\(trainT.count) train, \(devT.count) dev) -> \(train.count) train, \(dev.count) dev questions")
            case "train":
                let data = try need("--data"), out = try need("--out")
                let train = try JSONDecoder().decode([Example].self, from: Data(contentsOf: data.appendingPathComponent("train.json")))
                let clock = ContinuousClock(), t0 = clock.now
                let model = try Trainer.train(train, algorithm: value("--algorithm") ?? "bert")
                try model.write(to: out)
                print("trained on \(train.count) questions in \(clock.now - t0) -> \(out.path)")
            case "dev":
                let data = try need("--data")
                let model = try NLModel(contentsOf: try await MLModel.compileModel(at: try need("--model")))
                let dev = try JSONDecoder().decode([Example].self, from: Data(contentsOf: data.appendingPathComponent("dev.json")))
                let target = Double(value("--target") ?? "0.98") ?? 0.98
                let cut = Trainer.report(Trainer.score(model, dev), target: target)
                let line = cut.map { String(format: "%.2f", $0) } ?? "none"
                try (line + "\n").write(to: data.appendingPathComponent("cutoff.txt"), atomically: true, encoding: .utf8)
                print("cutoff for \(target) right of shown on dev: \(line)")
            case "predict":
                let model = try NLModel(contentsOf: try await MLModel.compileModel(at: try need("--model")))
                let skip = Set([value("--model")].compactMap { $0 } + ["predict", "--model"])
                for text in args where !skip.contains(text) {
                    let h = model.predictedLabelHypotheses(for: text, maximumCount: 3).sorted { $0.value > $1.value }
                    print("\(text) -> " + h.map { "\($0.key) \(String(format: "%.2f", $0.value))" }.joined(separator: ", "))
                }
            default:
                print("usage: kind-classifier generate | train | dev | predict (see Main.swift)")
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }
}
