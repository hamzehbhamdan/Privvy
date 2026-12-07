import Foundation

// Turns the simulation's running state into the Plaid-shaped world: accounts, holdings, streams, liabilities.
extension SyntheticBankBuilder {
    static func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    typealias Position = (account: String, security: String, quantity: String)

    static let securityList: [(id: String, ticker: String, name: String, price: String)] = [
        ("sec_vti", "VTI", "Total Stock Market ETF", "291.15"),
        ("sec_vxus", "VXUS", "Total International Stock ETF", "67.82"),
        ("sec_bnd", "BND", "Total Bond Market ETF", "72.41")
    ]

    static let positions: [Position] = [
        (Ids.retirement401k, "sec_vti", "112.4380"), (Ids.retirement401k, "sec_vxus", "164.2000"),
        (Ids.retirement401k, "sec_bnd", "98.5500"),
        (Ids.ira, "sec_vti", "38.2150"), (Ids.ira, "sec_bnd", "60.1000")
    ]

    func assemble() -> SyntheticBank {
        let holdings = makeHoldings()
        let institutions = [
            SyntheticBank.Institution(id: SyntheticBank.InstitutionIDs.lakeshore, name: "Lakeshore Bank",
                                      itemID: "item_lakeshore", accountIDs: [Ids.checking, Ids.savings]),
            SyntheticBank.Institution(id: SyntheticBank.InstitutionIDs.granite, name: "Granite Card",
                                      itemID: "item_granite", accountIDs: [Ids.graniteCard]),
            SyntheticBank.Institution(id: SyntheticBank.InstitutionIDs.harbor, name: "Harbor Rewards",
                                      itemID: "item_harbor", accountIDs: [Ids.harborCard]),
            SyntheticBank.Institution(id: SyntheticBank.InstitutionIDs.summit, name: "Summit 401(k)",
                                      itemID: "item_summit", accountIDs: [Ids.retirement401k]),
            SyntheticBank.Institution(id: SyntheticBank.InstitutionIDs.northpoint, name: "Northpoint IRA",
                                      itemID: "item_northpoint", accountIDs: [Ids.ira])
        ]
        func sorted(_ accountIDs: [String]) -> [PlaidTransaction] {
            accountIDs.flatMap { transactions[$0] ?? [] }.sorted { ($0.date, $0.transactionId) < ($1.date, $1.transactionId) }
        }
        var byInstitution: [String: [PlaidTransaction]] = [:]
        for institution in institutions { byInstitution[institution.id] = sorted(institution.accountIDs) }

        let streams = makeStreams()
        return SyntheticBank(
            today: today, seed: seed, institutions: institutions, accounts: makeAccounts(holdings: holdings),
            transactionsByInstitution: byInstitution, outflowStreams: streams.outflow, inflowStreams: streams.inflow,
            creditLiabilities: makeLiabilities(), securities: makeSecurities(), holdings: holdings,
            investmentTransactions: makeInvestmentTransactions())
    }

    // MARK: Accounts

    private func balance(_ id: String) -> Decimal { PlaidMoney.dollars(cents: balances[id] ?? 0) }

    private func makeAccounts(holdings: [PlaidHolding]) -> [PlaidAccount] {
        func total(_ account: String) -> Decimal {
            holdings.filter { $0.accountId == account }.reduce(Decimal(0)) { $0 + $1.institutionValue }
        }
        func card(_ id: String, name: String, official: String, mask: String, limitCents: Int64) -> PlaidAccount {
            let owed = balances[id] ?? 0
            return PlaidAccount(
                accountId: id,
                balances: PlaidBalances(available: PlaidMoney.dollars(cents: limitCents - owed), current: PlaidMoney.dollars(cents: owed),
                                        limit: PlaidMoney.dollars(cents: limitCents), isoCurrencyCode: "USD"),
                mask: mask, name: name, officialName: official, subtype: "credit card", type: "credit")
        }
        func invest(_ id: String, name: String, official: String, mask: String, subtype: String) -> PlaidAccount {
            PlaidAccount(accountId: id, balances: PlaidBalances(current: total(id), isoCurrencyCode: "USD"),
                         mask: mask, name: name, officialName: official, subtype: subtype, type: "investment")
        }
        return [
            PlaidAccount(accountId: Ids.checking,
                         balances: PlaidBalances(available: balance(Ids.checking), current: balance(Ids.checking), isoCurrencyCode: "USD"),
                         mask: "4821", name: "Everyday Checking", officialName: "Lakeshore Everyday Checking",
                         subtype: "checking", type: "depository"),
            PlaidAccount(accountId: Ids.savings,
                         balances: PlaidBalances(available: balance(Ids.savings), current: balance(Ids.savings), isoCurrencyCode: "USD"),
                         mask: "9032", name: "Rainy Day Savings", officialName: "Lakeshore High Yield Savings",
                         subtype: "savings", type: "depository"),
            card(Ids.graniteCard, name: "Granite Card", official: "Granite Everyday Card", mask: "1177", limitCents: 1_000_000),
            card(Ids.harborCard, name: "Harbor Rewards", official: "Harbor Rewards Visa", mask: "6604", limitCents: 800_000),
            invest(Ids.retirement401k, name: "Summit 401(k)", official: "Summit Employer 401(k) Plan", mask: "3310", subtype: "401k"),
            invest(Ids.ira, name: "Northpoint IRA", official: "Northpoint Traditional IRA", mask: "7745", subtype: "ira")
        ]
    }

