import Testing
import Foundation
@testable import MoneyCore
#if canImport(AppKit)
import AppKit

@Suite struct TypoFixerTests {
    /// A word the system's spelling dictionary knows.
    @MainActor static func isWord(_ w: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0).location == NSNotFound
    }

    @MainActor @Test func normalizesAsTheGoldens() async throws {
        let qs = try await QuestionReadingTests.questions()
        let vocabulary = TypoFixer.vocabulary(qs), names = TypoFixer.names(qs)
        var checked = 0, differ: [String] = []
        for g in Golden.typed {
            let got = TypoFixer.normalized(g.question, vocabulary: vocabulary, names: names, isWord: Self.isWord)
            if got != g.normalized { differ.append("\(g.id): \(got) | \(g.normalized)") }
            checked += 1
        }
        #expect(differ.isEmpty, "\(differ.count) differ: \(differ)")
        #expect(checked == 228, "checked \(checked)")
    }

    @MainActor @Test func tapWordsAreAlreadyClean() async throws {
        let qs = try await QuestionReadingTests.questions()
        let vocabulary = TypoFixer.vocabulary(qs), names = TypoFixer.names(qs)
        var checked = 0, changed: [String] = []
        for g in Golden.tap {
            let got = TypoFixer.normalized(g.question, vocabulary: vocabulary, names: names, isWord: Self.isWord)
            if got != g.question { changed.append("\(g.key): \(got)") }
            checked += 1
        }
        #expect(changed.isEmpty, "\(changed.count) changed: \(changed)")
        #expect(checked == 214, "checked \(checked)")
    }
}
#endif
