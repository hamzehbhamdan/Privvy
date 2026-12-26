import Foundation
import Testing
@testable import MoneyCore

@Suite("Plaid DTO decoding and mapping")
struct PlaidDecodingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PlaidCoding.makeDecoder().decode(T.self, from: Data(json.utf8))
    }

    private let syncJSON = """
    {
      "added": [
        {"transaction_id": "t1", "account_id": "a1", "amount": 19.99, "iso_currency_code": "USD",
         "date": "2026-03-01", "authorized_date": "2026-02-28", "name": "CORNER BEAN #12", "merchant_name": "Corner Bean",
         "pending": false, "pending_transaction_id": "p1",
         "personal_finance_category": {"primary": "FOOD_AND_DRINK", "detailed": "FOOD_AND_DRINK_COFFEE", "confidence_level": "HIGH"}},
        {"transaction_id": "t2", "account_id": "a1", "amount": -1234.5, "date": "2026-03-02", "name": "Payroll",
         "pending": true, "merchant_name": null, "personal_finance_category": null},
        {"transaction_id": "t3", "account_id": "a1", "amount": 0.07, "date": "2026-03-03", "name": "Tiny", "pending": false},
        {"transaction_id": "t4", "account_id": "a1", "amount": 0.30000000000000004, "date": "2026-03-03", "name": "Float noise", "pending": false}
      ],
      "modified": [], "removed": [{"transaction_id": "gone"}],
      "next_cursor": "abc", "has_more": true, "transactions_update_status": "INITIAL_UPDATE_COMPLETE", "request_id": "r"
    }
    """

    @Test func syncResponseDecodesAndConvertsToExactCents() throws {
        let response = try decode(TransactionsSyncResponse.self, syncJSON)
        #expect(response.added.count == 4)
        #expect(response.removed.map(\.transactionId) == ["gone"])
        #expect(response.nextCursor == "abc")
        #expect(response.hasMore)
        #expect(!response.isHistoricalUpdateComplete)

        let mapped = response.added.compactMap { $0.toDomain() }
        #expect(mapped.map(\.amountCents) == [1999, -123_450, 7, 30])
        #expect(mapped[0].day == DayKey(2026, 3, 1))
        #expect(mapped[0].authorizedDay == DayKey(2026, 2, 28))
        #expect(mapped[0].merchantName == "Corner Bean")
        #expect(mapped[0].pfcPrimary == "FOOD_AND_DRINK")
        #expect(mapped[0].pfcDetailed == "FOOD_AND_DRINK_COFFEE")
        #expect(mapped[0].pendingTransactionID == "p1")
        #expect(mapped[1].pending)
        #expect(mapped[1].pfcPrimary == nil)
    }

    @Test func centsRoundHalfEvenAndNeverDrift() {
        #expect(PlaidMoney.cents(Decimal(string: "0.125")!) == 12)   // half-even
        #expect(PlaidMoney.cents(Decimal(string: "0.135")!) == 14)
        #expect(PlaidMoney.cents(Decimal(string: "12.345")!) == 1234)
        #expect(PlaidMoney.cents(Decimal(string: "-12.355")!) == -1236)
        #expect(PlaidMoney.cents(Decimal(string: "123456789012.34")!) == 12_345_678_901_234)
        #expect(PlaidMoney.cents(Decimal(string: "0.1")! + Decimal(string: "0.2")!) == 30)
        #expect(PlaidMoney.dollars(cents: 1999) == Decimal(string: "19.99")!)
    }

    @Test func bankAndCreditAccountsKeepPlaidBalanceSemantics() throws {
        let json = """
        {"accounts": [
          {"account_id": "chk", "balances": {"available": 100.1, "current": 110.25, "limit": null, "iso_currency_code": "USD"},
           "mask": "0000", "name": "Checking", "official_name": "Lakeshore Checking", "subtype": "checking", "type": "depository"},
          {"account_id": "cc", "balances": {"available": 7500, "current": 2500.5, "limit": 10000, "iso_currency_code": "USD"},
           "mask": "1111", "name": "Card", "official_name": null, "subtype": "credit card", "type": "credit"},
          {"account_id": "b", "balances": {"available": null, "current": 5000, "limit": null, "unofficial_currency_code": "XYZ"},
           "name": "Brokerage", "type": "brokerage"}
        ]}
        """
        let accounts = try decode(AccountsGetResponse.self, json).accounts.map { $0.toDomain(itemID: "item") }
        #expect(accounts[0].kind == .depository)
        #expect(accounts[0].currentCents == 11_025)
        #expect(accounts[0].availableCents == 10_010)
        #expect(accounts[0].netWorthCents == 11_025)
        #expect(accounts[1].kind == .credit)
        #expect(accounts[1].currentCents == 250_050)
        #expect(accounts[1].limitCents == 1_000_000)
        #expect(accounts[1].netWorthCents == -250_050)
        #expect(accounts[2].kind == .investment)
        #expect(accounts[2].currency == "XYZ")
        #expect(accounts[2].itemID == "item")
    }

    @Test func transactionSignIsKeptAsPlaidGivesIt() throws {
        let bankOut = PlaidTransaction(transactionId: "o", accountId: "chk", amount: 25, date: "2026-03-01", name: "x", pending: false)
        let bankIn = PlaidTransaction(transactionId: "i", accountId: "chk", amount: -3125.4, date: "2026-03-01", name: "x", pending: false)
        let cardCharge = PlaidTransaction(transactionId: "c", accountId: "cc", amount: 40, date: "2026-03-01", name: "x", pending: false)
        let cardPayment = PlaidTransaction(transactionId: "p", accountId: "cc", amount: -40, date: "2026-03-01", name: "x", pending: false)
        #expect(bankOut.toDomain()?.amountCents == 2500)
        #expect(bankIn.toDomain()?.amountCents == -312_540)
        #expect(cardCharge.toDomain()?.amountCents == 4000)
        #expect(cardPayment.toDomain()?.amountCents == -4000)
    }

    @Test func recurringStreamsMap() throws {
        let json = """
        {"inflow_streams": [{"stream_id": "s_in", "account_id": "chk", "merchant_name": "Brightwell Labs", "description": "PAYROLL",
           "frequency": "SEMI_MONTHLY", "average_amount": {"amount": -3125.4}, "last_amount": {"amount": -3125.4},
           "last_date": "2026-03-13", "predicted_next_date": "2026-03-31", "is_active": true, "status": "MATURE",
           "personal_finance_category": {"primary": "INCOME", "detailed": "INCOME_WAGES"}}],
         "outflow_streams": [{"stream_id": "s_out", "account_id": "cc", "merchant_name": null, "description": "STREAMFLIX",
           "frequency": "MONTHLY", "average_amount": {"amount": 15.49}, "last_amount": {"amount": 17.99},
           "last_date": "2026-03-05", "predicted_next_date": "2026-04-05", "is_active": true, "status": "MATURE",
           "personal_finance_category": {"primary": "ENTERTAINMENT", "detailed": "ENTERTAINMENT_TV_AND_MOVIES"}},
          {"stream_id": "s_old", "account_id": "cc", "description": "OLD", "frequency": "ANNUALLY", "is_active": false,
           "status": "TOMBSTONED", "last_date": "2025-01-01", "average_amount": {"amount": 99}}]}
        """
        let streams = try decode(RecurringGetResponse.self, json).toDomain()
        #expect(streams.count == 3)
        let out = streams[0], old = streams[1], inflow = streams[2]
        #expect(out.direction == .outflow && out.cadence == .monthly && out.typicalCents == 1549)
        #expect(out.merchant == "STREAMFLIX" && out.isSubscription && out.amountVaries)
        #expect(out.nextDay == DayKey(2026, 4, 5))
        #expect(old.cadence == .yearly && !old.isActive)
        #expect(inflow.direction == .inflow && inflow.cadence == .semimonthly && inflow.typicalCents == 312_540)
        #expect(!inflow.isSubscription)
        #expect(Cadence(plaidFrequency: "WEEKLY") == .weekly)
        #expect(Cadence(plaidFrequency: "BIWEEKLY") == .biweekly)
        #expect(Cadence(plaidFrequency: "nonsense") == .unknown)
    }

    @Test func liabilitiesMap() throws {
        let json = """
        {"accounts": [], "liabilities": {"credit": [{"account_id": "cc", "aprs": [
            {"apr_percentage": 29.99, "apr_type": "cash_apr"}, {"apr_percentage": 24.99, "apr_type": "purchase_apr"}],
          "is_overdue": false, "last_payment_amount": 500, "last_payment_date": "2026-02-25",
          "last_statement_issue_date": "2026-03-01", "last_statement_balance": 812.36,
          "minimum_payment_amount": 25, "next_payment_due_date": "2026-03-25"}]}}
        """
        let liabilities = try decode(LiabilitiesGetResponse.self, json).toDomain()
        #expect(liabilities.count == 1)
        let l = liabilities[0]
        #expect(l.aprPercent == Decimal(string: "24.99"))
        #expect(l.statementCents == 81_236 && l.statementDay == DayKey(2026, 3, 1))
        #expect(l.minPaymentCents == 2500 && l.dueDay == DayKey(2026, 3, 25))
        #expect(l.lastPaymentCents == 50_000 && l.lastPaymentDay == DayKey(2026, 2, 25))
    }

    @Test func holdingsAndInvestmentTransactionsMap() throws {
        let holdings = try decode(HoldingsGetResponse.self, """
        {"holdings": [{"account_id": "inv", "security_id": "s1", "quantity": 10.5, "institution_price": 291.15,
           "institution_price_as_of": "2026-03-13", "institution_value": 3057.08, "cost_basis": 2500}],
         "securities": [{"security_id": "s1", "name": "Total Stock Market ETF", "ticker_symbol": "VTI", "type": "etf"}]}
        """)
        let h = holdings.holdings[0].toDomain()
        #expect(h.valueCents == 305_708)          // institution_value, not quantity * price (3057.075)
        #expect(h.costBasisCents == 250_000)
        #expect(h.quantity == Decimal(string: "10.5")!)
        #expect(h.priceAsOf == DayKey(2026, 3, 13))
        let s = holdings.securities[0].toDomain()
        #expect(s.ticker == "VTI" && s.type == "etf")

        let txns = try decode(InvestmentTransactionsGetResponse.self, """
        {"investment_transactions": [{"investment_transaction_id": "i1", "account_id": "inv", "security_id": "s1",
           "date": "2026-03-06", "name": "Buy", "quantity": 1.7152, "amount": 499.4, "price": 291.15, "fees": 0.5,
           "type": "buy", "subtype": "buy"}], "total_investment_transactions": 1}
        """)
        let t = try #require(txns.investmentTransactions[0].toDomain())
        #expect(t.amountCents == 49_940 && t.feesCents == 50 && t.type == "buy")
    }

    // MARK: Fields the bank leaves out

    private static let nullTrades = """
        {"investment_transactions": [
          {"investment_transaction_id": "whole", "account_id": "inv", "security_id": "s1", "date": "2026-03-06", "name": "Buy",
           "quantity": 2, "amount": 200, "price": 100, "fees": 0, "type": "buy", "subtype": "buy"},
          {"investment_transaction_id": "none", "account_id": "inv", "security_id": "s1", "date": "2026-03-05", "name": null,
           "quantity": null, "amount": null, "price": null, "fees": null, "type": null, "subtype": null}],
         "securities": [], "total_investment_transactions": 2}
        """
    private static let nullHoldings = """
        {"holdings": [
          {"account_id": "inv", "security_id": "s1", "quantity": 2, "institution_price": 100, "institution_price_as_of": null,
           "institution_value": 200, "cost_basis": null},
          {"account_id": "inv", "security_id": "s2", "quantity": null, "institution_price": null, "institution_price_as_of": null,
           "institution_value": null, "cost_basis": null}],
         "securities": [{"security_id": "s1", "name": null, "ticker_symbol": null, "type": null}]}
        """

    /// Plaid marks these fields nullable: null when the institution doesn't provide them.
    @Test func aNullFieldDoesNotFailTheWholeResponse() throws {
        #expect(try decode(InvestmentTransactionsGetResponse.self, Self.nullTrades).investmentTransactions.count == 2)
        #expect(try decode(HoldingsGetResponse.self, Self.nullHoldings).holdings.count == 2)
    }

    private func trade(_ type: String?, _ subtype: String? = nil, security: String? = "s1", quantity: Decimal?, amount: Decimal?,
                       price: Decimal? = nil) throws -> InvestmentTxn {
        try #require(PlaidInvestmentTransaction(investmentTransactionId: "t", accountId: "inv", securityId: security, date: "2026-03-05",
                                                quantity: quantity, amount: amount, price: price, type: type, subtype: subtype).toDomain())
    }

    /// A missing number is never a certain zero.
    @Test func aTradeSaysWhenItsSharesOrAmountAreMissing() throws {
        let whole = try trade("buy", quantity: 2, amount: 200)
        #expect(whole.incomplete == nil && whole.reportedQuantity == 2 && whole.reportedAmountCents == 20_000)
        #expect(whole.price == 0)   // no price, as the backfill reads it
        let noShares = try trade("buy", quantity: nil, amount: 200, price: 100)
        #expect(noShares.incomplete == true && noShares.reportedQuantity == nil && noShares.reportedAmountCents == 20_000)
        let noAmount = try trade("sell", quantity: -2, amount: nil, price: 100)
        #expect(noAmount.incomplete == true && noAmount.reportedQuantity == -2 && noAmount.reportedAmountCents == nil)
        let deposit = try trade("cash", "deposit", security: nil, quantity: 0, amount: nil)
        #expect(deposit.incomplete == true && deposit.reportedAmountCents == nil)
        // Zeros the bank did send are zeros.
        let zeros = try trade("transfer", "transfer", quantity: 0, amount: 0, price: 0)
        #expect(zeros.incomplete == nil && zeros.reportedQuantity == 0 && zeros.reportedAmountCents == 0)
    }

    /// Plaid's `cash` and `fee` rows move money, so a missing number of shares leaves nothing out. An adjustment is a change
    /// in that number, and a transfer can be one.
    @Test func missingSharesMatterOnlyWhereSharesCanMove() throws {
        #expect(try trade("cash", "dividend", quantity: nil, amount: -5).incomplete == nil)
        #expect(try trade("fee", "management fee", quantity: nil, amount: 5).incomplete == nil)
        #expect(try trade("transfer", "transfer", security: nil, quantity: nil, amount: -5).incomplete == nil)
        #expect(try trade("fee", "adjustment", quantity: nil, amount: 0).incomplete == true)
        #expect(try trade("transfer", "transfer", quantity: nil, amount: -5).incomplete == true)
        #expect(try trade(nil, quantity: nil, amount: 5).incomplete == true)
    }

    /// By Plaid's definitions a purchase brings shares in and takes money out, a sale the reverse, a transfer moves shares
    /// another way and a cash row only money.
    @Test func aMissingTypeIsReadFromWhatMoved() throws {
        #expect(try trade(nil, quantity: 2, amount: 200).type == "buy")
        #expect(try trade(nil, quantity: -2, amount: -200).type == "sell")
        #expect(try trade(nil, quantity: 2, amount: 0).type == "transfer")
        #expect(try trade(nil, quantity: 0, amount: -5).type == "cash")
        #expect(try trade(nil, security: nil, quantity: nil, amount: -5).type == "cash")
        // Which it was can't be told without both.
        #expect(try trade(nil, quantity: 2, amount: nil).type == "")
        #expect(try trade(nil, quantity: nil, amount: 200).type == "")
        #expect(try trade("transfer", quantity: 2, amount: 200).type == "transfer")
    }

    private func holding(_ type: String?, quantity: Decimal?, price: Decimal?, value: Decimal?, cost: Decimal? = nil) -> Holding {
        PlaidHolding(accountId: "inv", securityId: "s1", quantity: quantity, institutionPrice: price, institutionValue: value, costBasis: cost)
            .toDomain(security: Security(id: "s1", name: "Fund", type: type))
    }

    @Test func aHoldingsMissingNumberIsWorkedOutFromTheOtherTwo() {
        #expect(holding("etf", quantity: 10, price: 25, value: nil) == holding("etf", quantity: 10, price: 25, value: 250))
        #expect(holding("etf", quantity: nil, price: 25, value: 250) == holding("etf", quantity: 10, price: 25, value: 250))
        #expect(holding("etf", quantity: 10, price: nil, value: 250) == holding("etf", quantity: 10, price: 25, value: 250))
        #expect(holding("etf", quantity: nil, price: 3, value: 100).quantity == Decimal(string: "33.333333"))
        #expect(holding("etf", quantity: 3, price: nil, value: 100).price == Decimal(string: "33.333333"))
    }

    /// A bond's price can be per $100 of its face value, so shares times price could be a hundred times what it's worth.
    /// The same goes for a kind the bank doesn't give.
    @Test func aBondsValueIsNotWorkedOutFromItsPrice() {
        for type in ["fixed income", nil] {
            let noValue = holding(type, quantity: 10_000, price: 98, value: nil, cost: 9_700)
            #expect(noValue.incomplete == true && noValue.reportedValueCents == nil && noValue.reportedQuantity == 10_000)
            #expect(noValue.gainCents == nil)   // not a loss of all it cost
            let noShares = holding(type, quantity: nil, price: 98, value: 9_800)
            #expect(noShares.incomplete == true && noShares.reportedQuantity == nil && noShares.reportedValueCents == 980_000)
        }
    }

    @Test func aHoldingSaysWhenItsValueOrSharesAreMissing() {
        let nothing = holding("etf", quantity: nil, price: nil, value: nil, cost: 90)
        #expect(nothing.incomplete == true && nothing.reportedValueCents == nil && nothing.reportedQuantity == nil && nothing.gainCents == nil)
        #expect(holding("etf", quantity: 10, price: nil, value: nil).incomplete == true)
        #expect(holding("etf", quantity: nil, price: nil, value: 250).incomplete == true)
        // Cash is its value: how many units of it there are adds nothing.
        let cash = holding("cash", quantity: nil, price: nil, value: 250)
        #expect(cash.incomplete == nil && cash.valueCents == 25_000 && cash.reportedQuantity == nil)
        #expect(holding("cash", quantity: 250, price: nil, value: nil).incomplete == true)
        let whole = holding("etf", quantity: 10, price: 25, value: 250, cost: 200)
        #expect(whole.incomplete == nil && whole.gainCents == 5_000)
        #expect(holding("etf", quantity: 10, price: 0, value: 0).reportedValueCents == 0)
    }

    // MARK: A security listed more than once

    private func part(_ quantity: Decimal?, _ value: Decimal?, cost: Decimal? = nil, price: Decimal? = nil, account: String = "inv",
                      security: String = "s1") -> PlaidHolding {
        PlaidHolding(accountId: account, securityId: security, quantity: quantity, institutionPrice: price, institutionValue: value, costBasis: cost)
    }
    private func holdings(_ type: String, _ parts: PlaidHolding...) -> [Holding] {
        HoldingsGetResponse(holdings: parts, securities: ["s1", "s2"].map { PlaidSecurity(securityId: $0, name: "Fund", type: type) }).toDomain().holdings
    }

    /// A plan can list a fund once per contribution source. Plaid says to add up the shares, value and cost.
    @Test func partsOfOneHoldingAreAddedUp() {
        let held = holdings("etf", part(10, 250, cost: 200, price: 25), part(1, 40, security: "s2"), part(4, 100, cost: 90, price: 25),
                            part(2, 50, account: "ira"), part(6, 150, cost: 150, price: 25))
        #expect(held == holdings("etf", part(20, 500, cost: 440, price: 25), part(1, 40, security: "s2"), part(2, 50, account: "ira")))
        #expect(held.count == 3 && held.first?.gainCents == 6_000)
    }

    /// A sum without one of its parts would look like the whole.
    @Test func aNumberMissingFromAPartIsMissingFromTheSum() throws {
        let noCost = try #require(holdings("etf", part(10, 250, cost: 200), part(4, 100)).first)
        #expect(noCost.valueCents == 35_000 && noCost.costBasisCents == nil && noCost.incomplete == nil)
        for parts in [[part(10, nil), part(4, 100)], [part(4, 100), part(10, nil)]] {
            let noValue = try #require(holdings("fixed income", parts[0], parts[1], part(1, 25)).first)
            #expect(noValue.incomplete == true && noValue.reportedValueCents == nil && noValue.reportedQuantity == 15)
        }
        for parts in [[part(nil, 250), part(4, 100)], [part(4, 100), part(nil, 250)]] {
            let noShares = try #require(holdings("fixed income", parts[0], parts[1], part(1, 25)).first)
            #expect(noShares.incomplete == true && noShares.reportedValueCents == 37_500 && noShares.reportedQuantity == nil)
        }
        // No shares can't be worth $100, so how many there are isn't known.
        let odd = try #require(holdings("etf", part(0, 100), part(4, 100)).first)
        #expect(odd.incomplete == true && odd.reportedValueCents == 20_000 && odd.reportedQuantity == nil)
        let cash = try #require(holdings("cash", part(nil, 250), part(100, 100)).first)
        #expect(cash.incomplete == nil && cash.valueCents == 35_000)
    }

    /// The price is the same fund's, so any part's will do.
    @Test func aPriceMissingFromAPartComesFromAnother() {
        for held in [holdings("fixed income", part(0, 0), part(4, 100, price: 98)), holdings("fixed income", part(4, 100, price: 98), part(0, 0))] {
            #expect(held.map(\.price) == [98])
        }
    }

    /// Rows with nothing missing are stored and synced as they were before the mark existed.
    @Test func completeRowsAreWrittenWithoutTheMark() throws {
        let json = try String(decoding: JSONEncoder().encode([trade("buy", quantity: 2, amount: 200)]), as: UTF8.self)
            + String(decoding: JSONEncoder().encode([holding("etf", quantity: 10, price: 25, value: 250)]), as: UTF8.self)
        #expect(!json.contains("incomplete"))
    }

    @Test func linkTokenRequestEncodesAsPlaidExpects() throws {
        let request = LinkTokenCreateRequest.newLink(clientUserID: "uid-1", redirectURI: "https://example.test/oauth")
        let data = try PlaidCoding.makeEncoder().encode(request)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["client_name"] as? String == "Money")
        #expect(json["country_codes"] as? [String] == ["US"])
        #expect(json["language"] as? String == "en")
        #expect((json["user"] as? [String: String])?["client_user_id"] == "uid-1")
        #expect(json["products"] as? [String] == ["transactions"])
        #expect(json["required_if_supported_products"] as? [String] == ["liabilities"])
        #expect(json["optional_products"] as? [String] == ["investments"])
        #expect((json["transactions"] as? [String: Int])?["days_requested"] == 730)
        #expect(json["redirect_uri"] as? String == "https://example.test/oauth")
        #expect(json["access_token"] == nil)

        let basic = try PlaidCoding.makeEncoder().encode(LinkTokenCreateRequest.newLink(clientUserID: "u", transactionsOnly: true))
        let basicJSON = try #require(JSONSerialization.jsonObject(with: basic) as? [String: Any])
        #expect(basicJSON["products"] as? [String] == ["transactions"])
        #expect(basicJSON["required_if_supported_products"] == nil && basicJSON["optional_products"] == nil)

        let update = try PlaidCoding.makeEncoder().encode(LinkTokenCreateRequest.update(clientUserID: "u", accessToken: "tok"))
        let updateJSON = try #require(JSONSerialization.jsonObject(with: update) as? [String: Any])
        #expect(updateJSON["access_token"] as? String == "tok")
        #expect(updateJSON["required_if_supported_products"] == nil)
    }

    @Test func syncRequestEncodesCursorAndOptions() throws {
        let data = try PlaidCoding.makeEncoder().encode(TransactionsSyncRequest(accessToken: "t", cursor: "c1", count: 500))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["cursor"] as? String == "c1")
        #expect(json["count"] as? Int == 500)
        #expect((json["options"] as? [String: Bool])?["include_personal_finance_category"] == true)
    }
}
