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

    /// Lists show money in with a plus and money out without a sign, from the Plaid sign.
    @Test func transactionAmountAsListsShowIt() {
        let us = Locale(identifier: "en_US")
        #expect(MoneyFormat.transaction(-290_000, locale: us) == "+$2,900.00")
        #expect(MoneyFormat.transaction(1_250, locale: us) == "$12.50")
        #expect(MoneyFormat.transaction(0, locale: us) == "$0.00")
    }

    @Test func parsesUserInput() {
        #expect(Cents(dollars: "1,234.5") == 123_450)
        #expect(Cents(dollars: "$12") == 1_200)
        #expect(Cents(dollars: " -3.99 ") == -399)
        #expect(Cents(dollars: "(12.00)") == -1_200)
        #expect(Cents(dollars: "$-5") == -500)
        #expect(Cents(dollars: ".5") == 50)
        #expect(Cents(dollars: "0.005") == 1)
        #expect(Cents(dollars: "1.994") == 199)
    }

    @Test func rejectsGarbage() {
        #expect(Cents(dollars: "") == nil)
        #expect(Cents(dollars: "abc") == nil)
        #expect(Cents(dollars: "1.2.3") == nil)
        #expect(Cents(dollars: "$") == nil)
        #expect(Cents(dollars: "12x") == nil)
        #expect(Cents(dollars: "99999999999999999999") == nil)
    }

    /// A keypad that writes a decimal comma: a comma before the last one or two digits, with no point, is the decimal.
    @Test func readsADecimalComma() {
        #expect(Cents(dollars: "12,50") == 1_250)
        #expect(Cents(dollars: "12,5") == 1_250)
        #expect(Cents(dollars: "1,234,56") == 123_456)
        #expect(Cents(dollars: "1,000") == 100_000)
        #expect(Cents(dollars: "1,000.50") == 100_050)
        #expect(Cents(dollars: "1,") == 100)
    }

    /// A field prefilled with an amount to edit (a manual asset's value, a rule's range, the plan's savings goal) reads
    /// back as the same cents on any device: no symbol, grouping or locale, and the cents kept.
    @Test func aPrefilledAmountReadsBackTheSame() {
        #expect(MoneyFormat.typed(123_450) == "1234.50")
        #expect(MoneyFormat.typed(120_000) == "1200")
        #expect(MoneyFormat.typed(-307) == "-3.07")
        #expect(MoneyFormat.typed(5) == "0.05")
        for cents: Cents in [0, 5, 50, 99, 100, 15_050, 123_450, 100_000_000, 999_999_999_999_99, -307, -100] {
            #expect(Cents(dollars: MoneyFormat.typed(cents)) == cents, "\(cents)")
        }
        // What the manual-asset prefill did before: a decimal-comma locale's currency text isn't read back as the value.
        let french = MoneyFormat.string(123_450, locale: Locale(identifier: "fr_CA"))
            .replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
        #expect(Cents(dollars: french) != 123_450)
    }

    /// An amount that could be read two ways is not an amount (the field shows it as invalid), never a wrong number:
    /// a comma after the point, or commas that don't group thousands. The other readings stay as they were.
    @Test func refusesAnAmountThatReadsTwoWays() {
        let cases: [(String, Cents?)] = [
            ("1.000,50", nil), ("1,2,3", nil), (",500", nil), ("1.5,0", nil), ("12,34,567", nil), ("1,0000", nil),
            ("1,000", 100_000), ("1,00", 100), ("1,5", 150), ("1,000,00", 100_000), ("-1,000", -100_000),
            ("$1,000.5", 100_050), (" 12 ", 1_200), ("(-5)", 500), ("1,234,567.89", 123_456_789), (",50", 50),
        ]
        for (text, cents) in cases { #expect(Cents(dollars: text) == cents, "\(text)") }
    }

    /// Amounts that get added up are not negative and under $100 million.
    @Test func summedAmountsHaveALimit() {
        #expect(Cents(summedDollars: "99,999,999.99") == 9_999_999_999)
        #expect(Cents(summedDollars: "100,000,000") == nil)
        #expect(Cents(summedDollars: "-1") == nil)
        #expect(Cents(summedDollars: "0") == 0)
    }

    /// Every place that reads typed dollars reads them as `Cents(dollars:)`: `finances tx --min`, the rule editor's
    /// From and To, search and the budget builder (`Cents(summedDollars:)`), and Ask's tools. An entry point that
    /// takes no negative amount refuses one rather than reading it another way.
    @Test func typedDollarsReadTheSameEverywhere() throws {
        let cases: [(String, Cents?)] = [("1,000", 100_000), ("1000.5", 100_050), ("$12", 1_200), ("-3", -300),
                                         ("1.999", 200), ("", nil), ("junk", nil), ("12,50", 1_250), (" 7 ", 700),
                                         ("1.000,50", nil), ("1,2,3", nil)]
        let cats = Category.seed
        for (text, cents) in cases {
            let notNegative = cents.flatMap { $0 >= 0 ? $0 : nil }
            #expect(Cents(dollars: text) == cents, "reader \(text)")
            #expect((try? CLIArgumentParser.parse(["tx", "--min", text]))?.args.minCents == cents, "CLI \(text)")
            #expect((try? CLIArgumentParser.parse(["tx", "--max", text]))?.args.maxCents == cents, "CLI \(text)")
            let from = RuleValidator.make(kind: .amountRange, value: "", minText: text, maxText: "",
                                          categoryID: .household, categories: cats)
            #expect(from?.matchValue == notNegative.map { "\($0)...100000000" }, "rule from \(text)")
            let to = RuleValidator.make(kind: .amountRange, value: "", minText: "", maxText: text,
                                        categoryID: .household, categories: cats)
            #expect(to?.matchValue == notNegative.map { "0...\($0)" }, "rule to \(text)")
            #expect(Cents(summedDollars: text) == notNegative, "budget \(text)")
            #expect(QueryParser.cents(text) == notNegative, "search \(text)")
            #expect(AskTool.Arguments(json: ["minDollars": .string(text)]).dollars("minDollars") == cents, "Ask \(text)")
        }
        #expect(AskTool.Arguments(json: ["minDollars": .number(1000.5)]).dollars("minDollars") == 100_050)
        // A rule field that isn't an amount makes no rule; it isn't read as "no limit".
        #expect(RuleValidator.make(kind: .amountRange, value: "", minText: "10", maxText: "1,0x0",
                                   categoryID: .household, categories: cats) == nil)
        // Another kind of rule ignores what the amount fields hold.
        #expect(RuleValidator.make(kind: .merchantContains, value: "uber", minText: "junk", maxText: "",
                                   categoryID: .dining, categories: cats)?.matchValue == "uber")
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