    // MARK: Investments

    private func makeSecurities() -> [PlaidSecurity] {
        Self.securityList.map {
            PlaidSecurity(securityId: $0.id, name: $0.name, tickerSymbol: $0.ticker, type: "etf", isCashEquivalent: false)
        }
    }

    private func price(of security: String) -> Decimal {
        Self.dec(Self.securityList.first { $0.id == security }?.price ?? "1")
    }

    private func makeHoldings() -> [PlaidHolding] {
        Self.positions.map { position in
            let quantity = Self.dec(position.quantity)
            let price = price(of: position.security)
            let value = PlaidMoney.round(quantity * price, places: 2)
            return PlaidHolding(accountId: position.account, securityId: position.security, quantity: quantity,
                                institutionPrice: price, institutionPriceAsOf: today.iso, institutionValue: value,
                                costBasis: PlaidMoney.round(value * Self.dec("0.82"), places: 2), isoCurrencyCode: "USD")
        }
    }

    private func makeInvestmentTransactions() -> [PlaidInvestmentTransaction] {
        var result: [PlaidInvestmentTransaction] = []
        func buy(_ account: String, _ security: String, dollars: Int, on day: DayKey) {
            let current = price(of: security)
            let ago = Decimal(today.days(since: day))
            let historical = PlaidMoney.round(current * (1 - ago / 20_000), places: 2)
            let quantity = PlaidMoney.round(Decimal(dollars) / historical, places: 4)
            let name = Self.securityList.first { $0.id == security }?.name ?? "Security"
            result.append(PlaidInvestmentTransaction(
                investmentTransactionId: "inv_\(result.count + 1)", accountId: account, securityId: security, date: day.iso,
                name: "Buy \(name)", quantity: quantity, amount: PlaidMoney.round(quantity * historical, places: 2),
                price: historical, fees: 0, type: "buy", subtype: "buy", isoCurrencyCode: "USD"))
        }
        var day = start
        while day <= today {
            if Self.paydays(day.monthKey).contains(day) {
                buy(Ids.retirement401k, "sec_vti", dollars: 450, on: day)
                buy(Ids.retirement401k, "sec_vxus", dollars: 150, on: day)
            }
            if day.day == 6 {
                // The checking transfer from the 5th lands in the IRA, then buys. 401(k) payroll buys report no
                // contribution rows, as many workplace plans do.
                result.append(PlaidInvestmentTransaction(
                    investmentTransactionId: "inv_\(result.count + 1)", accountId: Ids.ira, securityId: nil, date: day.iso,
                    name: "Contribution", quantity: 0, amount: Self.dec("-500"), price: 0, fees: 0,
                    type: "cash", subtype: "contribution", isoCurrencyCode: "USD"))
                buy(Ids.ira, "sec_vti", dollars: 500, on: day)
            }
            if day.day == 28, [3, 6, 9, 12].contains(day.month) {
                result.append(PlaidInvestmentTransaction(
                    investmentTransactionId: "inv_\(result.count + 1)", accountId: Ids.ira, securityId: "sec_vti", date: day.iso,
                    name: "Dividend Total Stock Market ETF", quantity: 0, amount: Self.dec("-38.40"), price: 0, fees: 0,
                    type: "cash", subtype: "dividend", isoCurrencyCode: "USD"))
            }
            day = day.adding(days: 1)
        }
        return result
    }

    // MARK: Recurring and liabilities

    private func monthly(_ dom: Int, in month: MonthKey) -> DayKey { DayKey(month.year, month.month, dom) }

