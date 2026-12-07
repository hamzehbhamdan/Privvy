import Foundation

/// Day-by-day simulation of the synthetic bank's cash accounts and cards. Amounts are kept in cents with
/// Plaid's sign (positive = money out). RNG draws happen in a fixed order, so a seed always gives the same data.
struct SyntheticBankBuilder {
    typealias Ids = SyntheticBank.AccountIDs
    typealias PFC = (primary: String, detailed: String)

    struct Bill {
        let id: String
        let account: String
        let dom: Int
        let merchant: String
        let cents: Int64
        let variableRange: ClosedRange<Int>?
        let pfc: PFC

        var typicalCents: Int64 {
            variableRange.map { Int64(($0.lowerBound + $0.upperBound) / 2) } ?? cents
        }
    }

    struct Habit {
        let account: String
        let merchants: [String]
        let pfcs: [PFC]
        let range: ClosedRange<Int>
        let weekday: Double
        let weekend: Double
        var refundChance: Double = 0
    }

    static let bills: [Bill] = [
        Bill(id: "rent", account: Ids.checking, dom: 1, merchant: "Maple Court Apartments", cents: 185_000, variableRange: nil,
             pfc: ("RENT_AND_UTILITIES", "RENT_AND_UTILITIES_RENT")),
        Bill(id: "electric", account: Ids.checking, dom: 8, merchant: "Lakeview Electric", cents: 0, variableRange: 6_000...9_500,
             pfc: ("RENT_AND_UTILITIES", "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY")),
        Bill(id: "internet", account: Ids.checking, dom: 12, merchant: "Skyline Fiber", cents: 6_500, variableRange: nil,
             pfc: ("RENT_AND_UTILITIES", "RENT_AND_UTILITIES_INTERNET_AND_CABLE")),
        Bill(id: "phone", account: Ids.checking, dom: 20, merchant: "Tempo Mobile", cents: 4_500, variableRange: nil,
             pfc: ("RENT_AND_UTILITIES", "RENT_AND_UTILITIES_TELEPHONE")),
        Bill(id: "gym", account: Ids.graniteCard, dom: 3, merchant: "Pulse Fitness", cents: 3_900, variableRange: nil,
             pfc: ("PERSONAL_CARE", "PERSONAL_CARE_GYMS_AND_FITNESS_CENTERS")),
        Bill(id: "streamflix", account: Ids.graniteCard, dom: 5, merchant: "Streamflix", cents: 1_549, variableRange: nil,
             pfc: ("ENTERTAINMENT", "ENTERTAINMENT_TV_AND_MOVIES")),
        Bill(id: "cloudnote", account: Ids.graniteCard, dom: 9, merchant: "CloudNote", cents: 499, variableRange: nil,
             pfc: ("GENERAL_SERVICES", "GENERAL_SERVICES_OTHER_GENERAL_SERVICES")),
        Bill(id: "aiassist", account: Ids.graniteCard, dom: 17, merchant: "AI Assist Pro", cents: 2_000, variableRange: nil,
             pfc: ("GENERAL_SERVICES", "GENERAL_SERVICES_OTHER_GENERAL_SERVICES")),
        Bill(id: "tunebox", account: Ids.graniteCard, dom: 22, merchant: "TuneBox", cents: 1_099, variableRange: nil,
             pfc: ("ENTERTAINMENT", "ENTERTAINMENT_MUSIC_AND_AUDIO"))
    ]

