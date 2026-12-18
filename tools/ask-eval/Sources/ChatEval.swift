import Foundation
import AppKit
@testable import MoneyCore

/// The chat engine (`AskChat`) over the question sets, with the app's classifier folder and Apple model, graded the way
/// `VersionsEval` grades typed Ask (figures right, and the kind is the question's `kind` or one in `kindAlso`).
///  - `chat`: each question once from a fresh state, next to typed Ask's own outcome for the same question.
///  - `followups`: conversations (tools/ask-eval/Fixtures/followups1.json, held out: never tuned against).
///  - `phrasing`: the friendly line on turns that get one.
/// Output files hold ids, kinds, paths and timings only, never a question's or a follow-up's words.
enum ChatEval {
    // MARK: Shared

    struct Env {
        let qs: Questions
        let typed: TypedAsk
        let chat: AskChat
        let expected: Expected
        let nameSet: Set<String>
        /// The seen-this-turn view of `NarrowEval.normalized`.
        @MainActor func normalized(_ text: String) -> String { NarrowEval.normalized(text, qs) }
    }

    @MainActor
    static func environment(insights: Insights, setup: KindModels.Setup) async -> Env {
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let qs = Questions(data: AskData(insights: insights, matcher: matcher))
        let typed = KindModels.typedAsk(setup, qs, model: AppleQuestionModel(), apple: true)
        return Env(qs: qs, typed: typed, chat: AskChat(typed: typed, learned: LearnedWordings()), expected: Expected(ins: insights),
                   nameSet: Set(TypoFixer.fullNames(qs)))
    }

    /// The strict grade `VersionsEval` gives a shown answer (`Checks.strictGrade`).
    static func grade(_ q: Question, _ figures: [String: Cents], kind: QuestionKind, reading: Reading, answer: QuestionAnswer) -> Bool {
        Checks.strictGrade(q, figures, kind: kind, reading: reading, answer: answer, engine: "chat", mode: "chat").strict
    }

