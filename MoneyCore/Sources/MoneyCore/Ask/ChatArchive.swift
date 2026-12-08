import Foundation

/// One saved Ask chat. The app defines the message; this keeps when it happened and what to call it.
public struct SavedChat<Message: Codable & Sendable & Equatable>: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The first question, shortened (`ChatArchive.title(for:)`).
    public var title: String
    public var started: Date
    /// When the last answer came in. The list is ordered by this.
    public var updated: Date
    public var messages: [Message]

    public init(id: UUID, title: String, started: Date, updated: Date, messages: [Message]) {
        self.id = id
        self.title = title
        self.started = started
        self.updated = updated
        self.messages = messages
    }
}

/// Ask's chat history: kept in one file on this device only, never synced or put in a backup. Newest first, at most
/// `limit` chats (the oldest go first).
public struct ChatArchive<Message: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    /// A file written in another format is ignored rather than misread.
    public static var currentVersion: Int { 1 }
    public static var limit: Int { 200 }

    public private(set) var version: Int
    public private(set) var chats: [SavedChat<Message>]

    public init(chats: [SavedChat<Message>] = []) {
        version = Self.currentVersion
        self.chats = []
        for chat in chats { save(chat) }
    }

    public var isEmpty: Bool { chats.isEmpty }

    /// Adds the chat, or replaces the saved one with the same id, and moves it to the top.
    public mutating func save(_ chat: SavedChat<Message>) {
        chats.removeAll { $0.id == chat.id }
        let i = chats.firstIndex { $0.updated < chat.updated } ?? chats.endIndex
        chats.insert(chat, at: i)
        if chats.count > Self.limit { chats.removeLast(chats.count - Self.limit) }
    }

    public mutating func remove(_ id: UUID) { chats.removeAll { $0.id == id } }
    public mutating func removeAll() { chats.removeAll() }

    public func chat(_ id: UUID) -> SavedChat<Message>? { chats.first { $0.id == id } }

    // MARK: Reading and writing

    /// Dates are kept exactly (not cut to the second), so a chat reads back just as it was saved.
    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// Nil when the data isn't a chat history this version can read.
    public static func decoded(_ data: Data) -> ChatArchive? {
        guard let archive = try? JSONDecoder().decode(ChatArchive.self, from: data), archive.version == currentVersion else { return nil }
        return archive
    }

    /// The history saved at `url`: empty when there's none or it isn't a history this version can read. Nil when the
    /// file is there but can't be opened yet (it's protected while the device is locked), so it isn't written over.
    public static func read(from url: URL) -> ChatArchive? {
        do {
            return decoded(try Data(contentsOf: url)) ?? ChatArchive()
        } catch {
            return FileManager.default.fileExists(atPath: url.path) ? nil : ChatArchive()
        }
    }

    /// Saves to `url` as a `privateFile` (readable only while an iPhone is unlocked) and left out of iCloud, device
    /// and Time Machine backups. An empty history removes the file.
    public func write(to url: URL) throws {
        if isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try encoded().write(to: url, options: .privateFile)
        // An atomic write puts a new file in place, so this is set again every time.
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    // MARK: Showing it

    /// A chat's name: its first question, cut at a word to about 60 characters.
    public static func title(for question: String) -> String {
        let words = question.split(whereSeparator: \.isWhitespace)
        var title = ""
        for w in words {
            let next = title.isEmpty ? String(w) : title + " " + w
            if next.count > 60 { return title.isEmpty ? String(next.prefix(60)) + "…" : title + "…" }
            title = next
        }
        return title
    }

    /// Chats whose title or text (`text` gives a message's words) contains every word of `query`, ignoring case and
    /// accents. All of them for an empty query.
    public func matching(_ query: String, text: (Message) -> String) -> [SavedChat<Message>] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return chats }
        return chats.filter { chat in
            let all = ([chat.title] + chat.messages.map(text)).joined(separator: "\n")
            return words.allSatisfy { all.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    public struct Section: Sendable, Equatable {
        public var title: String
        public var chats: [SavedChat<Message>]
    }

    /// `chats` grouped the way chat lists usually are: Today, Yesterday, Previous 7 Days, Previous 30 Days, then by
    /// month ("October", or "October 2025" for another year). Keeps their order.
    public static func sections(_ chats: [SavedChat<Message>], now: Date, calendar: Calendar = .current) -> [Section] {
        let today = calendar.startOfDay(for: now)
        func group(_ date: Date) -> String {
            let day = calendar.startOfDay(for: date)
            let ago = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            switch ago {
            case ...0: return "Today"
            case 1: return "Yesterday"
            case 2...7: return "Previous 7 Days"
            case 8...30: return "Previous 30 Days"
            default:
                let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
                let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
                return sameYear ? date.formatted(style.month(.wide)) : date.formatted(style.month(.wide).year())
            }
        }
        var out: [Section] = []
        for chat in chats {
            let title = group(chat.updated)
            if out.last?.title == title { out[out.count - 1].chats.append(chat) } else { out.append(Section(title: title, chats: [chat])) }
        }
        return out
    }
}
