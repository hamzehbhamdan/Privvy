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
