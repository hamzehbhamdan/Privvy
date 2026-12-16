import CoreML
import CreateML
import Foundation
import NaturalLanguage
@testable import MoneyCore

/// The typed Ask's type classifier: generate labelled questions from templates, train with Create ML, score on held-out
/// templates. Synthetic data only (`World`); nothing leaves this Mac. Never reads the eval's question sets.
///
///   kind-classifier generate --templates DIR --out DIR [--per N] [--seed S] [--dev-share X | --fold i/k]
///   kind-classifier train --data DIR --out MODEL.mlmodel [--algorithm bert|maxent] [--chars]
///                                       --chars: train on MoneyCore's KindCharGrams pieces (data made with --delex names)
///   kind-classifier dev --model MODEL.mlmodel --data DIR [--target 0.98]   (writes DIR/cutoff.txt and DIR/dev-misses.tsv)
///   kind-classifier cv --templates DIR [--folds 5] [--per 12] [--algorithm maxent|bert] [--target 0.98] [--out DIR]
///                                       k-fold over templates; pooled top-1, cutoff table and chosen cutoff
///   kind-classifier score --model M --items A.json[,B.json] --out-dir D [--name N] [--delex names] [--chars]
///                                       predictions per set (--chars after the placeholders, as the char model reads)
///   kind-classifier head --cache DIR (--train T.json | --templates DIR [--fold i/k] [--per N]) --items A.json[,…]
///       --out-dir D --name N [--embedding contextual|contextualMax|sentence|both] [--method lr|knn|centroid]
///       [--l2 X --iters N --rate X --balance --save H.json] [--k N --power X] [--temp X]
///   kind-classifier tagger --templates DIR --out DIR [--per 3] [--seed S] [--dev-share 0.2] [--algorithm crf|bert]
///                                       word tagger (STORE, MONTH, ... labels) trained and scored on dev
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
        if args.contains("--plain-pools") { Generator.richPools = false }
        do {
            if args.contains("--typofix") { Generator.typofix = await Typofix.make(try await World.insights()) }
            if let n = value("--top").flatMap(Int.init) { Experiments.topN = n }
            if let level = value("--delex").flatMap(Delex.Level.init(rawValue:)) {
                Generator.delex = Delex(try await World.insights(), level: level)
            }
            for pair in (value("--merge") ?? "").split(separator: ",") {
                let p = pair.split(separator: "=").map(String.init)
                if p.count == 2 { Generator.merge[p[0]] = p[1] }
            }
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
            case "tagger":
                let dir = try need("--templates"), out = try need("--out")
                let algorithm = value("--algorithm") ?? "crf"
                let phrases = try Generator.phrases(in: dir)
                let templates = try Generator.templates(in: dir)
                guard !templates.isEmpty else { throw ToolError("no templates in \(dir.path)") }
                var g = Generator(pools: Generator.pools(try await World.insights(), phrases: phrases),
                                  rng: SplitMix64(seed: UInt64(value("--seed") ?? "1") ?? 1))
                let (trainT, devT) = g.split(templates, devShare: Double(value("--dev-share") ?? "0.2") ?? 0.2)
                let per = Int(value("--per") ?? "3") ?? 3
                let train = trainT.flatMap { g.expandTagged($0, per: per) }, dev = devT.flatMap { g.expandTagged($0, per: per) }
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                let e = JSONEncoder()
                e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try e.encode(train).write(to: out.appendingPathComponent("train.json"))
                try e.encode(dev).write(to: out.appendingPathComponent("dev.json"))
                print("\(templates.count) templates (\(trainT.count) train, \(devT.count) dev) -> \(train.count) train, \(dev.count) dev sentences")
                let clock = ContinuousClock(), t0 = clock.now
                let tagger = try TaggerTool.train(train, algorithm: algorithm)
                let modelURL = out.appendingPathComponent("tagger-\(algorithm).mlmodel")
                try tagger.write(to: modelURL)
                print("trained \(algorithm) in \(clock.now - t0) -> \(modelURL.path)")
                let model = try NLModel(contentsOf: try await MLModel.compileModel(at: modelURL))
                let report = TaggerTool.score(model, dev)
                print(report)
                try report.write(to: out.appendingPathComponent("dev-report-\(algorithm).txt"), atomically: true, encoding: .utf8)
                try (TaggerTool.lastMisses.joined(separator: "\n") + "\n")
                    .write(to: out.appendingPathComponent("dev-misses-\(algorithm).tsv"), atomically: true, encoding: .utf8)
            case "train":
                let data = try need("--data"), out = try need("--out")
                var train = try JSONDecoder().decode([Example].self, from: Data(contentsOf: data.appendingPathComponent("train.json")))
                // --chars: the char-piece model (MoneyCore's KindCharGrams), on text that already has placeholders.
                if args.contains("--chars") { train = train.map { Example(text: KindCharGrams.apply($0.text), kind: $0.kind, family: $0.family) } }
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
            case "delex":
                // Prints a set's questions with placeholders, to check the rules.
                // --app: MoneyCore's KindPlaceholders (what the app and the eval run), to check it matches --delex names.
                let app = args.contains("--app") ? KindPlaceholders(insights: try await World.insights()) : nil
                for it in try Experiments.items(try need("--items")) {
                    var t = Generator.typofix?(it.text) ?? it.text
                    if let a = app { t = a.apply(t) } else if let d = Generator.delex { t = d.apply(t) }
                    if args.contains("--chars") { t = KindCharGrams.apply(t) }
                    print(t)
                }
            case "score":
                // Any compiled-or-not Create ML model over labelled sets, one prediction file per set.
                let model = try NLModel(contentsOf: try await MLModel.compileModel(at: try need("--model")))
                let outDir = try need("--out-dir"), name = value("--name") ?? "model"
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                for path in (value("--items") ?? "").split(separator: ",").map(String.init) {
                    let url = URL(fileURLWithPath: path)
                    var items = try Experiments.items(url)
                    if let f = Generator.typofix { for i in items.indices { items[i].text = f(items[i].text) } }
                    if let d = Generator.delex { for i in items.indices { items[i].text = d.apply(items[i].text) } }
                    if args.contains("--chars") { for i in items.indices { items[i].text = KindCharGrams.apply(items[i].text) } }
                    let preds = Experiments.score(model, items)
                    try Experiments.write(preds, to: outDir.appendingPathComponent("\(name).\(url.deletingPathExtension().lastPathComponent).jsonl"))
                }
                print("scored \(name)")
            case "head":
                // A small head on OS embeddings: trains on generated questions (a file, or templates with a fold held
                // out), then predicts the given sets. With --fold, also predicts the held-out templates as `tdev`.
                let emb = Experiments.Embedding(rawValue: value("--embedding") ?? "contextual") ?? .contextual
                let embedder = try Experiments.Embedder(emb, cacheDir: try need("--cache"))
                var train: [Example], tdev: [Example] = []
                if let dir = value("--templates") {
                    let templates = try Generator.templates(in: URL(fileURLWithPath: dir))
                    let pools = Generator.pools(try await World.insights(), phrases: try Generator.phrases(in: URL(fileURLWithPath: dir)))
                    var g = Generator(pools: pools, rng: SplitMix64(seed: UInt64(value("--seed") ?? "1") ?? 1))
                    let fold = value("--fold").flatMap { f -> (i: Int, k: Int)? in
                        let p = f.split(separator: "/").compactMap { Int($0) }
                        return p.count == 2 ? (i: p[0] - 1, k: p[1]) : nil
                    }
                    let (trainT, devT) = g.split(templates, devShare: fold == nil ? 0 : 0.2, fold: fold)
                    let per = Int(value("--per") ?? "12") ?? 12
                    train = trainT.flatMap { g.expand($0, per: per) }
                    tdev = devT.flatMap { g.expand($0, per: per) }
                } else {
                    train = try JSONDecoder().decode([Example].self, from: Data(contentsOf: try need("--train")))
                }
                let classes = Array(Set(train.map(\.kind))).sorted()
                let index = Dictionary(uniqueKeysWithValues: classes.enumerated().map { ($1, $0) })
                let labels = train.map { index[$0.kind]! }
                let clock = ContinuousClock(), t0 = clock.now
                let (x, dim) = try embedder.matrix(train.map(\.text))
                print("embedded \(train.count) training questions (\(dim) dims) in \(clock.now - t0)")
                let method = value("--method") ?? "lr"
                var head: Experiments.Head?
                if method == "lr" {
                    var weights: [Float]?
                    if args.contains("--balance") {
                        var counts = [Float](repeating: 0, count: classes.count)
                        for l in labels { counts[l] += 1 }
                        let avg = Float(labels.count) / Float(classes.count)
                        weights = counts.map { avg / max($0, 1) }
                    }
                    head = Experiments.trainHead(x: x, rows: train.count, dim: dim, labels: labels, classes: classes,
                                                 l2: Float(value("--l2") ?? "0.001") ?? 0.001,
                                                 iterations: Int(value("--iters") ?? "300") ?? 300,
                                                 rate: Float(value("--rate") ?? "0.05") ?? 0.05, weights: weights)
                    print("trained in \(clock.now - t0)")
                    if let save = value("--save") {
                        try JSONEncoder().encode(head!).write(to: URL(fileURLWithPath: save))
                    }
                }
                let outDir = try need("--out-dir"), name = value("--name") ?? "head"
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                var sets: [(String, [Experiments.Item])] = (value("--items") ?? "").split(separator: ",").map { p in
                    let url = URL(fileURLWithPath: String(p))
                    return (url.deletingPathExtension().lastPathComponent, (try? Experiments.items(url)) ?? [])
                }
                if !tdev.isEmpty {
                    sets.append(("tdev", tdev.enumerated().map { Experiments.Item(id: "\($0.element.family)#\($0.offset)", text: $0.element.text, kind: $0.element.kind) }))
                }
                for (setName, items) in sets where !items.isEmpty {
                    let (q, _) = try embedder.matrix(items.map(\.text))
                    let probs: [[Float]]
                    switch method {
                    case "knn":
                        probs = Experiments.knn(train: x, rows: train.count, labels: labels, query: q, rows: items.count, dim: dim,
                                                k: Int(value("--k") ?? "15") ?? 15, classes: classes.count,
                                                power: Float(value("--power") ?? "4") ?? 4)
                    case "centroid":
                        probs = Experiments.centroid(train: x, rows: train.count, labels: labels, query: q, rows: items.count, dim: dim,
                                                     classes: classes.count, temperature: Float(value("--temp") ?? "0.05") ?? 0.05)
                    default:
                        probs = head!.probabilities(q, rows: items.count)
                    }
                    try Experiments.write(Experiments.preds(items, probs, classes: classes),
                                          to: outDir.appendingPathComponent("\(name).\(setName).jsonl"))
                }
                print("done \(name) in \(clock.now - t0)")
                if args.contains("--also-maxent") {
                    // The same questions (same held-out templates, same ids) for maxent with placeholders, so the two
                    // can be averaged on template dev as well as on the dev sets.
                    let ph = KindPlaceholders(insights: try await World.insights())
                    let dx = train.map { Example(text: ph.apply($0.text), kind: $0.kind, family: $0.family) }
                    let model = try Trainer.train(dx, algorithm: "maxent")
                    let file = outDir.appendingPathComponent("\(name)-maxent.mlmodel")
                    try model.write(to: file)
                    let nl = try NLModel(contentsOf: try await MLModel.compileModel(at: file))
                    for (setName, items) in sets where !items.isEmpty {
                        let placed = items.map { var i = $0; i.text = ph.apply(i.text); return i }
                        try Experiments.write(Experiments.score(nl, placed),
                                              to: outDir.appendingPathComponent("\(name)-maxent.\(setName).jsonl"))
                    }
                    print("done \(name)-maxent in \(clock.now - t0)")
                }
            case "headscore":
                // A saved head (`head --save`, or models/kind-head-v5.json) over labelled sets, no training.
                let head = try JSONDecoder().decode(Experiments.Head.self, from: Data(contentsOf: try need("--load")))
                let emb = Experiments.Embedding(rawValue: value("--embedding") ?? "contextual") ?? .contextual
                let embedder = try Experiments.Embedder(emb, cacheDir: try need("--cache"))
                let outDir = try need("--out-dir"), name = value("--name") ?? "head"
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                for path in (value("--items") ?? "").split(separator: ",").map(String.init) {
                    let url = URL(fileURLWithPath: path)
                    let items = try Experiments.items(url)
                    let (q, _) = try embedder.matrix(items.map(\.text))
                    try Experiments.write(Experiments.preds(items, head.probabilities(q, rows: items.count), classes: head.classes),
                                          to: outDir.appendingPathComponent("\(name).\(url.deletingPathExtension().lastPathComponent).jsonl"))
                }
                print("scored \(name)")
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
