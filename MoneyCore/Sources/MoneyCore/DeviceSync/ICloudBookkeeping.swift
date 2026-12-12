import CloudKit
import Foundation

/// What the transport keeps about the zone between launches (`-upload.bin`, version 2). Nothing in it is secret: record
/// names are lowercase hex (group and device IDs, never an engine ID or a name, but for v1 names kept only to delete
/// them), and system fields are CloudKit's ID and change tag.
struct ICloudUploadLedger: Codable, Sendable, Equatable {
    static let formatVersion = 2

    /// The generation of this device's last sealed bundle. Only grows (`nextGeneration`), across wipes too.
    var generation: UInt64 = 0
    var zoneReady = false
    /// This device's own records as the server last confirmed them: record name to system fields (ID and change tag),
    /// so the next save of that name updates the server's copy instead of colliding with it.
    var systemFields: [String: Data] = [:]
    /// The group device IDs (hex) this device uploaded bundles as: manifests and chunks under them are its own, never
    /// kept in the inbox.
    var ownDevices: Set<String> = []
    /// Every record name in the zone as last known: fetched, saved or deleted by this device. Names only. A full fetch
    /// replaces it with what that fetch saw, so a record deleted while this device wasn't fetching is gone from it.
    var serverNames: Set<String> = []

    init(generation: UInt64 = 0) { self.generation = generation }

    /// Milliseconds since 1970, or one more than the last, whichever is greater.
    func nextGeneration(now: Date) -> UInt64 {
        max(generation + 1, UInt64(max(0, (now.timeIntervalSince1970 * 1000).rounded(.down))))
    }

    /// The v1 records the zone is known to hold, by name (`ICloudChunks.legacyOwner`): each one is to be deleted.
    func v1Names() -> Set<String> {
        serverNames.filter { ICloudChunks.legacyOwner(ofRecordName: $0) != nil }
    }

    /// This device's manifest and chunk records (v2, under any of its own device IDs), by name.
    func ownBundleNames() -> Set<String> {
        Set(serverNames.union(systemFields.keys).filter { name in
            switch ICloudRecords2.parse(name: name) {
            case .manifest(_, let d)?, .chunk(_, let d, _)?: ownDevices.contains(d)
            default: false
            }
        })
    }
}

extension ICloudUploadLedger {
    /// Version 2 decodes strictly on its version, leniently on the rest. A v1 ledger (no version) or another version
    /// throws, so the transport starts over from a full fetch, keeping only the generation (`ICloudBooks.startup`).
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        guard try container.decodeIfPresent(Int.self, forKey: .version) == Self.formatVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "not version 2")
        }
        generation = try container.decodeIfPresent(UInt64.self, forKey: .generation) ?? 0
        zoneReady = try container.decodeIfPresent(Bool.self, forKey: .zoneReady) ?? false
        systemFields = try container.decodeIfPresent([String: Data].self, forKey: .systemFields) ?? [:]
        ownDevices = try container.decodeIfPresent(Set<String>.self, forKey: .ownDevices) ?? []
        serverNames = try container.decodeIfPresent(Set<String>.self, forKey: .serverNames) ?? []
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.formatVersion, forKey: .version)
        try container.encode(generation, forKey: .generation)
        try container.encode(zoneReady, forKey: .zoneReady)
        try container.encode(systemFields, forKey: .systemFields)
        try container.encode(ownDevices, forKey: .ownDevices)
        try container.encode(serverNames, forKey: .serverNames)
    }

    private enum CodingKeys: String, CodingKey { case version, generation, zoneReady, systemFields, ownDevices, serverNames }

    /// Reads just the generation of a ledger file that doesn't decode as version 2 (a v1 one), so starting over keeps it.
    static func generation(inUndecodable data: Data) -> UInt64? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let n = plist["generation"] as? NSNumber, n.int64Value >= 0 else { return nil }
        return UInt64(n.int64Value)
    }
}

