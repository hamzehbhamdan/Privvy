import Testing
import Foundation
@testable import MoneyCore

@Suite struct MoneyFormatTests {
    let us = Locale(identifier: "en_US")

    @Test func formatsPlainAndNegative() {
        #expect(MoneyFormat.string(123_456, locale: us) == "$1,234.56")
        #expect(MoneyFormat.string(-1_200, locale: us) == "-$12.00")
        #expect(MoneyFormat.string(0, locale: us) == "$0.00")
        #expect(MoneyFormat.string(5, locale: us) == "$0.05")
    }

    @Test func signedAndWholeDollars() {
        #expect(MoneyFormat.string(500, signed: true, locale: us) == "+$5.00")
        #expect(MoneyFormat.string(-500, signed: true, locale: us) == "-$5.00")
        #expect(MoneyFormat.string(0, signed: true, locale: us) == "$0.00")
        #expect(MoneyFormat.string(123_456, showCents: false, locale: us) == "$1,235")
        #expect(MoneyFormat.string(-20, showCents: false, locale: us) == "$0")
    }

    @Test func handlesInt64Extremes() {
        #expect(MoneyFormat.string(Int64.min, locale: us).hasPrefix("-$"))
        #expect(MoneyFormat.string(Int64.max, locale: us).hasPrefix("$"))
    }

    @Test func compactForms() {
        #expect(MoneyFormat.compact(85_000, locale: us) == "$850")
        #expect(MoneyFormat.compact(123_456, locale: us) == "$1.2K")
        #expect(MoneyFormat.compact(200_000, locale: us) == "$2K")
        #expect(MoneyFormat.compact(1_200_000, locale: us) == "$12K")
        #expect(MoneyFormat.compact(99_960, locale: us) == "$1K")      // $999.60 rounds up across the boundary
        #expect(MoneyFormat.compact(-123_456, locale: us) == "-$1.2K")
        #expect(MoneyFormat.compact(250_000_000, locale: us) == "$2.5M")
        #expect(MoneyFormat.compact(0, locale: us) == "$0")
    }

    @Test func parsesUserInput() {
        #expect(MoneyFormat.parse("1,234.5") == 123_450)
        #expect(MoneyFormat.parse("$12") == 1_200)
        #expect(MoneyFormat.parse(" -3.99 ") == -399)
        #expect(MoneyFormat.parse("(12.00)") == -1_200)
        #expect(MoneyFormat.parse("$-5") == -500)
        #expect(MoneyFormat.parse(".5") == 50)
        #expect(MoneyFormat.parse("0.005") == 1)
        #expect(MoneyFormat.parse("1.994") == 199)
    }

    @Test func rejectsGarbage() {
        #expect(MoneyFormat.parse("") == nil)
        #expect(MoneyFormat.parse("abc") == nil)
        #expect(MoneyFormat.parse("1.2.3") == nil)
        #expect(MoneyFormat.parse("$") == nil)
        #expect(MoneyFormat.parse("12x") == nil)
        #expect(MoneyFormat.parse("99999999999999999999") == nil)
    }
}

@Suite struct MerchantNormalizerTests {
    @Test(arguments: [
        ("Starbucks #12345 Chicago IL", "starbucks"),
        ("SQ *Blue Bottle Coffee", "blue bottle coffee"),
        ("TST* Joes Tacos", "joes tacos"),
        ("PAYPAL *SPOTIFY", "spotify"),
        ("SP * Cool Shirts", "cool shirts"),
        ("McDonald's #4431", "mcdonalds"),
        ("AMZN Mktp US*2K4HD81", "amazon"),
        ("AMAZON.COM*AB12CD", "amazon"),
        ("Uber *Eats", "uber eats"),
        ("UBER   *TRIP 8005928996", "uber trip"),
        ("Disney+", "disney plus"),
        ("  Trader Joe's  #552  ", "trader joes"),
        ("TARGET 00012345", "target"),
        ("Whole Foods Market 10234 New York NY", "whole foods market"),
        ("Shell Oil 000123 Denver CO 80202", "shell oil"),
        ("7-ELEVEN 32145", "7 eleven"),
        ("Netflix.com", "netflix"),
        ("AT&T Bill Payment", "att bill payment"),
    ])
    func normalizes(raw: String, expected: String) {
        #expect(MerchantNormalizer.normalize(raw) == expected)
    }

    @Test func neverReturnsEmptyForNonEmptyInput() {
        #expect(!MerchantNormalizer.normalize("#1234").isEmpty)
        #expect(MerchantNormalizer.normalize("") == "")
    }

    @Test func ambiguousStateWordsAreKept() {
        #expect(MerchantNormalizer.normalize("Made in") == "made in")
        #expect(MerchantNormalizer.normalize("Joes Pizza Chicago IN") == "joes pizza")
    }

    @Test func prefersMerchantName() {
        let t = Fx.txn("a", DayKey(2026, 1, 1), 500, name: "SQ *BLUE BTL 8842 SF CA", merchant: "Blue Bottle Coffee")
        #expect(MerchantNormalizer.normalize(t) == "blue bottle coffee")
        let raw = Fx.txn("b", DayKey(2026, 1, 1), 500, name: "SQ *Blue Bottle #4 Chicago IL")
        #expect(MerchantNormalizer.normalize(raw) == "blue bottle")
    }

    @Test func idempotent() {
        for raw in ["Starbucks #12345 Chicago IL", "SQ *Blue Bottle", "Disney+"] {
            let once = MerchantNormalizer.normalize(raw)
            #expect(MerchantNormalizer.normalize(once) == once)
        }
    }
}
