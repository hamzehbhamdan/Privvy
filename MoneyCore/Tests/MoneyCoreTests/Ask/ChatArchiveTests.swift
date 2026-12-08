import Foundation
import Testing
@testable import MoneyCore

@Suite("Ask chat history")
struct ChatArchiveTests {
    struct Line: Codable, Sendable, Equatable {
        var question: String
        var answer: String
    }

    typealias Archive = ChatArchive<Line>

    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    func chat(_ title: String, _ updated: Date, id: UUID = UUID(), answer: String = "") -> SavedChat<Line> {
        SavedChat(id: id, title: title, started: updated, updated: updated, messages: [Line(question: title, answer: answer)])
    }

    @Test func newestFirstAndSavingAgainMovesItUp() {
        let a = UUID()
        var archive = Archive()
        archive.save(chat("Coffee", date(2026, 12, 1), id: a))
        archive.save(chat("Rent", date(2026, 12, 3)))
        archive.save(chat("Gas", date(2026, 12, 2)))
        #expect(archive.chats.map(\.title) == ["Rent", "Gas", "Coffee"])
        // A follow-up in the coffee chat replaces it, now newest.
        archive.save(chat("Coffee", date(2026, 12, 4), id: a, answer: "You spent $4.50."))
        #expect(archive.chats.map(\.title) == ["Coffee", "Rent", "Gas"])
        #expect(archive.chats.count == 3)
        #expect(archive.chat(a)?.messages.first?.answer == "You spent $4.50.")
        archive.remove(a)
        #expect(archive.chats.map(\.title) == ["Rent", "Gas"])
        archive.removeAll()
        #expect(archive.isEmpty)
    }

    @Test func keepsOnlyTheNewestChats() {
        var archive = Archive()
        for i in 0..<(Archive.limit + 5) { archive.save(chat("Q\(i)", date(2026, 1, 1).addingTimeInterval(Double(i) * 60))) }
        #expect(archive.chats.count == Archive.limit)
        #expect(archive.chats.first?.title == "Q\(Archive.limit + 4)")
        #expect(!archive.chats.contains { $0.title == "Q0" })
    }

    @Test func roundTripsAndRefusesOtherVersions() throws {
        var archive = Archive()
        // A time with a fraction of a second, as a real chat has, comes back exactly.
        archive.save(chat("How much on coffee?", date(2026, 12, 8).addingTimeInterval(0.123456), answer: "You spent $127.61."))
        let data = try archive.encoded()
        #expect(Archive.decoded(data) == archive)
        let other = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"version\":1", with: "\"version\":9")
        #expect(Archive.decoded(Data(other.utf8)) == nil)
        #expect(Archive.decoded(Data("not json".utf8)) == nil)
    }

    @Test func savesToAFileAndRemovesItWhenEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ask-history.json")
        #expect(Archive.read(from: url)?.isEmpty == true)
        var archive = Archive()
        archive.save(chat("Coffee", date(2026, 12, 8), answer: "You spent $4.50."))
        try archive.write(to: url)
        #expect(Archive.read(from: url) == archive)
        // Kept out of backups, and still after it's written again.
        try archive.write(to: url)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // A file that's there but can't be opened (locked) isn't mistaken for no history.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        #expect(Archive.read(from: url) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        archive.removeAll()
        try archive.write(to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // Something that isn't a history reads as none.
        try Data("garbage".utf8).write(to: url)
        #expect(Archive.read(from: url)?.isEmpty == true)
    }

    @Test func titlesAreTheFirstQuestionCutAtAWord() {
        #expect(Archive.title(for: "  How much did I spend on coffee?  ") == "How much did I spend on coffee?")
        let long = "How much did I spend on groceries and eating out over the last three months compared to the year before?"
        let title = Archive.title(for: long)
        #expect(title.hasSuffix("…"))
        #expect(title.count <= 61)
        #expect(long.hasPrefix(String(title.dropLast())))
        #expect(Archive.title(for: String(repeating: "x", count: 80)).count == 61)
    }

    @Test func searchLooksAtTitlesAndAnswers() {
        var archive = Archive()
        archive.save(chat("Coffee last month", date(2026, 12, 1), answer: "You spent $127.61 at Café Rio and Starbucks."))
        archive.save(chat("Net worth", date(2026, 12, 2), answer: "Your net worth is $108,588.95."))
        let text: (Line) -> String = { $0.question + "\n" + $0.answer }
        #expect(archive.matching("starbucks", text: text).map(\.title) == ["Coffee last month"])
        #expect(archive.matching("cafe rio", text: text).map(\.title) == ["Coffee last month"])
        #expect(archive.matching("net 108", text: text).map(\.title) == ["Net worth"])
        #expect(archive.matching("  ", text: text).count == 2)
        #expect(archive.matching("rent", text: text).isEmpty)
    }

    @Test func groupsByHowLongAgo() {
        let now = date(2026, 12, 8, 15)
        let chats = [
            chat("a", date(2026, 12, 8, 9)),
            chat("b", date(2026, 12, 7)),
            chat("c", date(2026, 12, 3)),
            chat("d", date(2026, 11, 20)),
            chat("e", date(2026, 10, 2)),
            chat("f", date(2025, 10, 2)),
        ]
        let sections = Archive.sections(chats, now: now, calendar: calendar)
        #expect(sections.map(\.chats.count) == [1, 1, 1, 1, 1, 1])
        #expect(Array(sections.map(\.title).prefix(4)) == ["Today", "Yesterday", "Previous 7 Days", "Previous 30 Days"])
        // Older ones by month; another year's month says the year.
        #expect(!sections[4].title.contains("2026"))
        #expect(sections[5].title.contains("2025"))
        // Same group, one section.
        #expect(Archive.sections([chat("a", date(2026, 12, 8, 14)), chat("b", date(2026, 12, 8, 9))], now: now, calendar: calendar).count == 1)
    }
}