/// Everything the transport keeps in memory, and which of it is on disk.
struct ICloudBooks: Sendable {
    var ledger = ICloudUploadLedger()
    var inbox = ICloudInbox2()
    /// False until the running engine finished a fetch (so it has checked the iCloud account): nothing is listed
    /// before.
    private(set) var deliveryOpen = false
    /// Whether the inbox as held is on disk: the engine state, whose change token moves past every record fetched, is
    /// saved only then.
    private(set) var inboxOnDisk = true
    /// The engine started with no saved state, so its first fetch reads the whole zone.
    private(set) var fullFetchPending = false
    /// A full fetch finished and the caller hasn't taken that news yet (`takeFullFetch`).
    private(set) var fullFetchDone = false
    /// The names a pending full fetch saw so far.
    private(set) var seen: Set<String> = []
    /// The groups (hex) whose epoch record a fetch, a confirmed save or a look-up reported since the last fetch began
    /// or this device's last upload: true there, false deleted. In memory only: a launch starts with none. When its
    /// change token expires, CKSyncEngine fetches the zone again from the start on its own, and that fetch reports no
    /// deletions: a record deleted meanwhile is only not reported. So before anything goes into a group not heard of,
    /// its epoch record is looked up by ID (`ICloudTransport.lookUpEpochRecord`).
    private(set) var epochHeard: [String: Bool] = [:]

    /// Decides from the files read whether the transport may start. Any file there but unreadable now (an iPhone not
    /// unlocked since it started) means wait: nothing starts and nothing is deleted. A file that doesn't decode (damaged,
    /// or the v1 ledger) means start over from nothing but the generation, with a full fetch.
    static func startup<State>(ledger: ICloudFileRead<ICloudUploadLedger>, inbox: ICloudFileRead<ICloudInbox2>,
                               engineState: ICloudFileRead<State>,
                               keptGeneration: UInt64? = nil) -> ICloudStartup<State> {
        if ledger.isUnavailable || inbox.isUnavailable || engineState.isUnavailable { return .wait }
        var books = ICloudBooks()
        if ledger.isCorrupt || inbox.isCorrupt || engineState.isCorrupt {
            books.ledger.generation = ledger.value?.generation ?? keptGeneration ?? 0
            books.inbox = inbox.value?.keepingMarksOnly() ?? ICloudInbox2()
            return .start(books: books, engineState: nil, startedOver: true)
        }
        books.ledger = ledger.value ?? ICloudUploadLedger()
        books.inbox = inbox.value ?? ICloudInbox2()
        // With no saved engine state the first fetch reads the whole zone, and what it doesn't see is gone. A missing
        // ledger or inbox next to a saved engine state (whose change token is past what they held) is read the same way:
        // an incremental fetch would never bring back the names and pieces they held.
        let fresh = engineState.value == nil || ledger.value == nil || inbox.value == nil
        return .start(books: books, engineState: fresh ? nil : engineState.value, startedOver: false)
    }

    /// The recovery seals of every group in the inbox, once deliveries are open.
    func recoverySeals() -> [Data] {
        guard deliveryOpen else { return [] }
        return inbox.ready().compactMap { if case .recovery(let d) = $0 { return d }; return nil }
    }

    mutating func engineStarted(fresh: Bool) {
        deliveryOpen = false
        fullFetchPending = fresh
        seen = []
    }

    /// A record of the zone came in (or this device saved one): known from now on.
    mutating func saw(_ name: String) {
        ledger.serverNames.insert(name)
        if fullFetchPending { seen.insert(name) }
        heard(name, there: true)
    }

    /// A record of the zone was deleted.
    mutating func gone(_ name: String) {
        ledger.serverNames.remove(name)
        ledger.systemFields[name] = nil
        seen.remove(name)
        inbox.remove(recordName: name)
        heard(name, there: false)
    }

    private mutating func heard(_ name: String, there: Bool) {
        if case .epoch(let group)? = ICloudRecords2.parse(name: name) { epochHeard[group] = there }
    }

    /// A fetch begins: what the epoch records are is heard again from it.
    mutating func fetchStarting() { epochHeard = [:] }

    /// This device uploads a bundle: the next thing it puts in a group checks the group's epoch record again.
    mutating func uploading() { epochHeard = [:] }

    /// Whether the zone holds `group`'s epoch record: unknown until a fetch finished since the engine started, or since
    /// a sign-out or reset forgot everything (a deleted zone opens delivery on purpose: then it's known to be absent).
    func epochPresence(ofGroup group: String) -> EpochRecordPresence {
        guard deliveryOpen else { return .unknown }
        return ledger.serverNames.contains(ICloudRecords2.epochPrefix + group) ? .there : .absent
    }

