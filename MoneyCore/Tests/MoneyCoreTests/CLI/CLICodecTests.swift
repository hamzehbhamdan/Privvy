// The finances CLI's wire protocol: framing, size caps, every request and payload round trip, names and exit codes.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI codec")
struct CLICodecTests {
    /// Splits a frame the way a socket read would: `read(n)` hands back the next `n` bytes and records what was asked.
    final class Reader {
        var data: Data
        var asked: [Int] = []
        init(_ data: Data) { self.data = data }
        func read(_ n: Int) throws -> Data {
            asked.append(n)
            guard data.count >= n else { throw CLICodecError.truncated }
            let out = data.prefix(n)
            data = data.dropFirst(n)
            return Data(out)
        }
    }

    static let fullArgs = CLIArgs(
        month: "2026-11", from: "2026-11-01", to: "2026-11-30", limit: 50, all: true, category: "Food",
        merchant: "Trader Joe's", account: "Checking", minCents: -5_000, maxCents: 99_999_999_999, search: "coffee",
        by: "merchant", months: 6, history: "12m", question: "What did I spend?", engine: "ollama", newChat: true,
        wantFiles: true, key: "access", value: "read")

    @Test(arguments: CLIOp.allCases)
    func requestRoundTrip(_ op: CLIOp) throws {
        for args in [CLIArgs(), Self.fullArgs] {
            let request = CLIRequest(v: CLICodec.version, op: op, interactive: op == .unlock, args: args)
            let reader = Reader(try CLICodec.frame(request))
            let body = try CLICodec.readBody(cap: CLICodec.maxRequestBytes, reader.read)
            #expect(try CLICodec.request(from: body) == request)
            #expect(reader.data.isEmpty)
        }
    }

    @Test func requestWireShape() throws {
        let frame = try CLICodec.frame(CLIRequest(v: CLICodec.version, op: .settingsGet, interactive: false,
                                                  args: CLIArgs(key: "access")))
        #expect(String(decoding: frame.dropFirst(4), as: UTF8.self)
            == #"{"args":{"key":"access"},"interactive":false,"op":"settingsGet","v":2}"#)
        #expect(Array(frame.prefix(4)) == [0, 0, 0, UInt8(frame.count - 4)])
    }

