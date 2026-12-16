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
}