    /// The engine finished a fetch. After a full one, every name it didn't see (nor this device saved meanwhile) is
    /// gone from the zone: dropped from the names and the inbox.
    mutating func fetchFinished() {
        deliveryOpen = true
        guard fullFetchPending else { return }
        for name in ledger.serverNames.subtracting(seen) {
            ledger.serverNames.remove(name)
            ledger.systemFields[name] = nil
        }
        for name in inbox.pieces.keys where !seen.contains(name) { inbox.remove(recordName: name) }
        fullFetchPending = false
        fullFetchDone = true
        seen = []
    }

    /// Whether a full fetch finished since this was last asked.
    mutating func takeFullFetch() -> Bool {
        defer { fullFetchDone = false }
        return fullFetchDone
    }

    mutating func inboxWritten(_ succeeded: Bool) { inboxOnDisk = succeeded }

    var engineStateMaySave: Bool { inboxOnDisk }

    /// After a sign-out, an account switch or a deleted zone: nothing is kept but the generation, which only grows, and
    /// the rollback marks, which never go down. The next engine starts with a full fetch.
    mutating func forgetAll() {
        let generation = ledger.generation
        let marks = inbox.keepingMarksOnly()
        self = ICloudBooks()
        ledger.generation = generation
        inbox = marks
    }
}

enum ICloudStartup<State> {
    case wait
    case start(books: ICloudBooks, engineState: State?, startedOver: Bool)
}

/// The result of reading the files at engine start, with what each read found, for the log (kinds and codes only).
struct ICloudOpening<State> {
    var startup: ICloudStartup<State>
    var ledger: (kind: String, code: Int)
    var inbox: (kind: String, code: Int)
    var engineState: (kind: String, code: Int)
}

/// The rules for sending this device's records, pure so they're tested without CloudKit.
enum ICloudSending {
    /// How many times a record CKSyncEngine dropped after a failure it doesn't retry is queued again for one upload.
    static let maxFailures = 3

    /// A manifest goes only in a batch that holds every unsaved chunk of the same upload, so the other device never
    /// sees a manifest whose chunks aren't all there. Every record of a batch comes from one snapshot of the upload.
    static func manifestMayGo(unsavedChunks: Set<String>, batch: Set<String>) -> Bool {
        unsavedChunks.isSubset(of: batch)
    }

    /// The unsaved records that are no longer pending (CKSyncEngine dropped them after a failure it doesn't retry),
    /// unless they failed too often.
    static func savesToRequeue(unsaved: Set<String>, pendingSaves: Set<String>, failures: [String: Int]) -> Set<String> {
        unsaved.subtracting(pendingSaves).filter { (failures[$0] ?? 0) < maxFailures }
    }
}

/// The deletes whose send failed for good (final review, I1). CKSyncEngine drops a pending delete after a failure it
/// doesn't retry, so "no longer pending" alone would count it as done: a delete is confirmed only if it's no longer
/// pending and its last send didn't fail for good. Names only (lowercase hex record names), never record contents.
struct ICloudFailedDeletes: Sendable {
    /// What a failed delete's code means.
    enum Outcome: Equatable {
        /// The record, or its zone, isn't there: the delete's job is done.
        case gone
        /// CKSyncEngine keeps the delete pending and sends it again.
        case retried
        /// Dropped: the delete didn't happen.
        case failed
    }

    /// The codes CKSyncEngine keeps pending and retries by itself.
    static let retriedCodes: Set<CKError.Code> = [.networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                                                  .notAuthenticated, .operationCancelled, .requestRateLimited,
                                                  .batchRequestFailed]

    private(set) var names: Set<String> = []

    /// These names are about to be asked again: an earlier failure no longer speaks for them.
    mutating func asking(_ asked: Set<String>) { names.subtract(asked) }

    /// A send failed for `name` with `code`: what it means, kept if it failed for good.
    mutating func failed(_ name: String, code: CKError.Code) -> Outcome {
        switch code {
        case .unknownItem, .zoneNotFound: return .gone
        case _ where Self.retriedCodes.contains(code): return .retried
        default:
            names.insert(name)
            return .failed
        }
    }

    /// A send deleted `name`.
    mutating func deleted(_ name: String) { names.remove(name) }

