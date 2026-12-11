import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI settings picker")
struct CLISettingsPickerTests {
    private func settings(access: String = "read", unlockFor: String = "24h", lockAfter: String = "5m",
                          saveQuestions: Bool = true) -> CLISettings {
        CLISettings(access: access, unlockFor: unlockFor, lockAfter: lockAfter, saveQuestions: saveQuestions)
    }

    @Test func labelsAndChoices() {
        let p = CLISettingsPicker(settings())
        #expect(CLISettingsPicker.Row.allCases.map { p.label($0) }
            == ["Access", "CLI unlock lasts", "Lock Finances after", "Save CLI questions"])
        #expect(p.choices(.access) == ["read", "off"])
        #expect(CLISettingsPicker(settings(access: "off")).choices(.access) == ["off"])
        #expect(p.choices(.unlockFor) == ["5m", "1h", "8h", "24h", "7d", "14d", "off"])
        #expect(p.choices(.lockAfter) == ["1m", "5m", "15m", "30m", "1h"])
        #expect(p.choices(.saveQuestions) == ["on", "off"])
    }

    @Test func valuesInWords() {
        let p = CLISettingsPicker(settings())
        #expect(p.value(.access) == "Read only")
        #expect(p.value(.unlockFor) == "24 hours")
        #expect(p.value(.lockAfter) == "5 minutes")
        #expect(p.value(.saveQuestions) == "On")
        let off = CLISettingsPicker(settings(access: "off", unlockFor: "off", saveQuestions: false))
        #expect(off.value(.access) == "Off")
        #expect(off.value(.unlockFor) == "Off")
        #expect(off.value(.saveQuestions) == "Off")
    }

    @Test func rowsMoveAndClamp() {
        var p = CLISettingsPicker(settings())
        #expect(p.row == .access)
        #expect(p.handle(.up) == .none)
        #expect(p.handle(.down) == .moved)
        #expect(p.row == .unlockFor)
        #expect(p.handle(.down) == .moved)
        #expect(p.handle(.down) == .moved)
        #expect(p.row == .saveQuestions)
        #expect(p.handle(.down) == .none)
        #expect(p.handle(.up) == .moved)
        #expect(p.row == .lockAfter)
    }

    @Test func startRow() {
        #expect(CLISettingsPicker(settings(), row: .lockAfter).row == .lockAfter)
    }

    @Test func valuesChangeAndClamp() {
        var p = CLISettingsPicker(settings())
        _ = p.handle(.down)
        #expect(p.handle(.right) == .moved)
        #expect(p.value(.unlockFor) == "7 days")
        #expect(p.handle(.right) == .moved)
        #expect(p.handle(.right) == .moved)
        #expect(p.value(.unlockFor) == "Off")
        #expect(p.handle(.right) == .none)
        #expect(p.handle(.left) == .moved)
        #expect(p.value(.unlockFor) == "14 days")
        var q = CLISettingsPicker(settings(unlockFor: "5m"))
        _ = q.handle(.down)
        #expect(q.handle(.left) == .none)
    }

    @Test func accessOnlyLowers() {
        var p = CLISettingsPicker(settings())
        #expect(p.handle(.left) == .none)
        #expect(p.handle(.right) == .moved)
        #expect(p.value(.access) == "Off")
        #expect(p.handle(.enter) == .save(key: "cli.access", value: "off"))
        var off = CLISettingsPicker(settings(access: "off"))
        #expect(off.handle(.right) == .none)
        #expect(off.handle(.enter) == .none)
    }

    @Test func enterSavesOnlyAChangedRow() {
        var p = CLISettingsPicker(settings())
        _ = p.handle(.down)
        #expect(p.handle(.enter) == .none)
        _ = p.handle(.right)
        #expect(p.handle(.enter) == .save(key: "cli.unlock-for", value: "7d"))
        _ = p.handle(.left)
        #expect(p.handle(.enter) == .none)

        var l = CLISettingsPicker(settings(), row: .lockAfter)
        _ = l.handle(.left)
        #expect(l.handle(.enter) == .save(key: "app.lock-after", value: "1m"))

        var s = CLISettingsPicker(settings(), row: .saveQuestions)
        _ = s.handle(.right)
        #expect(s.handle(.enter) == .save(key: "cli.save-questions", value: "off"))
    }

    @Test func pendingChoiceStaysWhenMovingAway() {
        var p = CLISettingsPicker(settings())
        _ = p.handle(.down)
        _ = p.handle(.right)
        _ = p.handle(.down)
        _ = p.handle(.up)
        #expect(p.value(.unlockFor) == "7 days")
        #expect(p.handle(.enter) == .save(key: "cli.unlock-for", value: "7d"))
    }

    @Test func escapeCloses() {
        var p = CLISettingsPicker(settings())
        _ = p.handle(.right)
        #expect(p.handle(.escape) == .close)
    }

    @Test func otherKeysDoNothing() {
        var p = CLISettingsPicker(settings())
        for key in [CLIKey.char("x"), .tab, .backspace, .home, .paste("a"), .ctrl("c")] {
            #expect(p.handle(key) == .none)
        }
        #expect(p == CLISettingsPicker(settings()))
    }

    @Test func unknownIncomingValueIsShownAndNeverSaved() {
        var p = CLISettingsPicker(settings(lockAfter: "2h"), row: .lockAfter)
        #expect(p.value(.lockAfter) == "2h")
        #expect(p.handle(.enter) == .none)
        #expect(p.handle(.right) == .moved)
        #expect(p.value(.lockAfter) == "5 minutes")
        #expect(p.handle(.enter) == .save(key: "app.lock-after", value: "5m"))
    }
}