    private func makeStreams() -> (outflow: [PlaidRecurringStream], inflow: [PlaidRecurringStream]) {
        let thisMonth = today.monthKey
        let outflow = Self.bills.map { bill -> PlaidRecurringStream in
            let current = monthly(bill.dom, in: thisMonth)
            let last = current <= today ? current : monthly(bill.dom, in: thisMonth.previous)
            let next = current > today ? current : monthly(bill.dom, in: thisMonth.next)
            let amount = PlaidStreamAmount(amount: PlaidMoney.dollars(cents: bill.typicalCents), isoCurrencyCode: "USD")
            // Like real Plaid data: some streams carry only the plan name.
            return PlaidRecurringStream(
                streamId: "strm_\(bill.id)", accountId: bill.account, merchantName: bill.id == "aiassist" ? "Pro" : bill.merchant,
                description: bill.merchant,
                frequency: "MONTHLY", averageAmount: amount, lastAmount: amount, firstDate: start.iso, lastDate: last.iso,
                predictedNextDate: next.iso, isActive: true, status: "MATURE",
                personalFinanceCategory: PlaidPFC(primary: bill.pfc.primary, detailed: bill.pfc.detailed, confidenceLevel: "HIGH"))
        }
        // Plaid lists transfers as outflow streams too, often with a blank merchant name. They aren't bills.
        let savings = PlaidStreamAmount(amount: PlaidMoney.dollars(cents: 150_000), isoCurrencyCode: "USD")
        let sixteenth = monthly(16, in: thisMonth) <= today ? monthly(16, in: thisMonth) : monthly(16, in: thisMonth.previous)
        let transfer = PlaidRecurringStream(
            streamId: "strm_savings", accountId: Ids.checking, merchantName: "", description: "Transfer to Savings",
            frequency: "MONTHLY", averageAmount: savings, lastAmount: savings, firstDate: start.iso, lastDate: sixteenth.iso,
            predictedNextDate: sixteenth.monthKey.next.firstDay.adding(days: 15).iso, isActive: true, status: "MATURE",
            personalFinanceCategory: PlaidPFC(primary: "TRANSFER_OUT", detailed: "TRANSFER_OUT_SAVINGS", confidenceLevel: "HIGH"))
        let outflowAll = outflow + [transfer]
        let paydays = [thisMonth.previous, thisMonth, thisMonth.next].flatMap { Self.paydays($0) }
        let salary = PlaidStreamAmount(amount: -PlaidMoney.dollars(cents: Self.salaryCents), isoCurrencyCode: "USD")
        let inflow = [PlaidRecurringStream(
            streamId: "strm_salary", accountId: Ids.checking, merchantName: "Brightwell Labs", description: "Brightwell Labs Payroll",
            frequency: "SEMI_MONTHLY", averageAmount: salary, lastAmount: salary, firstDate: start.iso,
            lastDate: paydays.filter { $0 <= today }.max()?.iso, predictedNextDate: paydays.filter { $0 > today }.min()?.iso,
            isActive: true, status: "MATURE",
            personalFinanceCategory: PlaidPFC(primary: "INCOME", detailed: "INCOME_WAGES", confidenceLevel: "HIGH"))]
        return (outflowAll, inflow)
    }

    private func makeLiabilities() -> [PlaidCreditLiability] {
        let issue = DayKey(today.year, today.month, 1)
        let dueMonth = today.day <= 25 ? today.monthKey : today.monthKey.next
        let due = DayKey(dueMonth.year, dueMonth.month, 25)
        let cards: [(id: String, purchaseAPR: String)] = [(Ids.graniteCard, "24.99"), (Ids.harborCard, "21.49")]
        return cards.map { card in
            let statementBalance = max(statement[card.id] ?? 0, 0)
            let minimum = statementBalance > 0 ? max(2_500, statementBalance * 2 / 100) : 0
            let last = lastPayment[card.id]
            return PlaidCreditLiability(
                accountId: card.id,
                aprs: [PlaidAPR(aprPercentage: Self.dec(card.purchaseAPR), aprType: "purchase_apr"),
                       PlaidAPR(aprPercentage: Self.dec("29.99"), aprType: "cash_apr")],
                isOverdue: false, lastPaymentAmount: last.map { PlaidMoney.dollars(cents: $0.cents) }, lastPaymentDate: last?.day.iso,
                lastStatementIssueDate: issue.iso, lastStatementBalance: PlaidMoney.dollars(cents: statementBalance),
                minimumPaymentAmount: PlaidMoney.dollars(cents: minimum), nextPaymentDueDate: due.iso)
        }
    }
}
