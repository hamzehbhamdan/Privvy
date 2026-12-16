import Testing
import Foundation
@testable import MoneyCore

/// A classifier that says every kind it's given, this sure, and records what it read.
final class ReadingClassifier: KindClassifier, @unchecked Sendable {
    let guesses: [KindGuess]
    private let lock = NSLock()
    private var _read: [String] = []
    init(_ guesses: [KindGuess]) { self.guesses = guesses }
    var read: [String] { lock.withLock { _read } }
    func kinds(of question: String) async -> [KindGuess] {
        lock.withLock { _read.append(question) }
        return guesses
    }
}

@Suite struct KindPlaceholdersTests {
    static func placeholders() async throws -> KindPlaceholders {
        KindPlaceholders(insights: try await AskWorld.insights())
    }

    @Test func namesBecomePlaceholders() async throws {
        let p = try await Self.placeholders()
        #expect(p.apply("how much did I spend at Fieldstone Foods in nov") == "how much did I spend at xstore in xmonth")
        #expect(p.apply("whats on my granite card") == "whats on my xcard")
        #expect(p.apply("Harbor Rewards vs Granite Card balance") == "xcard vs xcard balance")
        #expect(p.apply("what's in my Northpoint IRA") == "what's in my xinvest")
        #expect(p.apply("is Everyday Checking above $500?") == "is xaccount above xamount?")
        #expect(p.apply("which costs more, Tempo Mobile or Skyline Fiber") == "which costs more, xbill or xbill")
        #expect(p.apply("can I afford a 300 dollar jacket") == "can I afford a xamount jacket")
        #expect(p.apply("cash flow last 3 months") == "cash flow last xnum months")
    }

    @Test func everydayWordsStayWords() async throws {
        let p = try await Self.placeholders()
        // "may" and "mar" are words; "everyday" is a word; type words aren't names.
        #expect(p.apply("may I see my everyday spending") == "may I see my everyday spending")
        #expect(p.apply("what subscriptions and bills do I pay") == "what subscriptions and bills do I pay")
        #expect(p.apply("how much is in checking") == "how much is in checking")
    }

    @Test func placeholderClassifierReadsPlaceholders() async throws {
        let inner = ReadingClassifier([KindGuess(id: "spendOn", confidence: 0.9)])
        let c = PlaceholderClassifier(inner, placeholders: try await Self.placeholders())
        let g = await c.kinds(of: "spent at DashDine in march")
        #expect(g.first?.id == "spendOn")
        #expect(inner.read == ["spent at xstore in xmonth"])
    }

    @Test func averagedClassifierWeighsEachPart() async {
        let a = ReadingClassifier([KindGuess(id: "netWorth", confidence: 0.8), KindGuess(id: "balance", confidence: 0.2)])
        let b = ReadingClassifier([KindGuess(id: "balance", confidence: 0.6), KindGuess(id: "netWorth", confidence: 0.4)])
        let even = await AveragedClassifier([(a, 0.5), (b, 0.5)]).kinds(of: "q")
        #expect(even.map(\.id) == ["netWorth", "balance"])
        #expect(abs(even[0].confidence - 0.6) < 1e-9)
        let leaning = await AveragedClassifier([(a, 0.2), (b, 0.8)]).kinds(of: "q")
        #expect(leaning.first?.id == "balance")
        // A type only one part lists counts as 0 from the others.
        let c = ReadingClassifier([KindGuess(id: "none", confidence: 1)])
        let mixed = await AveragedClassifier([(a, 1), (c, 1)]).kinds(of: "q")
        #expect(abs((mixed.first { $0.id == "none" }?.confidence ?? 0) - 0.5) < 1e-9)
        #expect(await AveragedClassifier([]).kinds(of: "q").isEmpty)
    }

    @Test func charGramsArePiecesOfEachWord() {
        #expect(KindCharGrams.apply("spent") == "g9sp gspe gpen gent gnt9 g9spe gspen gpent gent9")
        // Placeholders stay whole; case and punctuation don't matter; a one-letter word has one piece.
        #expect(KindCharGrams.apply("At xstore, a TV!") == "g9at gat9 g9at9 xstore g9a9 g9tv gtv9 g9tv9")
        #expect(KindCharGrams.apply("what's") == "g9wh gwha ghat gat9 g9wha gwhat ghat9 g9s9")
        #expect(KindCharGrams.apply("  ?! ") == "")
    }

    @Test func charGramClassifierReadsPieces() async throws {
        let inner = ReadingClassifier([KindGuess(id: "spendOn", confidence: 0.9)])
        let c = PlaceholderClassifier(CharGramClassifier(inner), placeholders: try await Self.placeholders())
        _ = await c.kinds(of: "at DashDine")
        #expect(inner.read == ["g9at gat9 g9at9 xstore"])
    }