    static let habits: [Habit] = [
        Habit(account: Ids.graniteCard, merchants: ["Corner Bean Coffee"],
              pfcs: [("FOOD_AND_DRINK", "FOOD_AND_DRINK_COFFEE")], range: 425...675, weekday: 0.7, weekend: 0.3),
        Habit(account: Ids.graniteCard, merchants: ["DashDine"],
              pfcs: [("FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT")], range: 1_800...4_200, weekday: 0.25, weekend: 0.35),
        Habit(account: Ids.graniteCard, merchants: ["Juniper Kitchen", "Blue Door Tavern", "Sakura Table"],
              pfcs: Array(repeating: ("FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT"), count: 3),
              range: 2_200...6_800, weekday: 0.10, weekend: 0.25),
        Habit(account: Ids.graniteCard, merchants: ["Bluebird Pharmacy"],
              pfcs: [("MEDICAL", "MEDICAL_PHARMACIES_AND_SUPPLEMENTS")], range: 1_200...3_500, weekday: 0.03, weekend: 0.03),
        Habit(account: Ids.harborCard, merchants: ["Greenleaf Market", "Fieldstone Foods"],
              pfcs: Array(repeating: ("FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES"), count: 2),
              range: 3_500...12_000, weekday: 0.25, weekend: 0.45),
        Habit(account: Ids.harborCard, merchants: ["RideLoop"],
              pfcs: [("TRANSPORTATION", "TRANSPORTATION_TAXIS_AND_RIDE_SHARES")], range: 900...2_800, weekday: 0.18, weekend: 0.25),
        Habit(account: Ids.harborCard, merchants: ["Parcel Hub", "Northwind Outfitters", "Homestead Goods"],
              pfcs: [("GENERAL_MERCHANDISE", "GENERAL_MERCHANDISE_ONLINE_MARKETPLACES"),
                     ("GENERAL_MERCHANDISE", "GENERAL_MERCHANDISE_CLOTHING_AND_ACCESSORIES"),
                     ("GENERAL_MERCHANDISE", "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE")],
              range: 1_500...14_000, weekday: 0.12, weekend: 0.18, refundChance: 0.07)
    ]

    static let salaryCents: Int64 = 312_540
    static let loanPayment: PFC = ("LOAN_PAYMENTS", "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT")
    static let cardNames = [Ids.graniteCard: "Granite Card", Ids.harborCard: "Harbor Rewards"]

    let today: DayKey
    let seed: UInt64
    let start: DayKey
    var rng: SplitMix64
    var counter = 0
    var transactions: [String: [PlaidTransaction]] = [:]
    var balances: [String: Int64] = [Ids.checking: 350_000, Ids.savings: 1_000_000, Ids.graniteCard: 0, Ids.harborCard: 0]
    /// Card balance on the 1st of the current month: the "statement balance" paid on the 25th.
    var statement: [String: Int64] = [:]
    var lastPayment: [String: (cents: Int64, day: DayKey)] = [:]
    var queuedCardPayments: [DayKey: [(card: String, cents: Int64)]] = [:]
    var refunds: [(day: DayKey, card: String, merchant: String, cents: Int64, pfc: PFC)] = []

    init(today: DayKey, seed: UInt64) {
        self.today = today
        self.seed = seed
        self.start = today.addingMonths(-14)
        self.rng = SplitMix64(seed: seed)
    }

    // MARK: Calendar helpers

    static func isWeekend(_ day: DayKey) -> Bool { day.weekday == 0 || day.weekday == 6 }

    static func lastBusinessDay(_ month: MonthKey) -> DayKey {
        var d = month.lastDay
        while isWeekend(d) { d = d.adding(days: -1) }
        return d
    }

    /// The 15th, or the Friday before when the 15th falls on a weekend.
    static func midMonthPayday(_ month: MonthKey) -> DayKey {
        var d = DayKey(month.year, month.month, 15)
        while isWeekend(d) { d = d.adding(days: -1) }
        return d
    }

    static func paydays(_ month: MonthKey) -> [DayKey] { [midMonthPayday(month), lastBusinessDay(month)] }

    // MARK: Build

    func build() -> SyntheticBank {
        var sim = self
        sim.simulate()
        return sim.assemble()
    }

    private mutating func simulate() {
        var day = start
        while day <= today {
            step(day)
            day = day.adding(days: 1)
        }
    }

    private mutating func step(_ d: DayKey) {
        let month = d.monthKey
        if d.day == 1 {
            statement[Ids.graniteCard] = balances[Ids.graniteCard]
            statement[Ids.harborCard] = balances[Ids.harborCard]
        }
        for queued in queuedCardPayments.removeValue(forKey: d) ?? [] {
            postCardPayment(card: queued.card, cents: queued.cents, day: d)
        }
        for refund in refunds.filter({ $0.day == d }) {
            add(refund.card, d, -refund.cents, name: refund.merchant, merchant: refund.merchant, pfc: refund.pfc)
        }
        refunds.removeAll { $0.day == d }

        if Self.paydays(month).contains(d) {
            add(Ids.checking, d, -Self.salaryCents, name: "Brightwell Labs Payroll", pfc: ("INCOME", "INCOME_WAGES"))
        }
        for bill in Self.bills where bill.dom == d.day {
            let cents = bill.variableRange.map { rng.cents($0) } ?? bill.cents
            add(bill.account, d, cents, name: bill.merchant, merchant: bill.merchant, pfc: bill.pfc, allowPending: true)
        }
        transfers(on: d)
        for habit in Self.habits { spend(habit, on: d) }
        if d.day == 25 { payCards(on: d) }
        if d == month.lastDay { creditInterest(on: d) }
    }