    static let samples: [CLIPayload] = [
        .status(CLIStatus(profile: "test", demo: false, cliLocked: false, unlockedUntil: "2026-12-10T12:00:00Z",
                          access: "read", unlockFor: "24h", lockAfter: "5m", saveQuestions: false, syncMode: "nearby",
                          lastSyncWithIPhone: "2026-12-09T08:30:00Z", engine: "ollama:llama3")),
        .status(CLIStatus(profile: "real", demo: true, cliLocked: true, unlockedUntil: nil, access: "off",
                          unlockFor: "off", lockAfter: "never", saveQuestions: true, syncMode: "off",
                          lastSyncWithIPhone: nil, engine: "apple")),
        .summary(CLISummary(demo: false, asOf: "2026-12-09T09:00:00Z", netWorthCents: 12_345_678_901,
                            monthSpentCents: 123_456, budgetPlanCents: 300_000, freeToSpendCents: -4_200,
                            budgetStatus: "over",
                            upcoming: [CLIUpcoming(day: "2026-12-12", title: "Rent", amountCents: 150_000, kind: "bill")],
                            lastSyncWithIPhone: "2026-12-09T08:30:00Z")),
        .summary(CLISummary(demo: true, asOf: "2026-12-09T09:00:00Z", netWorthCents: 0, monthSpentCents: 0,
                            budgetPlanCents: nil, freeToSpendCents: nil, budgetStatus: nil, upcoming: [],
                            lastSyncWithIPhone: nil)),
        .accounts(CLIAccounts(
            demo: false,
            accounts: [CLIAccount(id: "a1", name: "Checking", institution: "Bank", kind: "depository",
                                  subtype: "checking", mask: "1234", balanceCents: 100_000, availableCents: 90_000,
                                  limitCents: nil, currency: "USD", includeInNetWorth: true, hidden: false,
                                  balanceAsOf: "2026-12-09T08:00:00Z")],
            assetsCents: 100_000, debtsCents: 0, netWorthCents: 100_000)),
        .transactions(CLITransactions(
            demo: false, from: "2026-11-01", to: "2026-11-30", count: 1, matched: 3, truncated: true, spendingCents: 450,
            incomeCents: 0,
            transactions: [CLITransaction(id: "t1", day: "2026-11-02", account: "Checking", accountID: "a1",
                                          merchant: "Cafe", name: "CAFE 123", amountCents: -450, category: "Food",
                                          categoryID: "food", pending: false, note: "with Sam")])),
        .spending(CLISpending(demo: false, month: "2026-11", by: "category", totalCents: 1_000, previousTotalCents: 800,
                              rows: [CLISpendingRow(key: "food", name: "Food", cents: 1_000, previousCents: 800,
                                                    changeCents: 200)])),
        .budget(CLIBudget(demo: false, month: "2026-11", planCents: 300_000, spentCents: 100_000, billsDueCents: 50_000,
                          freeToSpendCents: 150_000, safePerDayCents: 5_000, status: "onTrack", daysLeft: 12,
                          lines: [CLIBudgetLine(category: "Food", targetCents: 40_000, spentCents: 20_000,
                                                leftCents: 20_000, projectedCents: 38_000, status: "onTrack",
                                                roomPerDayCents: 1_600)])),
        .bills(CLIBills(demo: false, bills: [CLIBill(merchant: "Netflix", category: "Entertainment",
                                                     cadence: "monthly", typicalCents: 1_599, nextDay: "2026-12-20",
                                                     subscription: true, amountVaries: false),
                                             CLIBill(merchant: "Power", category: "Utilities", cadence: "monthly",
                                                     typicalCents: 8_000, nextDay: nil, subscription: false,
                                                     amountVaries: true)])),
        .networth(CLINetWorth(demo: false, netWorthCents: 500_000, checkingCents: 100_000, savingsCents: 200_000,
                              cashCents: 5_000, investmentsCents: 300_000, owedCents: 105_000,
                              change: CLINetWorthChange(range: "12m", startDay: "2025-12-09", startCents: 400_000,
                                                        endCents: 500_000, deltaCents: 100_000),
                              history: [CLIDayValue(day: "2025-12-09", cents: 400_000),
                                        CLIDayValue(day: "2026-12-09", cents: 500_000)])),
        .networth(CLINetWorth(demo: true, netWorthCents: 0, checkingCents: 0, savingsCents: 0, cashCents: 0,
                              investmentsCents: 0, owedCents: 0, change: nil, history: nil)),
        .cashflow(CLICashFlow(demo: false, months: [CLIMonthFlow(month: "2026-11", incomeCents: 500_000,
                                                                 spendingCents: 300_000, netCents: 200_000)])),
        .investments(CLIInvestments(
            demo: false, totalCents: 300_000,
            holdings: [CLIHolding(account: "Brokerage", ticker: "VTI", name: "Total Market", quantity: "10.123456789",
                                  priceCents: 25_000, valueCents: 253_086, costBasisCents: 200_000, gainCents: 53_086),
                       CLIHolding(account: "Brokerage", ticker: nil, name: "Private fund", quantity: "1",
                                  priceCents: nil, valueCents: 46_914, costBasisCents: nil, gainCents: nil)],
            returnPercent: 12.5, returnRange: "12m")),
        .answer(CLIAnswer(demo: false, question: "Q?", answer: "A.", answeredBy: "computed",
                          sources: [CLISource(title: "Spending", detail: "Nov", value: "$10")],
                          followUps: ["And October?"], exports: [CLIExportNote(title: "Food", format: "csv")],
                          files: [CLIExportFile(title: "Food", filename: "food.csv", csv: "a,b\n1,2\n")],
                          note: "A guess.")),
        .settings(CLISettings(access: "read", unlockFor: "24h", lockAfter: "5m", saveQuestions: false)),
        .unlocked(CLIUnlocked(unlockedUntil: "2026-12-10T12:00:00Z")),
        .unlocked(CLIUnlocked(unlockedUntil: nil)),
        .locked(CLILocked()),
    ]

