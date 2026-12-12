import Foundation
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncExtrasCodecTests {
    typealias Codec = DeviceSyncExtrasCodec

    /// A fractional time and fractional column positions, to prove nothing is rounded on the way.
    let created = Date(timeIntervalSinceReferenceDate: 786_000_000.123_456)

    func uuid(_ suffix: String) -> UUID { UUID(uuidString: "00000000-0000-4000-8000-0000000000\(suffix)")! }

    func sample() -> Codec.Values {
        Codec.Values(
            settings: Codec.SharedSettings(backfillPrices: true, compareSP500: false, monthsBack: 3),
            dismissed: ["coffee shop", "test bakery"],
            placeLists: ["coffee": Codec.PlaceList(title: "Coffee", decisions: ["corner bean": true, "test market": false]),
                         "gas": Codec.PlaceList(title: "Gas", decisions: [:])],
            templates: [
                StatementTemplate(id: uuid("01"), name: "Test Bank Checking", kind: .pdf, markers: ["test bank", "date"],
                                  dateFormat: "MM/dd/yyyy", amountStyle: .minusIsOut,
                                  pdf: .init(date: ColumnBand(minX: 0.1, maxX: 0.25), description: ColumnBand(minX: 0.3, maxX: 0.613),
                                             amount: ColumnBand(minX: 0.7, maxX: 0.95), skipPhrases: ["balance forward"]),
                                  accountID: "imported:abc", createdAt: created),
                StatementTemplate(id: uuid("02"), name: "Test Card", kind: .csv, markers: ["test card"], dateFormat: "dd MMM yy",
                                  amountStyle: .separateColumns,
                                  csv: .init(headers: ["date", "details", "out", "in"], date: 0, description: [1], paidOut: 2, paidIn: 3),
                                  createdAt: created.addingTimeInterval(0.5)),
            ],
            layouts: [ValueLayout(id: uuid("03"), name: "Test Retirement", markers: ["test plan"], closingKey: "ending balance",
                                  openingKey: "beginning balance", accountID: nil, createdAt: created)])
    }

    @Test func extrasRoundTripExactly() throws {
        let extras = Codec.encode(sample())
        // What `apply` hands the stores, collected again, gives the same bytes, so no stamp moves on its own and
        // nothing ping-pongs between the devices.
        let applied = Codec.decode(extras)
        #expect(applied == sample())
        #expect(Codec.encode(applied) == extras)

        // Every key is one the merge lets travel, in the formats the design names.
        #expect(extras.keys.allSatisfy(EditKeys.isAllowedExtra))
        #expect(extras["setting/investments.backfillPrices"] == Data("true".utf8))
        #expect(extras["setting/investments.compareSP500"] == Data("false".utf8))
        #expect(extras["setting/compare.monthsBack"] == Data("3".utf8))
        #expect(extras["dismissed/coffee shop"] == Data("true".utf8))
        #expect(extras["dismissed/test bakery"] == Data("true".utf8))
        #expect(extras["placelist/coffee"] != nil && extras["placelist/gas"] != nil)
        #expect(extras["importformat/template/\(uuid("01").uuidString)"] != nil)
        #expect(extras["importformat/layout/\(uuid("03").uuidString)"] != nil)
        #expect(extras.count == 10)

        // The same values in any order give the same bytes.
        var shuffled = sample()
        shuffled.templates.reverse()
        #expect(Codec.encode(shuffled) == extras)
    }

    @Test func dismissedSuggestionsTravelOneByOne() {
        // Each dismissed suggestion is its own key, so one dismissed on each device keeps both.
        var phone = Codec.Values()
        phone.dismissed = ["coffee shop"]
        var mac = Codec.Values()
        mac.dismissed = ["test bakery"]
        let both = Codec.encode(phone).merging(Codec.encode(mac)) { a, _ in a }
        #expect(Codec.decode(both).dismissed == ["coffee shop", "test bakery"])
    }

    /// The shared settings' keys are the app's UserDefaults keys and never change (a renamed one loses the choice and
    /// stops syncing). Every setting the codec sends or reads is one of them, each under its own extra.
    @Test func sharedSettingsSyncUnderTheKeysTheAppReads() {
        #expect(SyncedSetting.allCases.map(\.rawValue)
                    == ["investments.backfillPrices", "investments.compareSP500", "compare.monthsBack"])
        let all = Codec.Values(settings: Codec.SharedSettings(backfillPrices: false, compareSP500: true, monthsBack: 4))
        let sent = Codec.encode(all)
        let sentSettings = sent.keys.filter { $0.hasPrefix("setting/") }.map { String($0.dropFirst("setting/".count)) }
        #expect(Set(sentSettings) == Set(SyncedSetting.allCases.map(\.rawValue)))
        #expect(Set(sent.keys) == Set(SyncedSetting.allCases.map(\.extraKey)))
        #expect(Codec.decode(sent).settings == all.settings)
    }

    @Test func settingsNeverChangedAreNotSent() {
        // A setting still at its default isn't sent, so it never overrides a choice made on the other device.
        #expect(Codec.encode(Codec.Values()).isEmpty)
        var some = Codec.Values()
        some.settings.monthsBack = 0
        #expect(Codec.encode(some) == ["setting/compare.monthsBack": Data("0".utf8)])
    }

    @Test func extrasReadOnlyWhatTheyRecognise() {
        // Unknown and lookalike keys, wrongly typed values and broken JSON are left out, never guessed at.
        let extras: [String: Data] = [
            "setting/compare.monthsBackX": Data("2".utf8),
            "setting/compare.monthsBack": Data("\"two\"".utf8),
            "setting/investments.compareSP500": Data("1".utf8),
            "setting/ask.keepHistory": Data("true".utf8),
            "placelist/coffee": Data("{".utf8),
            "importformat/template/not-a-uuid": Data("{}".utf8),
            "dismissed/": Data("true".utf8),
        ]
        #expect(Codec.decode(extras) == Codec.Values())
    }

    @Test func aPlaceListTitleIsKeptAsTheListStoresIt() {
        // The matcher trims titles and uses the phrase for an empty one; the codec does the same, so what it hands
        // over comes back unchanged.
        var v = Codec.Values()
        v.placeLists = ["coffee": Codec.PlaceList(title: "  Coffee ", decisions: ["corner bean": true]),
                        "tea": Codec.PlaceList(title: "   ", decisions: [:])]
        let decoded = Codec.decode(Codec.encode(v))
        #expect(decoded.placeLists["coffee"]?.title == "Coffee")
        #expect(decoded.placeLists["tea"]?.title == "tea")
        #expect(Codec.encode(decoded) == Codec.encode(v))
    }
}