    static func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "n/a" : String(format: "%.1f%% (%d/%d)", 100 * Double(a) / Double(b), a, b) }

    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        return s[min(s.count - 1, Int((p * Double(s.count - 1)).rounded()))]
    }

    static func name(_ t: ChatTurn) -> String {
        switch t {
        case .answer: "answer"
        case .askBack: "askBack"
        case .guesses: "guesses"
        case .confirmFollowUp: "confirm"
        case .cantAnswer: "cantAnswer"
        case .reply: "reply"
        case .notMatched: "notMatched"
        }
    }

    static func write<T: Encodable>(_ lines: [T], to out: String?) throws {
        guard let out else { return }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try (lines.map { String(decoding: try e.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }

    // MARK: chat

    struct ChatLineOut: Codable {
        var id: String
        var settled: Bool
        var kind: String?
        var pre: String?
        var turn: String
        /// The kind answered, or each guess's kind.
        var kinds: [String]
        /// Answer or question back (its first choice): shown at once.
        var shown: Bool
        var right: Bool?
        /// For guesses: each one's kind is in the labels / each one's answer is right by the strict grade.
        var guessKindIn: [Bool]
        var guessRight: [Bool]
        var seconds: Double
        var typed: String
        var typedShown: Bool
        var typedRight: Bool?
        /// The kind of the typed outcome (answered, asked back, or offered as "did you mean"); nil for a reply or a decline.
        var typedKind: String?
        var typedSeconds: Double
        /// The chat's first turn is an answer with the "How did I do?" row under it (shown while unsure).
        var asksHowDidIDo = false
    }

    @MainActor
    static func runChat(questions: [Question], insights: Insights, setup: KindModels.Setup, out: String?) async throws {
        let env = await environment(insights: insights, setup: setup)
        var lines: [ChatLineOut] = []
        let clock = ContinuousClock()
        for q in questions {
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try env.expected.resolve(k) }
            let oos = OutOfScope.classify(q.question).flatMap { o -> OutOfScope? in
                if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") { return nil }
                return o
            }
            let pre: String? = SmallTalk.classify(q.question) != nil ? "smallTalk" : oos != nil ? "outOfScope" : nil
            let nq = env.normalized(q.question)
            let labels = [q.kind].compactMap { $0 } + (q.kindAlso ?? [])
            var line = ChatLineOut(id: q.id, settled: q.labelSettled ?? true, kind: q.kind, pre: pre, turn: "", kinds: [], shown: false,
                                   right: nil, guessKindIn: [], guessRight: [], seconds: 0, typed: "", typedShown: false,
                                   typedRight: nil, typedKind: nil, typedSeconds: 0)
            // Chat, from a fresh state.
            let t0 = clock.now
            let (turn, _, _, _) = await env.chat.reply(to: .words(q.question, normalized: nq), state: ChatState())
            line.seconds = (clock.now - t0).seconds
            line.turn = name(turn)
            switch turn {
            case .answer(let k, let r, let a, let asks):
                line.kinds = [k.id]
                line.asksHowDidIDo = asks
                line.shown = true
                line.right = grade(q, figures, kind: k, reading: r, answer: a)
            case .askBack(let k, let back):
                line.kinds = [k.id]
                if let first = back.choices.first {
                    line.shown = true
                    line.right = grade(q, figures, kind: k, reading: first.reading, answer: first.answer)
                }
            case .guesses(let list):
                line.kinds = list.map { $0.kind.id }
                line.guessKindIn = list.map { labels.contains($0.kind.id) }
                line.guessRight = list.map { grade(q, figures, kind: $0.kind, reading: $0.reading, answer: $0.answer) }
            default: break
            }
            // Typed Ask's own outcome for the same question.
            let t1 = clock.now
            let outcome = await env.typed.ask(q.question, normalized: nq)
            line.typedSeconds = (clock.now - t1).seconds
            switch outcome {
            case .reply: line.typed = "reply"
            case .answered(let k, let r, let a, _):
                line.typed = "answered"
                line.typedKind = k.id
                line.typedShown = true
                line.typedRight = grade(q, figures, kind: k, reading: r, answer: a)
            case .didYouMean(let k, _):
                line.typed = "didYouMean"
                line.typedKind = k.id
            case .askBack(let k, let back):
                line.typed = "askBack"
                line.typedKind = k.id
                if let first = back.choices.first {
                    line.typedShown = true
                    line.typedRight = grade(q, figures, kind: k, reading: first.reading, answer: first.answer)
                }
            case .cantAnswer: line.typed = "cantAnswer"
            }
            lines.append(line)
            let mark = line.shown ? (line.right == true ? "ok" : "WRONG") : "-"
            print("\(q.id) chat=\(line.turn) \(mark) typed=\(line.typed) \(line.typedShown ? (line.typedRight == true ? "ok" : "WRONG") : "-")")
            fflush(stdout)
        }
        try write(lines, to: out)
        summarizeChat(lines)
    }

    static func summarizeChat(_ all: [ChatLineOut]) {
        for (title, set) in [("settled labels", all.filter { $0.settled }), ("all labels", all)] {
            let n = set.count
            func count(_ t: String) -> Int { set.filter { $0.turn == t }.count }
            let shown = set.filter { $0.shown }
            let tshown = set.filter { $0.typedShown }
            print("\n== chat, \(title): \(n) questions ==")
            print("answered at once (answer or question back): \(pct(shown.count, n))   [answer \(count("answer")), askBack \(count("askBack"))]")
            print("\"How did I do?\" row shown: \(pct(set.filter { $0.asksHowDidIDo }.count, n))   [of those, right \(pct(set.filter { $0.asksHowDidIDo && $0.right == true }.count, set.filter { $0.asksHowDidIDo }.count))]")
            print("guesses: \(pct(count("guesses"), n))")
            print("can't answer: \(pct(count("cantAnswer"), n))   not matched: \(pct(count("notMatched"), n))   fixed reply: \(pct(count("reply"), n))")
            print("chat right of shown: \(pct(shown.filter { $0.right == true }.count, shown.count))   right of all questions: \(pct(shown.filter { $0.right == true }.count, n))")
            print("typed right of shown: \(pct(tshown.filter { $0.typedRight == true }.count, tshown.count))   shown \(pct(tshown.count, n))   right of all: \(pct(tshown.filter { $0.typedRight == true }.count, n))")
            let g = set.filter { $0.turn == "guesses" }
            func first(_ x: ChatLineOut) -> Bool { x.guessKindIn.first == true }
            func later(_ x: ChatLineOut) -> Bool { !first(x) && x.guessKindIn.dropFirst().contains(true) }
            print("guess lists (kind is in the labels): 1st \(pct(g.filter(first).count, g.count)), 2nd-3rd \(pct(g.filter(later).count, g.count)), none \(pct(g.filter { !first($0) && !later($0) }.count, g.count))")
            func f2(_ x: ChatLineOut) -> Bool { x.guessRight.first == true }
            func l2(_ x: ChatLineOut) -> Bool { !f2(x) && x.guessRight.dropFirst().contains(true) }
            print("guess lists (strict: figures too): 1st \(pct(g.filter(f2).count, g.count)), 2nd-3rd \(pct(g.filter(l2).count, g.count)), none \(pct(g.filter { !f2($0) && !l2($0) }.count, g.count))")
            let times = set.map { $0.seconds }
            print("chat turn time: median \(String(format: "%.2f", percentile(times, 0.5))) s, p95 \(String(format: "%.2f", percentile(times, 0.95))) s; typed Ask: median \(String(format: "%.2f", percentile(set.map { $0.typedSeconds }, 0.5))) s, p95 \(String(format: "%.2f", percentile(set.map { $0.typedSeconds }, 0.95))) s")
        }
    }

    // MARK: followups

    struct Expect: Codable {
        var kind: String
        var figures: [String]
        var follow: String?
    }

    struct Conversation: Codable {
        var id: String
        var group: String
        var turns: [String]
        var expect: [Expect]
        var style: String
        var note: String?
    }

    struct TurnOut: Codable {
        var follow: String
        /// followUp, confirm, newQuestion, or none (no question above, or a fixed reply).
        var path: String
        var turn: String
        var right: Bool
        /// For a "new" turn: the turn is also an answer to its own label, right.
        var ownRight: Bool
        var seconds: Double
    }

    struct ConvOut: Codable {
        var id: String
        var group: String
        var skipped: Bool
        var turns: [TurnOut]
    }

    /// A question for `Checks.grade` from a label: its kind and figure keys.
    static func labelQuestion(_ id: String, _ e: Expect) -> Question {
        Question(id: id, question: "", skill: "", style: "plain", tools: [], figures: e.figures.isEmpty ? nil : e.figures,
                 honest: "exact", subset: false, kind: e.kind)
    }

    @MainActor
    static func runFollowups(conversations: [Conversation], insights: Insights, setup: KindModels.Setup, out: String?) async throws {
        let env = await environment(insights: insights, setup: setup)
        let clock = ContinuousClock()
        var outs: [ConvOut] = []
        var badKeys = 0
        var unresolved = 0
        for c in conversations {
            var rec = ConvOut(id: c.id, group: c.group, skipped: false, turns: [])
            func figs(_ e: Expect) -> [String: Cents]? {
                var f: [String: Cents] = [:]
                for k in e.figures { guard let v = try? env.expected.resolve(k) else { unresolved += 1; return nil }; f[k] = v }
                return f
            }
            func ok(_ e: Expect, _ k: QuestionKind, _ r: Reading, _ a: QuestionAnswer) -> Bool {
                guard let f = figs(e) else { return false }
                return grade(labelQuestion(c.id, e), f, kind: k, reading: r, answer: a)
            }
            guard c.turns.count == c.expect.count, c.turns.count >= 2, figs(c.expect[0]) != nil else {
                badKeys += 1
                rec.skipped = true
                outs.append(rec)
                continue
            }
            // Turn 1, fresh.
            var state = ChatState()
            let nq0 = env.normalized(c.turns[0])
            let (t1, s1, _, _) = await env.chat.reply(to: .words(c.turns[0], normalized: nq0), state: state)
            guard case .answer(let k1, let r1, let a1, _) = t1, ok(c.expect[0], k1, r1, a1) else {
                rec.skipped = true
                outs.append(rec)
                print("\(c.id) skipped")
                continue
            }
            state = s1
            var marks = ""
            for i in 1..<c.turns.count {
                let e = c.expect[i], text = c.turns[i], nq = env.normalized(text)
                let follow = e.follow ?? "new"
                // The path the engine took, from the same inputs it uses.
                var path = "none"
                if env.typed.fixedReply(text) == nil, let above = state.above {
                    let best = await env.typed.ranked(text).first
                    switch await env.qs.followUp(nq, after: above.kind, above.reading, best: best, floor: AskChat.ownQuestionSure) {
                    case .followUp: path = "followUp"
                    case .confirm: path = "confirm"
                    case .newQuestion: path = "newQuestion"
                    }
                }
                let t0 = clock.now
                let (turn, next, _, _) = await env.chat.reply(to: .words(text, normalized: nq), state: state)
                let secs = (clock.now - t0).seconds
                var held: (QuestionKind, Reading, QuestionAnswer)?
                switch turn {
                case .answer(let k, let r, let a, _): held = (k, r, a)
                case .confirmFollowUp(let k, let r, let a, _): held = (k, r, a)
                default: break
                }
                // A label of kind "none" is answered right by a decline.
                let declined = ["cantAnswer", "reply", "notMatched"].contains(name(turn))
                let own = e.kind == "none" ? declined : (held.map { ok(e, $0.0, $0.1, $0.2) } ?? false)
                let right: Bool
                if follow == "yes" {
                    right = (path == "followUp" || path == "confirm") && own
                } else {
                    right = path == "newQuestion"
                }
                rec.turns.append(TurnOut(follow: follow, path: path, turn: name(turn), right: right,
                                         ownRight: follow == "new" && path == "newQuestion" && own, seconds: secs))
                marks += follow == "yes" ? (right ? "Y" : "y") : (right ? (own ? "N" : "n") : "x")
                // A confirm that was right is said yes to, so the next turn follows from it.
                if case .confirmFollowUp = turn, right { state = (await env.chat.reply(to: .yes, state: next)).1 } else { state = next }
            }
            outs.append(rec)
            print("\(c.id) \(c.group) \(marks)")
            fflush(stdout)
        }
        try write(outs, to: out)
        summarizeFollowups(outs, unreadable: badKeys, unresolvedKeys: unresolved)
    }

    static func summarizeFollowups(_ outs: [ConvOut], unreadable: Int, unresolvedKeys: Int) {
        let skipped = outs.filter { $0.skipped }
        let used = outs.filter { !$0.skipped }
        let turns = used.flatMap { c in c.turns.map { (c.group, $0) } }
        print("\n== follow-ups ==")
        print("conversations \(outs.count): turn 1 not answered right (skipped) \(skipped.count) (of which unreadable labels \(unreadable)); unresolved figure keys on any turn: \(unresolvedKeys); measured \(used.count), later turns \(turns.count)")
        print("right overall: \(pct(turns.filter { $0.1.right }.count, turns.count))")
        let yes = turns.filter { $0.1.follow == "yes" }, new = turns.filter { $0.1.follow == "new" }
        print("yes turns: \(pct(yes.filter { $0.1.right }.count, yes.count))   (by path: " + ["followUp", "confirm", "newQuestion", "none"].map { p in "\(p) \(yes.filter { $0.1.path == p }.count)" }.joined(separator: ", ") + ")")
        print("new turns (path newQuestion): \(pct(new.filter { $0.1.right }.count, new.count))   of those, answer their own label right: \(pct(new.filter { $0.1.ownRight }.count, new.filter { $0.1.right }.count))")
        for g in Set(turns.map { $0.0 }).sorted() {
            let t = turns.filter { $0.0 == g }
            print("  \(g): \(pct(t.filter { $0.1.right }.count, t.count))   \(followSplit(t.map { $0.1 }))")
        }
        print("split: \(followSplit(turns.map { $0.1 }))")
        let secs = turns.map { $0.1.seconds }
        print("chat turn time: median \(String(format: "%.2f", percentile(secs, 0.5))) s, p95 \(String(format: "%.2f", percentile(secs, 0.95))) s")
    }

    /// Turns that should build on the answer above: answered at once (follow-up path), and how many of those were right,
    /// asked first (confirm), or became a new question. Turns that are questions of their own: answered at once, given
    /// guesses, asked "Same question...?" first, or declined (can't answer, not matched, a fixed reply).
    static func followSplit(_ turns: [TurnOut]) -> String {
        let yes = turns.filter { $0.follow == "yes" }, new = turns.filter { $0.follow == "new" }
        let once = yes.filter { $0.path == "followUp" }
        var parts: [String] = []
        if !yes.isEmpty {
            parts.append("builds on above (\(yes.count)): at once \(once.count), right of at once \(pct(once.filter { $0.right }.count, once.count)), asked first \(yes.filter { $0.path == "confirm" }.count), became new \(yes.filter { $0.path == "newQuestion" || $0.path == "none" }.count)")
        }
        if !new.isEmpty {
            func n(_ f: (TurnOut) -> Bool) -> String { pct(new.filter(f).count, new.count) }
            parts.append("own question (\(new.count)): at once \(n { $0.turn == "answer" || $0.turn == "askBack" }), guesses \(n { $0.turn == "guesses" }), asked first \(n { $0.turn == "confirm" }), declined \(n { !["answer", "askBack", "guesses", "confirm"].contains($0.turn) })")
        }
        return parts.joined(separator: "; ")
    }

    // MARK: phrasing

    struct PhraseOut: Codable {
        var id: String
        var turn: String
        /// The model's line, only when run with `--lines` (it can echo the question).
        var raw: String?
        var words: Int
        var kept: Bool
        var why: String
        var seconds: Double
    }

    @MainActor
    static func runPhrasing(questions: [Question], insights: Insights, setup: KindModels.Setup, n: Int, lines: Bool, out: String?) async throws {
        let env = await environment(insights: insights, setup: setup)
        let phrasing = AppleChatPhrasing()
        let wanted: Set<String> = ["guesses", "askBack", "confirm", "cantAnswer", "notMatched"]
        let clock = ContinuousClock()
        var rows: [PhraseOut] = []
        for q in questions {
            if rows.count >= n { break }
            let nq = env.normalized(q.question)
            let (turn, _, _, _) = await env.chat.reply(to: .words(q.question, normalized: nq), state: ChatState())
            let t = name(turn)
            guard wanted.contains(t) else { continue }
            let message = turn.message
            // The model's own line, timed; the app keeps it only if it also arrives within the deadline.
            let t0 = clock.now
            let raw = await phrasing.line(turn: t, message: message, words: q.question)
            let secs = (clock.now - t0).seconds
            var why = raw == nil ? "noLine" : ChatLine.dropReason(raw!, message: message, words: q.question, names: env.nameSet) ?? ""
            if why.isEmpty, secs > ChatLine.deadline { why = "late" }
            rows.append(PhraseOut(id: q.id, turn: t, raw: lines ? raw : nil, words: raw.map { $0.split(whereSeparator: { $0.isWhitespace }).count } ?? 0, kept: why.isEmpty, why: why, seconds: secs))
            print("\(q.id) \(t) \(why.isEmpty ? "kept" : "dropped:" + why) \(String(format: "%.2f", secs)) s")
            fflush(stdout)
        }
        try write(rows, to: out)
        let kept = rows.filter { $0.kept }
        print("\n== friendly line: \(rows.count) turns ==")
        print("kept: \(pct(kept.count, rows.count))")
        for w in Set(rows.map { $0.why }).sorted() where !w.isEmpty { print("  dropped, \(w): \(rows.filter { $0.why == w }.count)") }
        for t in Set(rows.map { $0.turn }).sorted() {
            let r = rows.filter { $0.turn == t }
            print("  \(t): kept \(pct(r.filter { $0.kept }.count, r.count))")
        }
        let secs = rows.map { $0.seconds }
        print("time per line: median \(String(format: "%.2f", percentile(secs, 0.5))) s, p95 \(String(format: "%.2f", percentile(secs, 0.95))) s")
    }
}