    @Test func responseRoundTripEveryPayload() throws {
        for payload in Self.samples {
            let response = CLIResponse(v: CLICodec.version, op: .summary, data: payload, error: nil)
            let body = try CLICodec.readBody(cap: CLICodec.maxResponseBytes, Reader(try CLICodec.frame(response)).read)
            #expect(try CLICodec.response(from: body) == response)
        }
        // Every payload kind is covered, with the type names the wire uses.
        let types = try Self.samples.map { payload -> String in
            let response = CLIResponse(v: CLICodec.version, op: nil, data: payload, error: nil)
            let body = try CLICodec.frame(response).dropFirst(4)
            let object = try #require(try JSONSerialization.jsonObject(with: Data(body)) as? [String: Any])
            return try #require((object["data"] as? [String: Any])?["type"] as? String)
        }
        #expect(Set(types) == ["status", "summary", "accounts", "transactions", "spending", "budget", "bills",
                               "networth", "cashflow", "investments", "answer", "settings", "unlocked", "locked"])
    }

    @Test func payloadIsFlatWithATypeKey() throws {
        let response = CLIResponse(v: CLICodec.version, op: .lock, data: .locked(CLILocked()), error: nil)
        let frame = try CLICodec.frame(response)
        #expect(String(decoding: frame.dropFirst(4), as: UTF8.self)
            == #"{"data":{"type":"locked"},"op":"lock","v":2}"#)
        let unlocked = try CLICodec.frame(CLIResponse(v: CLICodec.version, op: .unlock,
                                                      data: .unlocked(CLIUnlocked(unlockedUntil: "2026-12-10T12:00:00Z")),
                                                      error: nil))
        #expect(String(decoding: unlocked.dropFirst(4), as: UTF8.self)
            == #"{"data":{"type":"unlocked","unlockedUntil":"2026-12-10T12:00:00Z"},"op":"unlock","v":2}"#)
    }

    @Test func errorShape() throws {
        let response = CLIResponse(v: CLICodec.version, op: .summary, data: nil,
                                   error: CLIError(kind: .locked, message: "m"))
        let frame = try CLICodec.frame(response)
        let text = String(decoding: frame.dropFirst(4), as: UTF8.self)
        #expect(text.contains(#""kind":"locked""#))
        #expect(text == #"{"error":{"kind":"locked","message":"m"},"op":"summary","v":2}"#)
        #expect(try CLICodec.response(from: Data(frame.dropFirst(4))) == response)
        // The dashed raw values survive a round trip.
        let notAllowed = CLIResponse(v: CLICodec.version, op: nil, data: nil,
                                     error: CLIError(kind: .notAllowed, message: "x"))
        let body = Data(try CLICodec.frame(notAllowed).dropFirst(4))
        #expect(String(decoding: body, as: UTF8.self).contains(#""kind":"not-allowed""#))
        #expect(try CLICodec.response(from: body) == notAllowed)
    }

    @Test func requestCapCheckedBeforeBody() throws {
        let over = CLICodec.maxRequestBytes + 1
        #expect(over == 65_537)
        let header = Data([0, UInt8(over >> 16 & 0xFF), UInt8(over >> 8 & 0xFF), UInt8(over & 0xFF)])
        let reader = Reader(header + Data(repeating: 0x20, count: 16))
        #expect(throws: CLICodecError.badLength(65_537)) {
            try CLICodec.readBody(cap: CLICodec.maxRequestBytes, reader.read)
        }
        #expect(reader.asked == [CLICodec.headerBytes])
    }

    @Test func responseCapIs16MiB() throws {
        #expect(CLICodec.maxResponseBytes == 16 * 1_024 * 1_024)
        func header(_ n: Int) -> Data { Data([UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]) }
        let cap = CLICodec.maxResponseBytes
        #expect(try CLICodec.bodyLength(header: header(cap), cap: cap) == cap)
        #expect(throws: CLICodecError.badLength(cap + 1)) { try CLICodec.bodyLength(header: header(cap + 1), cap: cap) }
        // A request-sized cap still refuses what a response may carry.
        #expect(throws: CLICodecError.badLength(70_000)) {
            try CLICodec.bodyLength(header: header(70_000), cap: CLICodec.maxRequestBytes)
        }
        #expect(throws: CLICodecError.badLength(0)) { try CLICodec.bodyLength(header: header(0), cap: cap) }
        #expect(throws: CLICodecError.truncated) { try CLICodec.bodyLength(header: Data([0, 0, 1]), cap: cap) }
    }

    @Test func frameRefusesAnOversizeRequest() throws {
        let request = CLIRequest(v: CLICodec.version, op: .ask, interactive: false,
                                 args: CLIArgs(question: String(repeating: "x", count: CLICodec.maxRequestBytes)))
        #expect(throws: CLICodecError.badLength(try JSONEncoder().encode(request).count)) {
            try CLICodec.frame(request)
        }
    }

    @Test func fitsIsWhetherTheFrameCanBeMade() throws {
        let short = CLIRequest(v: CLICodec.version, op: .ask, interactive: false, args: CLIArgs(question: "hi"))
        #expect(CLICodec.fits(short))
        let long = CLIRequest(v: CLICodec.version, op: .ask, interactive: false,
                              args: CLIArgs(question: String(repeating: "x", count: CLICodec.maxRequestBytes)))
        #expect(!CLICodec.fits(long))
        // Right at the cap: the body may be exactly `maxRequestBytes` long, not one byte more.
        let empty = try JSONEncoder().encode(CLIRequest(v: CLICodec.version, op: .ask, interactive: false,
                                                        args: CLIArgs(question: ""))).count
        let room = CLICodec.maxRequestBytes - empty
        func asking(_ n: Int) -> CLIRequest {
            CLIRequest(v: CLICodec.version, op: .ask, interactive: false,
                       args: CLIArgs(question: String(repeating: "x", count: n)))
        }
        #expect(CLICodec.fits(asking(room)))
        #expect(!CLICodec.fits(asking(room + 1)))
    }

    @Test func truncatedFrameIsRefused() throws {
        let frame = try CLICodec.frame(CLIRequest(v: CLICodec.version, op: .status, interactive: false,
                                                  args: CLIArgs()))
        #expect(throws: CLICodecError.truncated) {
            try CLICodec.readBody(cap: CLICodec.maxRequestBytes, Reader(frame.dropLast()).read)
        }
    }

    @Test func unknownOpRejected() throws {
        let body = Data(#"{"v":2,"op":"delete","interactive":false,"args":{}}"#.utf8)
        #expect(throws: CLICodecError.unknownRequest("delete")) { try CLICodec.request(from: body) }
        #expect(throws: CLICodecError.unknownResponse("delete")) {
            try CLICodec.response(from: Data(#"{"v":2,"op":"delete"}"#.utf8))
        }
    }

    @Test func otherVersionRejected() throws {
        // The version is looked at before anything else, even an op this build doesn't know.
        #expect(throws: CLICodecError.unsupportedVersion(3)) {
            try CLICodec.request(from: Data(#"{"v":3,"op":"delete"}"#.utf8))
        }
        #expect(throws: CLICodecError.unsupportedVersion(3)) {
            try CLICodec.response(from: Data(#"{"v":3,"data":{"type":"nope"}}"#.utf8))
        }
    }

    /// Version 2 brought the cancel frame: a `finances` from before it, which can't send one, isn't talked to.
    @Test func versionTwoRequired() throws {
        #expect(CLICodec.version == 2)
        #expect(throws: CLICodecError.unsupportedVersion(1)) {
            try CLICodec.request(from: Data(#"{"args":{},"interactive":false,"op":"status","v":1}"#.utf8))
        }
        #expect(throws: CLICodecError.unsupportedVersion(1)) {
            try CLICodec.response(from: Data(#"{"op":"status","v":1}"#.utf8))
        }
        let cancel = try CLICodec.frame(CLIRequest(v: CLICodec.version, op: .cancel, interactive: false,
                                                   args: CLIArgs()))
        #expect(String(decoding: cancel.dropFirst(4), as: UTF8.self)
            == #"{"args":{},"interactive":false,"op":"cancel","v":2}"#)
    }

    @Test func junkIsMalformed() throws {
        #expect(throws: CLICodecError.malformed) { try CLICodec.request(from: Data("status".utf8)) }
        #expect(throws: CLICodecError.malformed) { try CLICodec.request(from: Data(#"{"v":2,"op":"status"}"#.utf8)) }
        #expect(throws: CLICodecError.malformed) {
            try CLICodec.response(from: Data(#"{"v":2,"data":{"type":"nope"}}"#.utf8))
        }
    }

    @Test func socketPathFitsSunPath() {
        let container = URL(fileURLWithPath: "/Users/someone/Library/Group Containers/\(CLINames.group)")
        let real = CLINames.socketPath(container: container, testProfile: false)
        let test = CLINames.socketPath(container: container, testProfile: true)
        #expect(real?.hasSuffix("/ABCDE12345.com.example.money.cli/finances.sock") == true)
        #expect(test?.hasSuffix("/ABCDE12345.com.example.money.cli/finances-test.sock") == true)
        #expect((real?.utf8.count ?? 999) <= CLINames.maxSocketPathBytes)
        #expect((test?.utf8.count ?? 999) <= CLINames.maxSocketPathBytes)
        let long = URL(fileURLWithPath: "/" + String(repeating: "x", count: 100))
        #expect(CLINames.socketPath(container: long, testProfile: false) == nil)
        #expect(CLINames.socketPath(container: long, testProfile: true) == nil)
    }

    @Test func testAndRealSocketsDiffer() {
        #expect(CLINames.socketName(testProfile: true) == "finances-test.sock")
        #expect(CLINames.socketName(testProfile: false) == "finances.sock")
    }

    @Test func namesAreExact() {
        #expect(CLINames.teamID == "ABCDE12345")
        #expect(CLINames.appIdentifier == "com.example.money.mac")
        #expect(CLINames.cliIdentifier == "com.example.money.cli")
        #expect(CLINames.group == "ABCDE12345.com.example.money.cli")
        #expect(CLINames.maxSocketPathBytes == 103)
    }

    @Test func requirementNamesTeamAndIdentifier() {
        #expect(CLINames.requirement(identifier: CLINames.cliIdentifier)
            == #"anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345" and identifier "com.example.money.cli""#)
    }

    @Test func exitCodes() {
        let table: [(CLIErrorKind, Int32)] = [(.usage, 2), (.locked, 3), (.notAllowed, 4), (.unavailable, 5),
                                              (.appUpdated, 6), (.busy, 7), (.other, 1)]
        for (kind, code) in table { #expect(kind.exitCode == code) }
        #expect(table.count == 7)
    }

    @Test func opFlags() {
        #expect(CLIOp.allCases.filter(\.isElevated) == [.settingsSet])
        #expect(CLIOp.allCases.filter { !$0.needsUnlock } == [.status, .unlock, .lock, .cancel])
        #expect(CLIOp.allCases.count == 16)
    }

    /// The tool asks again with a Touch ID prompt only after the plain "locked" refusal, never after a lock that came
    /// while the app was answering, or a Touch ID that wasn't confirmed.
    @Test func onlyThePlainLockedRefusalMayBeAskedAgain() {
        #expect(CLIError.lockedMessage == "Finances is locked. Run `finances unlock` and touch the sensor.")
        #expect(CLIError.lockedWhileAnsweringMessage == "Finances was locked while answering.")
        #expect(CLIError(kind: .locked, message: CLIError.lockedMessage).mayAskForTouchID)
        #expect(!CLIError(kind: .locked, message: CLIError.lockedWhileAnsweringMessage).mayAskForTouchID)
        #expect(!CLIError(kind: .locked, message: "Touch ID wasn't confirmed.").mayAskForTouchID)
        #expect(!CLIError(kind: .notAllowed, message: CLIError.lockedMessage).mayAskForTouchID)
    }
}
