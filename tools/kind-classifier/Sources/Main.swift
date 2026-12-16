import CoreML
import CreateML
import Foundation
import NaturalLanguage
@testable import MoneyCore

/// The typed Ask's type classifier: generate labelled questions from templates, train with Create ML, score on held-out
/// templates. Synthetic data only (`World`); nothing leaves this Mac. Never reads the eval's question sets.
///
///   kind-classifier generate --templates DIR --out DIR [--per N] [--seed S] [--dev-share X | --fold i/k]
///   kind-classifier train --data DIR --out MODEL.mlmodel [--algorithm bert|maxent]
///   kind-classifier dev --model MODEL.mlmodel --data DIR [--target 0.98]   (writes DIR/cutoff.txt and DIR/dev-misses.tsv)
///   kind-classifier cv --templates DIR [--folds 5] [--per 12] [--algorithm maxent|bert] [--target 0.98] [--out DIR]
///                                       k-fold over templates; pooled top-1, cutoff table and chosen cutoff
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
                let phrases = try Generator.phrases(in: dir)
                let templates = try Generator.templates(in: dir)
                guard !templates.isEmpty else { throw ToolError("no templates in \(dir.path)") }
                let ins = try await World.insights()
                var g = Generator(pools: Generator.pools(ins, phrases: phrases),
                                  rng: SplitMix64(seed: UInt64(value("--seed") ?? "1") ?? 1))
                let fold = value("--fold").flatMap { f -> (i: Int, k: Int)? in
                    let p = f.split(separator: "/").compactMap { Int($0) }
                    return p.count == 2 && p[0] >= 1 && p[0] <= p[1] ? (i: p[0] - 1, k: p[1]) : nil
                }
                let (trainT, devT) = g.split(templates, devShare: Double(value("--dev-share") ?? "0.2") ?? 0.2, fold: fold)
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
                let scored = Trainer.score(model, dev)
                let cut = Trainer.report(scored, target: target)
                try Trainer.misses(scored).write(to: data.appendingPathComponent("dev-misses.tsv"), atomically: true, encoding: .utf8)
                let line = cut.map { String(format: "%.2f", $0) } ?? "none"
                try (line + "\n").write(to: data.appendingPathComponent("cutoff.txt"), atomically: true, encoding: .utf8)
                print("cutoff for \(target) right of shown on dev: \(line)")
            case "cv":
                // k-fold over templates: every template is held out once, its questions scored by a model that never saw
                // it. The pooled scores give top-1 and the cutoff for the final model, trained on all templates.
                let dir = try need("--templates")
                let k = Int(value("--folds") ?? "5") ?? 5, per = Int(value("--per") ?? "12") ?? 12
                let seed = UInt64(value("--seed") ?? "1") ?? 1
                let target = Double(value("--target") ?? "0.98") ?? 0.98
                let templates = try Generator.templates(in: dir)
                let pools = Generator.pools(try await World.insights(), phrases: try Generator.phrases(in: dir))
                var pooled: [Trainer.Scored] = []
                for i in 0..<k {
                    var g = Generator(pools: pools, rng: SplitMix64(seed: seed))
                    let (trainT, devT) = g.split(templates, devShare: 0.2, fold: (i: i, k: k))
                    let train = trainT.flatMap { g.expand($0, per: per) }, dev = devT.flatMap { g.expand($0, per: per) }
                    let classifier = try Trainer.train(train, algorithm: value("--algorithm") ?? "maxent")
                    let scored = Trainer.score(try NLModel(mlModel: classifier.model), dev)
                    print("fold \(i + 1)/\(k): \(train.count) train, \(dev.count) dev, top-1 \(Trainer.pct(scored.filter { $0.kind == $0.top }.count, scored.count))")
                    pooled += scored
                }
                let cut = Trainer.report(pooled, target: target)
                if let out = value("--out") {
                    let dirURL = URL(fileURLWithPath: out)
                    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                    try Trainer.misses(pooled).write(to: dirURL.appendingPathComponent("cv-misses.tsv"), atomically: true, encoding: .utf8)
                    try ((cut.map { String(format: "%.2f", $0) } ?? "none") + "\n")
                        .write(to: dirURL.appendingPathComponent("cutoff.txt"), atomically: true, encoding: .utf8)
                }
                print("cutoff for \(target) right of shown, pooled over \(k) folds: \(cut.map { String(format: "%.2f", $0) } ?? "none")")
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
