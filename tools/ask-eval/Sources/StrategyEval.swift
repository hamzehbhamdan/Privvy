import Foundation
@testable import MoneyCore

/// S: the strategies round's signals, one line per question (tools/ask-eval/strategies/PLAN.md). Every part runs once
/// and every candidate type is graded, so `strategies/combos.py` can score each combination (and its cutoffs) from
/// the file without running anything again:
/// - C, the bundled classifier's top three;
/// - R, the nearest filled templates by two embeddings;
/// - W, code's reading and answer for each candidate type (the classifier's three, Apple's pick, the nearest
///   templates' types), graded strictly as `versions` grades (figures, honesty, and the type);
/// - A, Apple's pick among the candidates with R's examples, and Apple's period, place and account in the code's own
///   words, which also give a second reading of each candidate (the details rewritten into words code reads exactly);
/// - V, Apple's same/different check of the app's restatement against the question, for the candidates a
///   combination could show, and the embedding similarity of question and restatement.
/// T, the tagger, is added when its model exists (`--tagger`).
enum StrategyEval {
    struct Guess: Codable { var id: String; var confidence: Double }

    struct Graded: Codable {
        /// unknowable, pastLookAhead, beforeData, missing, noAnswer, askBack or ok.
        var stop: String
        var restated: String?
        var details: [String] = []
        var answer: String?
        var right: Bool?
        var rightFigures: Bool?
        /// Apple's check of `restated` against the question.
        var verify: StrategyApple.Verify?
        /// Apple's check of the answer itself against the question (yes, partly or no in `verdict`).
        var answerCheck: StrategyApple.Verify?
        /// Apple's check of the restated question and the answer together, read by today's date (same or different).
        var match: StrategyApple.Verify?
        /// Cosine of question and restatement: contextual, sentence.
        var simC: Float?
        var simS: Float?
        /// Details the tagger found that this reading didn't use (labels).
        var unread: [String]?
    }

    struct Cand: Codable {
        var kind: String
        var slots: [String] = []
        /// Where it came from: clf1, clf2, clf3, apple, near.
        var via: [String]
        var code: Graded
        /// The same type read again after Apple's details were put in the code's own words; nil when Apple found
        /// none or the reading came out the same (`sameReading`).
        var rewritten: Graded?
        var sameReading: Bool?
        var rewrittenText: String?
    }

    struct Line: Codable {
        var id: String
        var question: String
        var kind: String?
        var kindAlso: [String]?
        var outside: Bool
        var style: String
        var pre: String?
        var clf: [Guess] = []
        var nearC: [StrategyIndex.Hit] = []
        var nearS: [StrategyIndex.Hit] = []
        var fields: StrategyApple.Fields?
        /// Per field (period, place, account): none (Apple found none), unmatched (its words aren't in the question),
        /// agree or disagree (code reads Apple's words and Apple's option the same or not), rewrite (code can't read
        /// the words, so Apple's option goes in their place for the rewritten reading).
        var fieldCheck: [String: String]?
        var pick: StrategyApple.Pick?
        var tags: [[String]]?
        var cands: [Cand] = []
        var seconds: [String: Double] = [:]
    }

