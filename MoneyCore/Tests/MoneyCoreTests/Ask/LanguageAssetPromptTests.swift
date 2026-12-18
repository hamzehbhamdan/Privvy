import Testing
@testable import MoneyCore

/// `LanguageAssetPrompt`: when Ask offers Apple's language file, and what the card and Settings say.
@Suite struct LanguageAssetPromptTests {
    typealias State = LanguageAssetPrompt.State

    @Test func theCardShowsOnlyWhileTheFileIsMissingAndTypingIsOn() {
        for state in [State.missing, .failed, .downloading] {
            #expect(LanguageAssetPrompt.showsCard(state: state, typingAvailable: true, dismissed: false))
            #expect(!LanguageAssetPrompt.showsCard(state: state, typingAvailable: false, dismissed: false))
        }
        for state in [State.ready, .notOffered, .checking] {
            #expect(!LanguageAssetPrompt.showsCard(state: state, typingAvailable: true, dismissed: false))
        }
    }

    @Test func notNowHidesTheCardButADownloadStillShowsItsProgress() {
        #expect(!LanguageAssetPrompt.showsCard(state: .missing, typingAvailable: true, dismissed: true))
        #expect(!LanguageAssetPrompt.showsCard(state: .failed, typingAvailable: true, dismissed: true))
        #expect(LanguageAssetPrompt.showsCard(state: .downloading, typingAvailable: true, dismissed: true))
    }

    @Test func settingsOffersTheDownloadWheneverTheFileIsMissing() {
        #expect(LanguageAssetPrompt.offersDownload(.missing))
        #expect(LanguageAssetPrompt.offersDownload(.failed))
        for state in [State.ready, .downloading, .notOffered, .checking] {
            #expect(!LanguageAssetPrompt.offersDownload(state))
        }
    }

    @Test func theWordsNameTheDeviceAndPromiseNothingTypedIsSent() {
        let body = LanguageAssetPrompt.cardBody(device: "iPhone")
        #expect(body.contains("this iPhone"))
        #expect(body.contains("Apple"))
        #expect(body.contains("Nothing you type is sent"))
        #expect(LanguageAssetPrompt.status(.ready, device: "Mac").contains("this Mac"))
        #expect(LanguageAssetPrompt.status(.missing, device: "Mac").contains("Not on this Mac yet"))
        for state in [State.checking, .ready, .missing, .downloading, .failed, .notOffered] {
            #expect(!LanguageAssetPrompt.status(state, device: "iPhone").isEmpty)
            #expect(!LanguageAssetPrompt.shortStatus(state).isEmpty)
        }
        #expect(LanguageAssetPrompt.shortStatus(.missing) == "Not downloaded")
    }
}
