import Foundation
import MoneyCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// What typed Ask does with the words, the way the measured eval does: `TypoFixer` reads typos and slang as words
/// the readers know, using the system's spelling dictionary and the person's own category and place words. Ask's
/// field, Siri and `finances ask` all ask here, so typed words are read and answered one way.
enum AskTyping {
    /// A word the system's spelling dictionary knows (UITextChecker on iPhone, NSSpellChecker on the Mac).
    @MainActor static func isWord(_ w: String) -> Bool {
        #if canImport(UIKit)
        let checker = UITextChecker()
        return checker.rangeOfMisspelledWord(in: w, range: NSRange(location: 0, length: (w as NSString).length),
                                             startingAt: 0, wrap: false, language: "en_US").location == NSNotFound
        #else
        return NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0).location == NSNotFound
        #endif
    }

    /// The question as code reads it.
    @MainActor static func normalized(_ question: String, _ qs: Questions) -> String {
        TypoFixer.normalized(TypoFixer.readable(question, fullNames: TypoFixer.fullNames(qs)), vocabulary: TypoFixer.vocabulary(qs),
                             names: TypoFixer.names(qs), isWord: isWord)
    }

    /// Typed words asked over `qs`, for Siri and `finances ask`: code reads them (`normalized`), the bundled type
    /// classifier (`KindModels`) picks which of the questions they ask and how sure it is, and code answers
    /// (`TypedAsk`) as the chat does: with Apple Intelligence, its two checks in the manifest's bands; without it, the
    /// manifest's cutoff. Either way the gate hides an answer that ignores a named store or category, and a hidden one
    /// is offered as "did you mean". These words aren't kept or logged; Ask's own conversations are (`AskChatStore`).
    @MainActor static func ask(_ text: String, _ qs: Questions) async -> TypedOutcome {
        let nq = normalized(text, qs)
        let setup = await KindModels.shared.current()
        return await KindModels.typedAsk(setup, qs, model: AppleQuestionModel(), apple: AIAvailability.isAvailable)
            .ask(text, normalized: nq)
    }

    /// Siri and `finances ask` ask typed words only when Ask would show its field (`typingAvailable`). Otherwise this
    /// is their reply, which says why: nothing on this device can read the question. Nil when they may ask. Checked
    /// before the questions are built, so a question that isn't asked costs nothing.
    @MainActor static func notAsked(_ app: AppModel) -> String? {
        guard !app.typingAvailable else { return nil }
        return TypedOutcome.needsAppleIntelligence(AIAvailability.unavailableReason).words
    }
}