    @MainActor
    static func run(questions: [Question], insights ins: Insights, setup: KindModels.Setup, indexDir: URL,
                    apple: Bool, tagger: StrategyTagger?, out: String, only: Set<String>?) async throws {
        let matcher = MerchantMatcher(persistent: false)
        let day = ins.today
        await matcher.prepare(ins.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let qs = Questions(data: AskData(insights: ins, matcher: matcher))
        guard let classifier = setup.classifier(ins) else { throw HarnessError("no classifier in the model folder") }
        let indexC = try StrategyIndex(folder: indexDir, embedding: .contextual)
        let indexS = try StrategyIndex(folder: indexDir, embedding: .sentence)
        let expected = Expected(ins: ins)
        let lists = Lists(ins, qs)
        if apple { StrategyApple.loadCache(indexDir.appendingPathComponent("apple-cache.json")) }
        defer { StrategyApple.saveCache() }
        print("periods Apple may pick: \(lists.periods.count); places \(lists.places.count); accounts \(lists.accounts.count)")
        let today = "Today is \(lists.todayText)."
        // Existing lines are kept (a long run can stop and go on).
        var done: [String: String] = [:]
        if let old = try? String(contentsOfFile: out, encoding: .utf8) {
            for l in old.split(separator: "\n") {
                if let d = l.data(using: .utf8), let x = try? JSONDecoder().decode(Line.self, from: Data(d)) { done[x.id] = String(l) }
            }
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var lines: [String] = []
        let clock = ContinuousClock()
        for q in questions where only?.contains(q.id) ?? true {
            if let d = done[q.id] { lines.append(d); continue }
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try expected.resolve(k) }
            var l = Line(id: q.id, question: q.question, kind: q.kind, kindAlso: q.kindAlso,
                         outside: (q.note ?? "").hasPrefix("OUTSIDE"), style: q.style)
            let oos = OutOfScope.classify(q.question).flatMap { o -> OutOfScope? in
                if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") { return nil }
                return o
            }
            l.pre = SmallTalk.classify(q.question) != nil ? "smallTalk" : oos != nil ? "outOfScope" : nil
            let nq = NarrowEval.normalized(q.question, qs)
            var t0 = clock.now
            l.clf = await classifier.kinds(of: q.question).prefix(3).map { Guess(id: $0.id, confidence: $0.confidence) }
            l.seconds["clf"] = (clock.now - t0).seconds
            t0 = clock.now
            let vC = indexC.vector(q.question), vS = indexS.vector(q.question)
            if let vC { l.nearC = indexC.nearest(vC, k: 12) }
            if let vS { l.nearS = indexS.nearest(vS, k: 12) }
            l.seconds["near"] = (clock.now - t0).seconds
            if let tagger {
                t0 = clock.now
                l.tags = tagger.spans(q.question).map { [$0.label, $0.text] }
                l.seconds["tagger"] = (clock.now - t0).seconds
            }
            // Candidate types: the classifier's three, the nearest templates' first two supported types, Apple's pick.
            var cands: [(String, [String])] = []
            func add(_ id: String, _ via: String) {
                guard id != "none", QuestionKind.named(id) != nil else { return }
                if let i = cands.firstIndex(where: { $0.0 == id }) { cands[i].1.append(via) } else { cands.append((id, [via])) }
            }
            for (i, g) in l.clf.enumerated() { add(g.id, "clf\(i + 1)") }
            var seenNear = Set<String>()
            for h in l.nearC where h.kind != "none" && seenNear.count < 2 && seenNear.insert(h.kind).inserted { add(h.kind, "near") }
            if apple && l.pre == nil {
                // Apple picks among the candidates so far, each with its nearest examples (R handed to A).
                let offered = cands.map { c -> (id: String, about: String, examples: [String]) in
                    let kind = QuestionKind.named(c.0)!
                    var ex = (l.nearC + l.nearS).filter { $0.kind == c.0 }.map(\.text)
                    ex = Array(NSOrderedSet(array: ex).array as! [String]).prefix(2).map { $0 }
                    if ex.isEmpty { ex = [kind.suggestion] }
                    return (c.0, kind.about, ex)
                }
                l.pick = await StrategyApple.pick(question: q.question, candidates: offered)
                if let p = l.pick { add(p.kind, "apple") }
                l.fields = await StrategyApple.fields(question: q.question, today: today, periods: lists.periods,
                                                      places: lists.places, accounts: lists.accounts)
                l.seconds["pick"] = l.pick?.seconds
                l.seconds["fields"] = l.fields?.seconds
            }
            // Each candidate through code, as TypedAsk does after the type is known.
            var rewrittenText: String?
            if let f = l.fields, f.error == nil { (l.fieldCheck, rewrittenText) = lists.check(q.question, f, qs) }
            let nq2 = rewrittenText.map { NarrowEval.normalized($0, qs) }
            for (id, via) in cands where l.pre == nil {
                let kind = QuestionKind.named(id)!
                var c = Cand(kind: id, slots: kind.slots.map(\.rawValue), via: via, code: await grade(kind, nq, qs, q, figures))
                if let nq2 {
                    let r1 = await qs.read(nq, for: kind, fill: nil), r2 = await qs.read(nq2, for: kind, fill: nil)
                    c.sameReading = r1 == r2
                    if r1 != r2 {
                        c.rewritten = await grade(kind, nq2, qs, q, figures)
                        c.rewrittenText = rewrittenText
                    }
                }
                // V: only for candidates a combination could show (an answer was worked out).
                func checked(_ g0: Graded, worth: Bool) async -> Graded {
                    var g = g0
                    guard g.stop == "ok" || g.stop == "askBack", let restated = g.restated else { return g }
                    if let vC, let r = indexC.vector(restated) { g.simC = StrategyIndex.cosine(vC, r) }
                    if let vS, let r = indexS.vector(restated) { g.simS = StrategyIndex.cosine(vS, r) }
                    if let tagger, let tags = l.tags { g.unread = tagger.unread(tags, reading: g.details, restated: restated) }
                    if apple, worth {
                        g.verify = await StrategyApple.verify(question: q.question, restated: restated)
                        l.seconds["verify", default: 0] += g.verify?.seconds ?? 0
                        if let answer = g.answer {
                            g.answerCheck = await StrategyApple.answerCheck(question: q.question, answer: answer)
                            l.seconds["answerCheck", default: 0] += g.answerCheck?.seconds ?? 0
                            g.match = await StrategyApple.match(question: q.question, restated: restated, answer: answer,
                                                                today: lists.todayText)
                            l.seconds["match", default: 0] += g.match?.seconds ?? 0
                        }
                    }
                    return g
                }
                // The classifier's second choice too: a close call can then keep whichever answer Apple says gives what
                // was asked.
                c.code = await checked(c.code, worth: via.contains("clf1") || via.contains("clf2") || via.contains("apple"))
                if let r = c.rewritten { c.rewritten = await checked(r, worth: true) }
                l.cands.append(c)
            }
            lines.append(String(decoding: try enc.encode(l), as: UTF8.self))
            let top = l.cands.first
            print("\(q.id) kind=\(q.kind ?? "-") clf=\(l.clf.first?.id ?? "-") \(String(format: "%.2f", l.clf.first?.confidence ?? 0))"
                  + " pick=\(l.pick?.kind ?? "-") top=\(top?.code.stop ?? l.pre ?? "-")"
                  + (top?.code.right == true ? " ok" : top?.code.right == false ? " WRONG" : "")
                  + (top?.code.verify.map { " v=\($0.verdict)" } ?? ""))
            fflush(stdout)
            if lines.count % 20 == 0 { try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8) }
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("wrote \(lines.count) lines -> \(out)")
    }

    /// One type through code's checks in `TypedAsk.ask`'s order (no score check: combinations decide that).
    static func grade(_ kind: QuestionKind, _ nq: String, _ qs: Questions, _ q: Question, _ figures: [String: Cents]) async -> Graded {
        if qs.k.unknowable(nq, skill: Questions.skill[kind.topic.rawValue] ?? kind.topic.rawValue) != nil, !qs.statusAsked(nq, kind) {
            return Graded(stop: "unknowable")
        }
        if ["upcoming", "cardPayment", "nextPaycheck"].contains(kind.id),
           qs.k.has(nq, "did i", "did my", "have i paid", "i paid", "last paid", "last pay", "last time") {
            return Graded(stop: "pastLookAhead")
        }
        var reading = await qs.read(nq, for: kind, fill: nil)
        var g = Graded(stop: "ok")
        g.restated = SentencePart.plain(qs.sentence(kind, reading))
        g.details = qs.describe(reading)
        if qs.beforeData(kind, reading, nq) != nil { g.stop = "beforeData"; return g }
        if kind.slots.contains(where: { !kind.optional.contains($0) && !qs.has(reading, $0) }) { g.stop = "missing"; return g }
        guard var answer = await qs.answer(kind, reading) else { g.stop = "noAnswer"; return g }
        if let back = await qs.askBack(kind, reading, nq), let first = back.choices.first {
            // Graded as the first choice, what shows when nobody taps (as `versions` grades it).
            g.stop = "askBack"
            reading = first.reading
            answer = first.answer
            g.restated = SentencePart.plain(qs.sentence(kind, reading))
            g.details = qs.describe(reading)
        }
        g.answer = answer.text
        var o = Outcome(id: q.id, engine: "strategies", mode: kind.id, run: 1)
        o.route = "narrow"
        o.answer = answer.text
        o.raw = answer.text
        o.toolFigures = answer.figures
        o.toolText = answer.text
        o.guesses = reading.loose.isEmpty ? [] : ["category"]
        let check = Checks.grade(q, o, ollama: true, expected: figures)
        let byFigures = check.honesty.isEmpty && check.exact != false
        let allowed = [q.kind].compactMap { $0 } + (q.kindAlso ?? [])
        g.rightFigures = byFigures
        g.right = byFigures && (q.kind == nil || allowed.contains(kind.id))
        return g
    }

    /// What Apple may pick from: periods in words code reads exactly (each checked here), and the person's own
    /// places and accounts.
    struct Lists {
        var periods: [String] = []
        var places: [String] = []
        var accounts: [String] = []
        var todayText: String

        init(_ ins: Insights, _ qs: Questions) {
            let day = ins.today
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "EEEE, MMMM d, yyyy"
            todayText = f.string(from: day.utcDate)
            var candidates = ["today", "this week", "last week", "this month", "last month", "this year", "last year",
                              "the last 7 days", "the last 14 days", "the last 30 days", "the last 60 days", "the last 90 days",
                              "the last 3 months", "the last 6 months", "the last 12 months",
                              "the next 7 days", "the next 14 days", "the next 30 days", "the rest of this month", "next month",
                              "all time"]
            f.dateFormat = "MMMM yyyy"
            var m = day.monthKey
            for _ in 0..<15 { candidates.append(f.string(from: m.firstDay.utcDate)); m = m.previous }
            // Keep a phrase only if code reads it as some period, window or span.
            periods = candidates.filter { p in
                qs.k.periodNamed(p) != nil || qs.window(p) != nil || qs.netWorthSpan(p) != nil
            }
            let year = DayRange(day.adding(days: -364), day)
            let cats = ins.ledger.categories.filter { $0.kind == .spending }.map(\.name)
            let stores = ins.summary.merchantCandidates(in: year).prefix(40).map(\.name)
            let bills = ins.bills.filter { $0.isActive && $0.direction == .outflow }.map(\.merchant)
            places = Array(NSOrderedSet(array: cats + stores + bills).array as! [String])
            accounts = qs.k.visibleAccounts.map(\.name) + ["checking", "savings", "credit cards", "investments"]
        }

        /// Apple's details against code's: for each field, code reads Apple's copied words and Apple's option. The
        /// question is rewritten only where code can't read the words at all.
        @MainActor func check(_ question: String, _ f: StrategyApple.Fields, _ qs: Questions) -> ([String: String], String?) {
            func norm(_ s: String) -> String { NarrowEval.normalized(s, qs) }
            func period(_ s: String) -> String? {
                let n = norm(s)
                if let p = qs.k.periodNamed(n) { return "p\(p.range)" }
                if let w = qs.window(n) { return "w\(w)" }
                if let x = qs.netWorthSpan(n) { return "s\(x)" }
                return nil
            }
            func place(_ s: String) -> String? {
                let n = norm(s)
                let t = qs.k.thingsNamed(n)
                let names = t.things.map { qs.k.name($0) } + qs.k.streamsNamed(n).map(\.merchant)
                return names.isEmpty ? nil : names.sorted().joined(separator: "+")
            }
            func account(_ s: String) -> String? {
                let a = qs.accountsIn(norm(s)).map(\.label)
                return a.isEmpty ? nil : a.sorted().joined(separator: "+")
            }
            var out: [String: String] = [:]
            var t = question
            var changed = false
            for (name, words, pick, read) in [("period", f.periodWords, f.period, period), ("place", f.placeWords, f.place, place),
                                              ("account", f.accountWords, f.account, account)] {
                guard pick != "none", words.trimmingCharacters(in: .whitespaces).count >= 2 else { out[name] = "none"; continue }
                guard let r = t.range(of: words, options: [.caseInsensitive]) else { out[name] = "unmatched"; continue }
                if let w = read(words) {
                    out[name] = w == read(pick) ? "agree" : "disagree"
                } else {
                    out[name] = "rewrite"
                    t.replaceSubrange(r, with: pick)
                    changed = true
                }
            }
            return (out, changed ? t : nil)
        }
    }
}