    private mutating func transfers(on d: DayKey) {
        if d.day == 5 {
            add(Ids.checking, d, 50_000, name: "Northpoint IRA Contribution", merchant: "Northpoint IRA",
                pfc: ("TRANSFER_OUT", "TRANSFER_OUT_INVESTMENT_AND_RETIREMENT_FUNDS"))
        }
        if d.day == 16 {
            add(Ids.checking, d, 150_000, name: "Transfer to Savings", pfc: ("TRANSFER_OUT", "TRANSFER_OUT_SAVINGS"))
            add(Ids.savings, d, -150_000, name: "Transfer from Checking", pfc: ("TRANSFER_IN", "TRANSFER_IN_SAVINGS"))
        }
        if d.day == 28, (d.year * 12 + d.month) % 4 == 0 {
            add(Ids.savings, d, 50_000, name: "Transfer to Checking", pfc: ("TRANSFER_OUT", "TRANSFER_OUT_ACCOUNT_TRANSFER"))
            add(Ids.checking, d, -50_000, name: "Transfer from Savings", pfc: ("TRANSFER_IN", "TRANSFER_IN_ACCOUNT_TRANSFER"))
        }
    }

    private mutating func spend(_ habit: Habit, on d: DayKey) {
        guard rng.chance(Self.isWeekend(d) ? habit.weekend : habit.weekday) else { return }
        let index = rng.int(0...(habit.merchants.count - 1))
        let merchant = habit.merchants[index]
        let cents = rng.cents(habit.range)
        add(habit.account, d, cents, name: merchant, merchant: merchant, pfc: habit.pfcs[index], allowPending: true)
        if habit.refundChance > 0, rng.chance(habit.refundChance) {
            refunds.append((d.adding(days: rng.int(3...9)), habit.account, merchant, cents, habit.pfcs[index]))
        }
    }

    /// Checking pays each card's statement balance on the 25th; the card shows the payment a day later.
    private mutating func payCards(on d: DayKey) {
        for card in [Ids.graniteCard, Ids.harborCard] {
            let pay = statement[card] ?? 0
            guard pay > 0 else { continue }
            let name = Self.cardNames[card] ?? "Card"
            add(Ids.checking, d, pay, name: "\(name) Payment", merchant: name, pfc: Self.loanPayment)
            let cardDay = d.adding(days: 1)
            if cardDay <= today {
                queuedCardPayments[cardDay, default: []].append((card, pay))
            } else {
                postCardPayment(card: card, cents: pay, day: d)
            }
        }
    }

    private mutating func postCardPayment(card: String, cents: Int64, day: DayKey) {
        add(card, day, -cents, name: "Payment Thank You", pfc: Self.loanPayment)
        lastPayment[card] = (cents, day)
    }

    private mutating func creditInterest(on d: DayKey) {
        let interest = (balances[Ids.savings] ?? 0) * 35 / 10_000 / 12
        if interest > 0 {
            add(Ids.savings, d, -interest, name: "Interest Paid", pfc: ("INCOME", "INCOME_INTEREST_EARNED"))
        }
    }

    /// Records one row and moves the running balance (depository falls with money out; cards owe more).
    private mutating func add(_ account: String, _ day: DayKey, _ cents: Int64, name: String, merchant: String? = nil,
                              pfc: PFC, allowPending: Bool = false) {
        counter += 1
        let isCard = account == Ids.graniteCard || account == Ids.harborCard
        let pending = allowPending && isCard && day >= today.adding(days: -1) && rng.chance(0.7)
        let authorized = (isCard && !pending && rng.chance(0.3)) ? day.adding(days: -1) : day
        let number = String(format: "%05d", counter)
        let id = (pending ? "pend_" : "txn_") + "\(account.dropFirst(4))_\(number)"
        transactions[account, default: []].append(PlaidTransaction(
            transactionId: id, accountId: account, amount: PlaidMoney.dollars(cents: cents), date: day.iso,
            authorizedDate: authorized.iso, name: name, merchantName: merchant, pending: pending,
            personalFinanceCategory: PlaidPFC(primary: pfc.primary, detailed: pfc.detailed, confidenceLevel: "HIGH"),
            isoCurrencyCode: "USD"))
        if isCard {
            balances[account, default: 0] += cents
        } else {
            balances[account, default: 0] -= cents
        }
    }
}
