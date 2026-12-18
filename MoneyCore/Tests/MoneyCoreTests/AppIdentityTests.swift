import Foundation
import Testing
@testable import MoneyCore

/// The Apple identifiers come from the build (Config/*.xcconfig, through each product's Info.plist), never from a
/// literal in the repo, and every name the code opens is built from the same two values the entitlements use.
@Suite struct AppIdentityTests {
    static let someone = AppIdentity(baseID: "org.someone.money", teamID: "QWERTY1234")

    /// The repo's root, from this file's place in it.
    static var root: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }

    static func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] ?? [:]
    }

    @Test func namesComeFromTheTwoValues() {
        let id = Self.someone
        #expect(id.phoneAppGroup == "group.org.someone.money")
        #expect(id.macAppGroup == "QWERTY1234.org.someone.money")
        #expect(id.iCloudContainer == "iCloud.org.someone.money")
        #expect(id.macAppID == "org.someone.money.mac")
        #expect(id.cliID == "org.someone.money.cli")
        #expect(id.cliAppGroup == "QWERTY1234.org.someone.money.cli")
        #expect(id.named("devicesync") == "org.someone.money.devicesync")
    }

    @Test func readsTheInfoPlistKeys() {
        let info = [AppIdentity.baseIDKey: "org.someone.money", AppIdentity.teamIDKey: "QWERTY1234"]
        #expect(AppIdentity(infoDictionary: info) == Self.someone)
    }

    /// A missing key, an empty one or one the build didn't fill in is no identity, never a guess.
    @Test func refusesMissingOrUnexpandedKeys() {
        let base = AppIdentity.baseIDKey, team = AppIdentity.teamIDKey
        #expect(AppIdentity(infoDictionary: nil) == nil)
        #expect(AppIdentity(infoDictionary: [:]) == nil)
        #expect(AppIdentity(infoDictionary: [base: "org.someone.money"]) == nil)
        #expect(AppIdentity(infoDictionary: [team: "QWERTY1234"]) == nil)
        #expect(AppIdentity(infoDictionary: [base: "", team: "QWERTY1234"]) == nil)
        #expect(AppIdentity(infoDictionary: [base: "org.someone.money", team: ""]) == nil)
        #expect(AppIdentity(infoDictionary: [base: "$(APP_BASE_ID)", team: "QWERTY1234"]) == nil)
        #expect(AppIdentity(infoDictionary: [base: "org.someone.money", team: "$(DEVELOPMENT_TEAM)"]) == nil)
    }

    /// A test runner has no Info.plist keys, so it runs on the placeholders.
    @Test func testsRunOnThePlaceholder() {
        #expect(AppIdentity.main == AppIdentity.placeholder)
        #expect(AppIdentity.placeholder == AppIdentity(baseID: "com.example.money", teamID: "ABCDE12345"))
    }

    /// The placeholder is what Config/Shared.xcconfig gives a build with no Config/Local.xcconfig.
    @Test func placeholderMatchesSharedConfig() throws {
        let text = try String(contentsOf: Self.root.appendingPathComponent("Config/Shared.xcconfig"), encoding: .utf8)
        func value(_ name: String) -> String? {
            text.split(separator: "\n").lazy.compactMap { line -> String? in
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                return parts.count == 2 && parts[0] == name ? parts[1] : nil
            }.first
        }
        #expect(value("BUNDLE_ID_PREFIX").map { "\($0).money" } == AppIdentity.placeholder.baseID)
        #expect(value("APP_BASE_ID") == "$(BUNDLE_ID_PREFIX).money")
        #expect(value("DEVELOPMENT_TEAM") == AppIdentity.placeholder.teamID)
        #expect(text.hasSuffix("#include? \"Local.xcconfig\"\n"), "Local.xcconfig must come last, so its values win")
    }

    /// Every product carries both keys, filled from the build settings.
    @Test func everyProductCarriesTheKeys() throws {
        for path in ["Money/Resources/Info.plist", "MoneyMac/Resources/Info.plist", "MoneyWidgets/Info.plist",
                     "MoneyMac/Widgets/Info.plist", "FinancesCLI/Info.plist"] {
            let info = try Self.plist(path)
            #expect(info[AppIdentity.baseIDKey] as? String == "$(APP_BASE_ID)", "\(path)")
            #expect(info[AppIdentity.teamIDKey] as? String == "$(DEVELOPMENT_TEAM)", "\(path)")
        }
    }

    /// Every identifier an entitlements file claims is built from the build settings, none written out.
    @Test func entitlementsNameNothingLiterally() throws {
        let files = ["Money/Resources/Money.entitlements", "MoneyMac/Resources/Finances.entitlements",
                     "MoneyWidgets/MoneyWidgets.entitlements", "MoneyMac/Widgets/FinancesWidgets.entitlements",
                     "FinancesCLI/FinancesCLI.entitlements"]
        let idKeys = ["com.apple.developer.icloud-container-identifiers", "com.apple.security.application-groups",
                      "keychain-access-groups"]
        var checked = 0
        for path in files {
            let ents = try Self.plist(path)
            for key in idKeys {
                for value in ents[key] as? [String] ?? [] {
                    checked += 1
                    #expect(value.contains("$(APP_BASE_ID)") || value.contains("$(PRODUCT_BUNDLE_IDENTIFIER)"),
                            "\(path): \(key) names \(value)")
                }
            }
        }
        #expect(checked == 9)
    }

    /// No source writes an identifier out: code from before Config/ existed would bring one prefix back for everyone.
    /// Apple's names, other apps' bundle IDs and the placeholder itself are fine.
    @Test func sourcesNameNoIdentifierLiterally() throws {
        let allowed = ["com.apple.", "com.electron.ollama"]
        var found: [String] = [], scanned = 0
        for folder in ["Money", "MoneyMac", "MoneyWidgets", "FinancesCLI", "MoneyCore/Sources"] {
            let files = FileManager.default.enumerator(at: Self.root.appendingPathComponent(folder),
                                                       includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for file in files {
                scanned += 1
                let text = try String(contentsOf: file, encoding: .utf8)
                for m in text.matches(of: /"((?:com|group|iCloud)\.[A-Za-z0-9.-]+)/)
                where !allowed.contains(where: { m.output.1.hasPrefix($0) }) {
                    found.append("\(file.lastPathComponent): \(m.output.1)")
                }
            }
        }
        #expect(scanned > 100, "only \(scanned) files were read")
        #expect(found == ["AppIdentity.swift: \(AppIdentity.placeholder.baseID)"], "\(found)")
    }

    @Test func localConfigIsIgnored() throws {
        let ignore = try String(contentsOf: Self.root.appendingPathComponent(".gitignore"), encoding: .utf8)
        #expect(ignore.split(separator: "\n").contains("Config/Local*"))
    }
}