    @Test func geometricAverageMultipliesTheParts() async {
        let a = ReadingClassifier([KindGuess(id: "netWorth", confidence: 0.8), KindGuess(id: "balance", confidence: 0.2)])
        let b = ReadingClassifier([KindGuess(id: "balance", confidence: 0.6), KindGuess(id: "netWorth", confidence: 0.4)])
        let g = await AveragedClassifier([(a, 1), (b, 1)], geometric: true).kinds(of: "q")
        #expect(g.map(\.id) == ["netWorth", "balance"])
        let nw = (0.8 * 0.4).squareRoot(), bal = (0.2 * 0.6).squareRoot()
        #expect(abs(g[0].confidence - nw / (nw + bal)) < 1e-9)
        #expect(abs(g.map(\.confidence).reduce(0, +) - 1) < 1e-9)
        // A part that returns nothing (its model missing) is left out, not counted as sure of nothing.
        let empty = ReadingClassifier([])
        let alone = await AveragedClassifier([(a, 1), (empty, 1)], geometric: true).kinds(of: "q")
        #expect(abs(alone[0].confidence - 0.8) < 1e-9)
        // A type one part doesn't list counts as almost impossible from it.
        let c = ReadingClassifier([KindGuess(id: "none", confidence: 1)])
        let mixed = await AveragedClassifier([(a, 1), (c, 1)], geometric: true).kinds(of: "q")
        #expect(mixed.first?.id == "none")
        #expect(await AveragedClassifier([(empty, 1)], geometric: true).kinds(of: "q").isEmpty)
    }

    @Test func manifestPutsThePartsTogether() async throws {
        let json = """
        {"name": "test", "geometric": true, "cutoff": 0.8, "cutoffWithMissingPart": 0.92, "appleRescueFloor": 0.5,
         "parts": [{"file": "w.mlmodel", "reads": "words", "weight": 1},
                   {"file": "h.json", "reads": "plain", "weight": 1},
                   {"file": "c.mlmodel", "reads": "chars", "weight": 1, "sha256": "abc"}]}
        """
        let m = try JSONDecoder().decode(KindModelManifest.self, from: Data(json.utf8))
        #expect(m.parts.map(\.reads) == [.words, .plain, .chars])
        #expect(m.parts[2].sha256 == "abc")
        #expect(m.mode() == .classifierRescue(cutoff: 0.8, floor: 0.5))
        #expect(m.mode(appleRescue: false) == .classifierCutoff(0.8))
        let w = ReadingClassifier([KindGuess(id: "spendOn", confidence: 0.9), KindGuess(id: "spendTotal", confidence: 0.1)])
        let h = ReadingClassifier([KindGuess(id: "spendOn", confidence: 0.7), KindGuess(id: "spendTotal", confidence: 0.3)])
        let c = ReadingClassifier([KindGuess(id: "spendOn", confidence: 0.8), KindGuess(id: "spendTotal", confidence: 0.2)])
        let p = try await Self.placeholders()
        let all = try #require(m.classifier([w, h, c], placeholders: p))
        #expect(await all.kinds(of: "at DashDine").first?.id == "spendOn")
        #expect(w.read == ["at xstore"])
        #expect(h.read == ["at DashDine"])
        #expect(c.read == ["g9at gat9 g9at9 xstore"])
        // A part that didn't load is left out; none at all is no classifier.
        #expect(m.classifier([w, nil, nil], placeholders: p) != nil)
        #expect(m.classifier([nil, nil, nil], placeholders: p) == nil)
    }

    @Test func aMissingPartRaisesTheCutoff() async throws {
        let json = """
        {"name": "test", "geometric": true, "cutoff": 0.8, "cutoffWithMissingPart": 0.92,
         "parts": [{"file": "w.mlmodel", "reads": "plain", "weight": 1},
                   {"file": "h.json", "reads": "plain", "weight": 1}]}
        """
        var m = try JSONDecoder().decode(KindModelManifest.self, from: Data(json.utf8))
        let p = try await Self.placeholders()
        let w = ReadingClassifier([KindGuess(id: "spendOn", confidence: 0.9), KindGuess(id: "spendTotal", confidence: 0.1)])
        let both = try #require(m.classifier([w, w], placeholders: p))
        let sure = try #require(await both.kinds(of: "q").first)
        #expect(abs(sure.confidence - 0.9) < 1e-9)
        // The second part fails on this question (no guess): 0.9 is under 0.92, so it's scaled under 0.8.
        let failing = try #require(m.classifier([w, ReadingClassifier([])], placeholders: p))
        let first = try #require(await failing.kinds(of: "q").first)
        #expect(first.id == "spendOn")
        #expect(abs(first.confidence - 0.9 * 0.8 / 0.92) < 1e-9)
        // It didn't load at all: the same.
        let unloaded = try #require(m.classifier([w, nil], placeholders: p))
        #expect(await unloaded.kinds(of: "q").first == first)
        // Without a higher cutoff, nothing is scaled.
        m.cutoffWithMissingPart = nil
        let plain = try #require(m.classifier([w, ReadingClassifier([])], placeholders: p))
        #expect(abs((await plain.kinds(of: "q").first?.confidence ?? 0) - 0.9) < 1e-9)
    }
}
