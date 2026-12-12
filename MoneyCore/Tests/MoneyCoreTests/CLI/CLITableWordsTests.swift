// What a person reads in `finances` tables: the app's own words, times on their clock, and colour only on a
// terminal. `--json` and `--csv` keep the codes (pinned by the golden files and CLIFormatTests).
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI table words")
struct CLITableWordsTests {
    static let en = Locale(identifier: "en_US")
    static let chicago = TimeZone(identifier: "America/Chicago")!
    /// 9:00 AM on Thursday, Dec 10, 2026, in Chicago.
    static let now = ISO8601DateFormatter().date(from: "2026-12-10T15:00:00Z")!

    private func table(_ p: CLIPayload, color: Bool = false) -> String {
        CLIFormat.render(p, as: .table, locale: Self.en, color: color, now: Self.now, timeZone: Self.chicago)
    }

    /// The value on the `label  value` line that starts with `label`.
    private func value(_ out: String, _ label: String) -> String? {
        for line in out.split(separator: "\n") where line.hasPrefix(label + "  ") {
            return line.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private func status(unlockedUntil: String? = "2026-12-11T09:14:00Z", unlockFor: String = "24h",
                        syncMode: String = "icloud", lastSync: String? = "2026-12-10T12:00:00Z",
                        engine: String = "apple", cliLocked: Bool = false) -> CLIPayload {
        .status(CLIStatus(profile: "test", demo: false, cliLocked: cliLocked, unlockedUntil: unlockedUntil,
                          access: "read", unlockFor: unlockFor, lockAfter: "5m", saveQuestions: true,
                          syncMode: syncMode, lastSyncWithIPhone: lastSync, engine: engine))
    }

    // MARK: Words

    @Test func statusSaysItLikeTheApp() throws {
        let out = table(status())
        #expect(value(out, "Command line") == "Unlocked")
        let until = try #require(value(out, "Unlocked until"))
        #expect(until.contains("Dec 11") && until.contains("3:14") && until.contains("AM"))
        #expect(!until.contains("T09") && !until.contains("Z"))
        #expect(value(out, "Access") == "Read only")
        #expect(value(out, "Unlock lasts") == "24 hours")
        #expect(value(out, "Lock after") == "5 minutes")
        #expect(value(out, "Save questions") == "On")
        #expect(value(out, "iPhone sync") == "iCloud")
        #expect(value(out, "Last iPhone sync") == "3 hours ago")
        #expect(value(out, "Engine") == "Apple Intelligence")
    }

    @Test func statusUnderOffShowsTouchIDOff() {
        let out = table(status(unlockedUntil: nil, unlockFor: "off"))
        #expect(value(out, "Command line") == "Touch ID off")
        #expect(value(out, "Unlock lasts") == "Off")
    }

    @Test func statusOtherValues() throws {
        let out = table(status(unlockedUntil: "2026-12-10T21:41:00Z", unlockFor: "14d", syncMode: "nearby",
                               lastSync: nil, engine: "ollama:llama3.1:8b", cliLocked: true))
        #expect(value(out, "Command line") == "Locked")
        // Later today: the time alone, as the Settings window shows it.
        let until = try #require(value(out, "Unlocked until"))
        #expect(until.contains("3:41") && until.contains("PM") && !until.contains("Dec"))
        #expect(value(out, "Unlock lasts") == "14 days")
        #expect(value(out, "iPhone sync") == "Nearby")
        #expect(value(out, "Last iPhone sync") == "Never")
        #expect(value(out, "Engine") == "Ollama (llama3.1:8b)")
        #expect(value(table(status(syncMode: "off")), "iPhone sync") == "Off")
    }

    @Test func settingsSaysItLikeTheApp() {
        let out = table(.settings(CLISettings(access: "off", unlockFor: "7d", lockAfter: "1h", saveQuestions: false)))
        #expect(value(out, "Access") == "Off")
        #expect(value(out, "Unlock lasts") == "7 days")
        #expect(value(out, "Lock after") == "1 hour")
        #expect(value(out, "Save questions") == "Off")
    }

    @Test func unlockedSaysWhenOnYourClock() {
        let out = table(.unlocked(CLIUnlocked(unlockedUntil: "2026-12-11T09:14:00Z")))
        #expect(out.hasPrefix("Unlocked until Dec 11") && out.contains("3:14") && out.hasSuffix(".\n"))
    }

    @Test func budgetSaysItLikeTheBudgetScreen() throws {
        let out = table(.budget(CLIBudget(
            demo: false, month: "2026-12", planCents: 32_500, spentCents: 10_000, billsDueCents: 0,
            freeToSpendCents: 22_500, safePerDayCents: 1_000, status: "overPace", daysLeft: 22,
            lines: [CLIBudgetLine(category: "Groceries", targetCents: 20_000, spentCents: 11_395, leftCents: 8_605,
                                  projectedCents: 22_164, status: "close", roomPerDayCents: 99),
                    CLIBudgetLine(category: "Dining", targetCents: 5_000, spentCents: 1_000, leftCents: 4_000,
                                  projectedCents: 3_000, status: "onTrack", roomPerDayCents: 180)])))
        #expect(value(out, "Month") == "December 2026")
        #expect(value(out, "Status") == "Over pace")
        let groceries = try #require(out.split(separator: "\n").first { $0.hasPrefix("Groceries") })
        #expect(groceries.hasSuffix("Close"))
        let dining = try #require(out.split(separator: "\n").first { $0.hasPrefix("Dining") })
        #expect(dining.hasSuffix("On track"))
        #expect(!out.contains("onTrack") && !out.contains("overPace"))
    }

    @Test func summarySaysItLikeHome() throws {
        let out = table(.summary(CLISummary(
            demo: false, asOf: "2026-12-10", netWorthCents: 250_000, monthSpentCents: 10_000, budgetPlanCents: 32_500,
            freeToSpendCents: 20_000, budgetStatus: "close",
            upcoming: [CLIUpcoming(day: "2026-12-11", title: "Rent", amountCents: 150_000, kind: "bill"),
                       CLIUpcoming(day: "2026-12-14", title: "Card", amountCents: 4_000, kind: "cardPayment"),
                       CLIUpcoming(day: "2026-12-15", title: "Pay", amountCents: 210_000, kind: "income")],
            lastSyncWithIPhone: "2026-12-10T14:59:30Z")))
        #expect(value(out, "As of") == "Dec 10")
        #expect(value(out, "Budget status") == "Close")
        #expect(value(out, "Last iPhone sync") == "Just now")
        let rent = try #require(out.split(separator: "\n").first { $0.contains("Rent") })
        #expect(rent.hasPrefix("Tomorrow") && rent.contains("Bill"))
        #expect(out.contains("Card payment") && out.contains("Expected income"))
        #expect(out.split(separator: "\n").contains { $0.hasPrefix("Dec 14") })
    }

    @Test func transactionDaysLikeTheApp() throws {
        let out = table(.transactions(CLITransactions(
            demo: false, from: "2025-11-18", to: "2026-12-10", count: 2, matched: 2, truncated: false,
            spendingCents: -1_000, incomeCents: 0,
            transactions: [
                CLITransaction(id: "a", day: "2026-12-08", account: "Checking", accountID: "c", merchant: "Grocer",
                               name: "G", amountCents: -500, category: "Groceries", categoryID: "g", pending: false,
                               note: nil),
                CLITransaction(id: "b", day: "2025-12-31", account: "Checking", accountID: "c", merchant: "Shop",
                               name: "S", amountCents: -500, category: "Shopping", categoryID: "s", pending: false,
                               note: nil),
            ])))
        let rows = out.split(separator: "\n").map(String.init)
        #expect(rows.contains { $0.hasPrefix("Dec 8 ") && $0.contains("Grocer") })
        #expect(rows.contains { $0.hasPrefix("Dec 31, 2025") && $0.contains("Shop") })
        #expect(out.contains("2 matched from Nov 18, 2025 to Dec 10:"))
        #expect(!out.contains("2026-12"))
    }

    @Test func accountsBillsAndMonthsInWords() {
        let accounts = table(.accounts(CLIAccounts(demo: false, accounts: [
            CLIAccount(id: "1", name: "Everyday", institution: "Bank A", kind: "depository", subtype: "checking",
                       mask: nil, balanceCents: 100, availableCents: nil, limitCents: nil, currency: "USD",
                       includeInNetWorth: true, hidden: false, balanceAsOf: nil),
            CLIAccount(id: "2", name: "Travel", institution: "Bank B", kind: "credit", subtype: nil, mask: nil,
                       balanceCents: -100, availableCents: nil, limitCents: nil, currency: "USD",
                       includeInNetWorth: true, hidden: false, balanceAsOf: nil),
        ], assetsCents: 100, debtsCents: 100, netWorthCents: 0)))
        func kind(_ name: String) -> String? {
            accounts.split(separator: "\n").first { $0.hasPrefix(name) }.map { row in
                row.components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }[2]
            }
        }
        #expect(kind("Everyday") == "Bank" && kind("Travel") == "Credit card")
        #expect(!accounts.contains("depository"))

        let bills = table(.bills(CLIBills(demo: false, bills: [
            CLIBill(merchant: "Gas", category: "Household", cadence: "biweekly", typicalCents: 3_958,
                    nextDay: "2026-12-17", subscription: false, amountVaries: false),
            CLIBill(merchant: "Gym", category: "Fitness", cadence: "unknown", typicalCents: 2_000,
                    nextDay: "2026-12-11", subscription: true, amountVaries: false),
        ])))
        #expect(bills.contains("Every 2 weeks") && bills.contains("Dec 17"))
        #expect(bills.contains("Recurring") && bills.contains("Tomorrow"))
        #expect(!bills.contains("biweekly"))

        let spending = table(.spending(CLISpending(demo: false, month: "2026-11", by: "category", totalCents: 0,
                                                   previousTotalCents: 0, rows: [])))
        #expect(spending.hasPrefix("Spending by category, November 2026\n"))

        let cashflow = table(.cashflow(CLICashFlow(demo: false, months: [
            CLIMonthFlow(month: "2026-10", incomeCents: 0, spendingCents: 0, netCents: 0)])))
        #expect(cashflow.split(separator: "\n").contains { $0.hasPrefix("October 2026") })

        let networth = table(.networth(CLINetWorth(
            demo: false, netWorthCents: 0, checkingCents: 0, savingsCents: 0, cashCents: 0, investmentsCents: 0,
            owedCents: 0, change: CLINetWorthChange(range: "3m", startDay: "2026-09-09", startCents: 0, endCents: 100,
                                                    deltaCents: 100),
            history: [CLIDayValue(day: "2026-09-09", cents: 0)])))
        #expect(networth.contains("Over 3 months, since Sep 9: +$1.00"))
        #expect(networth.split(separator: "\n").contains { $0.hasPrefix("Sep 9 ") })

        let investments = table(.investments(CLIInvestments(demo: false, totalCents: 0, holdings: [],
                                                            returnPercent: 4.25, returnRange: "1y")))
        #expect(value(investments, "Return") == "+4.25% over 1 year")
        let allTime = table(.investments(CLIInvestments(demo: false, totalCents: 0, holdings: [],
                                                        returnPercent: -1, returnRange: "all")))
        #expect(value(allTime, "Return") == "-1.00% over all time")
    }

    @Test func answerNamesWhoAnswered() {
        func by(_ who: String) -> String? {
            let out = table(.answer(CLIAnswer(demo: false, question: "q", answer: "a", answeredBy: who, sources: [],
                                              followUps: [], exports: [], files: [], note: nil)))
            return out.split(separator: "\n").last.map(String.init)
        }
        #expect(by("apple") == "Answered by Apple Intelligence.")
        #expect(by("ollama:llama3.1:8b") == "Answered by Ollama (llama3.1:8b).")
        #expect(by("computed") == "Answered by computing from your data.")
        #expect(by("help") == "This is Finances' help text; the question wasn't answered.")
    }

    /// `cashCents` kept its name when it came to mean other assets, so the networth help says what it holds.
    @Test func netWorthHelpSaysWhatCashCentsHolds() {
        let help = CLIHelp.text(topic: "networth")
        #expect(help.contains("cashCents is other assets (manual assets and accounts of kind other)"))
    }

    /// The settings table shows words, so the settings help lists the codes `settings set` takes.
    @Test func settingsHelpListsTheCodes() {
        let help = CLIHelp.text(topic: "settings")
        #expect(help.contains("cli.unlock-for      5m, 1h, 8h, 24h, 7d, 14d, off"))
        #expect(help.contains("app.lock-after      1m, 5m, 15m, 30m, 1h"))
        #expect(help.contains("cli.save-questions  on, off"))
        #expect(help.contains("--no-color"))
    }

    /// A newer app may send a code this tool doesn't know yet: it's shown as it came, not dropped.
    @Test func unknownCodesShownAsTheyCame() {
        let out = table(status(syncMode: "bluetooth", engine: "someEngine"))
        #expect(value(out, "iPhone sync") == "bluetooth")
        #expect(value(out, "Engine") == "someEngine")
        let budget = table(.budget(CLIBudget(
            demo: false, month: "not-a-month", planCents: 0, spentCents: 0, billsDueCents: 0, freeToSpendCents: 0,
            safePerDayCents: 0, status: "brandNew", daysLeft: 1, lines: [])))
        #expect(value(budget, "Status") == "brandNew")
        #expect(value(budget, "Month") == "not-a-month")
    }

    // MARK: Colour

    static let codes = ["[0m", "[1m", "[2m", "[31m", "[32m", "[33m"]

    /// `text` with this tool's own colour codes taken out.
    private func uncoloured(_ text: String) -> String {
        var out = text
        for code in Self.codes { out = out.replacingOccurrences(of: "\u{1B}" + code, with: "") }
        return out
    }

    private static let hostile = CLIPayload.transactions(CLITransactions(
        demo: true, from: "2026-12-01", to: "2026-12-10", count: 1, matched: 1, truncated: false, spendingCents: 0,
        incomeCents: 0, transactions: [CLITransaction(
            id: "x", day: "2026-12-08", account: "\u{1B}[41mChecking", accountID: "c",
            merchant: "Shop\u{1B}]0;title\u{07}\u{9B}31m", name: "n", amountCents: 1_000, category: "\u{1B}[2J",
            categoryID: "c", pending: false, note: nil)]))

    @Test func noColourUnlessAsked() {
        for (type, payload) in CLISamples.payloads + [("hostile", Self.hostile)] {
            #expect(!table(payload).contains("\u{1B}"), "\(type)")
            #expect(!CLIFormat.render(payload, as: .table, locale: Self.en).contains("\u{1B}"), "\(type)")
        }
    }

    /// Colour adds this tool's codes and nothing else: take them out and the plain table is left, so columns still
    /// line up, and no escape from the data reaches the terminal.
    @Test func colourOnlyAddsItsOwnCodes() {
        for (type, payload) in CLISamples.payloads + [("hostile", Self.hostile)] {
            let coloured = table(payload, color: true)
            #expect(uncoloured(coloured) == table(payload), "\(type)")
            for piece in coloured.components(separatedBy: "\u{1B}").dropFirst() {
                #expect(Self.codes.contains { piece.hasPrefix($0) }, "\(type): \(piece.prefix(6))")
            }
        }
    }

    @Test func colourMarksWhatMatters() {
        let budget = table(.budget(CLIBudget(
            demo: false, month: "2026-12", planCents: 0, spentCents: 0, billsDueCents: 0, freeToSpendCents: 0,
            safePerDayCents: 0, status: "overPace", daysLeft: 1,
            lines: [CLIBudgetLine(category: "Dining", targetCents: 100, spentCents: 200, leftCents: -100,
                                  projectedCents: 300, status: "onTrack", roomPerDayCents: 0)])), color: true)
        #expect(budget.contains("\u{1B}[31mOver pace\u{1B}[0m"))
        #expect(budget.contains("\u{1B}[32mOn track\u{1B}[0m"))
        #expect(budget.contains("\u{1B}[31m-$1.00\u{1B}[0m"))
        #expect(budget.contains("\u{1B}[1mCategory"))

        let tx = table(CLISamples.payloads.first { $0.type == "transactions" }!.payload, color: true)
        #expect(tx.contains("\u{1B}[32m$3,000.00\u{1B}[0m"))
        #expect(!tx.contains("\u{1B}[32m-$12.50"))

        let answer = table(CLISamples.payloads.first { $0.type == "answer" }!.payload, color: true)
        #expect(answer.contains("\u{1B}[33mNote: One figure is a guess.\u{1B}[0m"))
        #expect(answer.contains("\u{1B}[2mAnswered by Apple Intelligence.\u{1B}[0m"))

        let demo = table(Self.hostile, color: true)
        #expect(demo.hasPrefix("\u{1B}[33mDemo data (Finances is showing its demo).\u{1B}[0m\n"))
    }

    @Test func colourOnlyOnATerminalThatWantsIt() {
        func wants(_ output: CLIOutput = .table, flag: Bool = false, env: [String: String] = ["TERM": "xterm-256color"],
                   terminal: Bool = true) -> Bool {
            CLIFormat.wantsColor(output: output, noColorFlag: flag, environment: env, stdoutIsTerminal: terminal)
        }
        #expect(wants())
        #expect(!wants(terminal: false))
        #expect(!wants(.json) && !wants(.csv))
        #expect(!wants(flag: true))
        #expect(!wants(env: ["TERM": "xterm", "NO_COLOR": "1"]))
        #expect(wants(env: ["TERM": "xterm", "NO_COLOR": ""]))
        #expect(!wants(env: ["TERM": "dumb"]))
        #expect(wants(env: [:]))
    }
}