    /// The deletes asked for are confirmed: none is pending (`pendingLeft`), and none failed for good.
    func confirms(_ asked: Set<String>, pendingLeft: Int) -> Bool {
        pendingLeft == 0 && names.isDisjoint(with: asked)
    }
}

/// One file as read.
enum ICloudFileRead<Value> {
    case missing
    /// There, but can't be read now (an iPhone not unlocked since it started).
    case unavailable(code: Int)
    /// Read, but doesn't decode.
    case corrupt(code: Int)
    case loaded(Value)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }

    var isCorrupt: Bool {
        if case .corrupt = self { return true }
        return false
    }

    var kind: String {
        switch self {
        case .missing: "missing"
        case .unavailable: "unavailable"
        case .corrupt: "corrupt"
        case .loaded: "loaded"
        }
    }

    var code: Int? {
        switch self {
        case .unavailable(let code), .corrupt(let code): code
        case .missing, .loaded: nil
        }
    }
}

extension ICloudFileRead: Sendable where Value: Sendable {}

/// The transport's files: binary plists with the store's protection class, excluded from backup.
enum ICloudFiles {
    static func save<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(value)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> ICloudFileRead<T> {
        classify(type) { try Data(contentsOf: url) }
    }

    static func classify<T: Decodable>(_ type: T.Type, reading read: () throws -> Data) -> ICloudFileRead<T> {
        let data: Data
        do {
            data = try read()
        } catch {
            return isMissing(error) ? .missing : .unavailable(code: (error as NSError).code)
        }
        do {
            return .loaded(try PropertyListDecoder().decode(T.self, from: data))
        } catch {
            return .corrupt(code: (error as NSError).code)
        }
    }

    static func isMissing(_ error: any Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain: return error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError
        case NSPOSIXErrorDomain: return error.code == Int(ENOENT)
        default: return false
        }
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func removeAll(stateURL: URL) {
        remove(stateURL)
        remove(sibling(of: stateURL, "upload"))
        remove(sibling(of: stateURL, "inbox"))
    }

    /// Reads the three files (the ledger and inbox only the first time, `books` nil) and decides. On a start-over the
    /// files are deleted here, before anything new is written.
    static func open<State: Decodable>(stateURL: URL, engineState: State.Type,
                                       books: ICloudBooks?) -> ICloudOpening<State> {
        let ledgerURL = sibling(of: stateURL, "upload")
        let ledger: ICloudFileRead<ICloudUploadLedger> = books.map { .loaded($0.ledger) }
            ?? read(ICloudUploadLedger.self, from: ledgerURL)
        let inbox: ICloudFileRead<ICloudInbox2> = books.map { .loaded($0.inbox) }
            ?? read(ICloudInbox2.self, from: sibling(of: stateURL, "inbox"))
        let state = read(State.self, from: stateURL)
        let kept = ledger.isCorrupt ? (try? Data(contentsOf: ledgerURL)).flatMap(ICloudUploadLedger.generation) : nil
        let startup = ICloudBooks.startup(ledger: ledger, inbox: inbox, engineState: state, keptGeneration: kept)
        if case .start(_, _, true) = startup { removeAll(stateURL: stateURL) }
        return ICloudOpening(startup: startup, ledger: (ledger.kind, ledger.code ?? 0), inbox: (inbox.kind, inbox.code ?? 0),
                             engineState: (state.kind, state.code ?? 0))
    }

    /// Deletes the ledger and inbox files, then writes `books`' (so a relaunch can't load the old ones even if a write
    /// fails). Returns the error codes of writes that failed.
    static func replaceBooks(with books: ICloudBooks, ledgerURL: URL, inboxURL: URL,
                             save: (any Encodable, URL) throws -> Void = { try ICloudFiles.save($0, to: $1) })
        -> (ledgerError: Int?, inboxError: Int?) {
        remove(ledgerURL)
        remove(inboxURL)
        var ledgerError: Int?
        var inboxError: Int?
        do { try save(books.ledger, ledgerURL) } catch { ledgerError = (error as NSError).code }
        do { try save(books.inbox, inboxURL) } catch { inboxError = (error as NSError).code }
        return (ledgerError, inboxError)
    }

    static func sibling(of stateURL: URL, _ suffix: String) -> URL {
        let base = stateURL.deletingPathExtension().lastPathComponent
        return stateURL.deletingLastPathComponent().appendingPathComponent("\(base)-\(suffix).bin")
    }
}
