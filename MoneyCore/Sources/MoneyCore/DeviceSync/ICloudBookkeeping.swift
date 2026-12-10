import Foundation

/// A whole bundle from another device, ready to hand to the app.
struct ICloudDelivery: Sendable {
    var deviceID: String
    var generation: Int
    var data: Data
}

/// The other device's records that came in but don't make a whole bundle yet, and the generation last handed to the app
/// for each device. It's kept on disk: CKSyncEngine fetches incrementally, so records fetched before a quit don't come
/// again, and they're needed to finish the bundle after a relaunch. Once a bundle is delivered only its generation is
/// kept, so the same generation is never delivered twice.
struct ICloudInbox: Codable, Sendable {
    /// By record name: one manifest and the chunks per device, each replaced by the newer copy of its record.
    var pieces: [String: ICloudPiece] = [:]
    var delivered: [String: Int] = [:]

    /// Keeps another device's piece. This device's own records are ignored, and so is a piece of a generation already
    /// delivered (the server's copy of that record is older than what was delivered, so anything held for it goes).
    /// A record's generation is its version and only grows, so a copy older than the one held (it arrived late, after a
    /// newer one) never takes its place: that would break a bundle that was whole.
    mutating func receive(_ piece: ICloudPiece, ownDeviceID: String) {
        guard piece.deviceID != ownDeviceID else { return }
        if let done = delivered[piece.deviceID], piece.generation <= done {
            pieces[piece.recordName] = nil
            return
        }
        if let held = pieces[piece.recordName], held.generation > piece.generation { return }
        pieces[piece.recordName] = piece
    }

    /// A record deleted on the server. A deleted manifest means that device took its records down (it turned sync
    /// off), so everything held or remembered for it goes.
    mutating func remove(recordName: String) {
        pieces[recordName] = nil
        if recordName.hasPrefix(ICloudChunks.manifestPrefix), let device = ICloudChunks.owner(ofRecordName: recordName) {
            delivered[device] = nil
            pieces = pieces.filter { $0.value.deviceID != device }
        }
    }

    /// The first other device whose bundle is whole and newer than the one last delivered for it, and than the one
    /// last handed over for it in this run (`handedOver`, by device).
    func nextReady(ownDeviceID: String, handedOver: [String: Int] = [:]) -> ICloudDelivery? {
        let devices = Set(pieces.values.map(\.deviceID)).subtracting([ownDeviceID]).sorted()
        for device in devices {
            let theirs = pieces.values.filter { $0.deviceID == device }
            guard let whole = ICloudChunks.assemble(pieces: theirs, deviceID: device) else { continue }
            if let done = delivered[device], whole.generation <= done { continue }
            if let handed = handedOver[device], whole.generation <= handed { continue }
            return ICloudDelivery(deviceID: device, generation: whole.generation, data: whole.data)
        }
        return nil
    }

    /// Remembers the generation as delivered and drops that device's pieces up to it.
    mutating func markDelivered(deviceID: String, generation: Int) {
        let done = max(delivered[deviceID] ?? generation, generation)
        delivered[deviceID] = done
        pieces = pieces.filter { $0.value.deviceID != deviceID || $0.value.generation > done }
    }
}

extension ICloudInbox {
    /// Every field decodes if present and takes its default otherwise, so a file written by an older version still
    /// loads after a field is added. A field added later must decode the same way: synthesized decoding requires every
    /// non-optional field, even one with a default, and a file that doesn't decode makes the transport start over.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        pieces = try container.decodeIfPresent([String: ICloudPiece].self, forKey: .pieces) ?? [:]
        delivered = try container.decodeIfPresent([String: Int].self, forKey: .delivered) ?? [:]
    }
}

/// What this device remembers about its own uploads between launches.
struct ICloudUploadLedger: Codable, Sendable {
    /// The last generation number given out.
    var generation = 0
    /// SHA-256 of the last bundle whose every record the server confirmed.
    var uploadedSHA: Data?
    /// Chunk count of that bundle.
    var uploadedChunkCount = 0
    /// True once the server confirmed the sync zone exists.
    var zoneReady = false
    /// Each of this device's records known to be on the server, by name: its system fields (record ID and change tag),
    /// so the next save updates it instead of colliding with it. Holds no field values.
    var systemFields: [String: Data] = [:]

    /// The next generation: above the last one, and at least the current time in milliseconds, so it keeps growing even
    /// if this file is lost (the other device delivers only generations newer than the last it delivered).
    func nextGeneration(now: Date) -> Int {
        max(generation + 1, Int((now.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    /// Indices of this device's chunk records that may be on the server but are past the end of a bundle of `newCount`
    /// chunks: left over from the last finished generation, one still being sent, or one that never finished.
    func leftoverChunkIndices(deviceID: String, newCount: Int, inFlightCount: Int) -> [Int] {
        let known = systemFields.keys.compactMap { ICloudChunks.parseChunkName($0) }
            .filter { $0.deviceID == deviceID }.map { $0.index + 1 }.max() ?? 0
        let bound = max(uploadedChunkCount, inFlightCount, known)
        return bound > newCount ? Array(newCount..<bound) : []
    }
}

extension ICloudUploadLedger {
    /// Every field decodes if present and takes its default otherwise, so a file written by an older version still
    /// loads after a field is added. A field added later must decode the same way (see `ICloudInbox.init(from:)`).
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        generation = try container.decodeIfPresent(Int.self, forKey: .generation) ?? 0
        uploadedSHA = try container.decodeIfPresent(Data.self, forKey: .uploadedSHA)
        uploadedChunkCount = try container.decodeIfPresent(Int.self, forKey: .uploadedChunkCount) ?? 0
        zoneReady = try container.decodeIfPresent(Bool.self, forKey: .zoneReady) ?? false
        systemFields = try container.decodeIfPresent([String: Data].self, forKey: .systemFields) ?? [:]
    }
}

/// What the transport keeps between launches (ledger and inbox), plus two rules about them: when whole bundles may be
/// handed to the app, and when the CKSyncEngine state may be saved.
struct ICloudBooks: Sendable {
    var ledger = ICloudUploadLedger()
    var inbox = ICloudInbox()
    /// Closed from the start of each engine until it finished a fetch. CKSyncEngine checks the account before its first
    /// fetch, so an inbox kept from an account that was switched away while the app was quit is forgotten (on its
    /// `.accountChange`) before anything in it could be delivered.
    private(set) var deliveryOpen = false
    /// False while the inbox in memory holds pieces its file doesn't, because a write failed.
    private(set) var inboxOnDisk = true
    /// The generation last handed to the app in this run, by device, not yet acknowledged: it isn't handed over again
    /// in this run. Never on disk, so a relaunch hands it over again (at-least-once): until the app acknowledges a
    /// bundle (merged, or replaced by a newer one), it may hold it only in memory.
    private(set) var handedOver: [String: Int] = [:]

    /// How to start from the three files (ledger, inbox, CKSyncEngine state):
    /// - Any file there but not readable yet (an iPhone not unlocked since it started): wait, and let the next call try
    ///   again, rather than start over and lose what a moment's wait would give back.
    /// - Otherwise, any file read but not decodable (damaged, or written in a form this version can't read): start over
    ///   from nothing, as if no file existed. Retrying can't fix it. All three go together: a fresh inbox behind the old
    ///   change token would never see the records fetched before. Only a decoded ledger's generation number is kept.
    /// - Otherwise start from what loaded; a missing file starts fresh.
    static func startup<State>(ledger: ICloudFileRead<ICloudUploadLedger>, inbox: ICloudFileRead<ICloudInbox>,
                               engineState: ICloudFileRead<State>) -> ICloudStartup<State> {
        if ledger.isUnavailable || inbox.isUnavailable || engineState.isUnavailable { return .wait }
        var books = ICloudBooks()
        if ledger.isCorrupt || inbox.isCorrupt || engineState.isCorrupt {
            books.ledger.generation = ledger.value?.generation ?? 0
            return .start(books: books, engineState: nil, startedOver: true)
        }
        books.ledger = ledger.value ?? ICloudUploadLedger()
        books.inbox = inbox.value ?? ICloudInbox()
        return .start(books: books, engineState: engineState.value, startedOver: false)
    }

    mutating func engineStarted() { deliveryOpen = false }
    mutating func fetchFinished() { deliveryOpen = true }

    /// The next whole bundle to hand over, once the delivery gate is open: one not handed over yet in this run.
    func nextDelivery(ownDeviceID: String) -> ICloudDelivery? {
        deliveryOpen ? inbox.nextReady(ownDeviceID: ownDeviceID, handedOver: handedOver) : nil
    }

    /// The app has this generation now, maybe only in memory: not handed over again in this run.
    mutating func handedOver(deviceID: String, generation: Int) {
        handedOver[deviceID] = max(handedOver[deviceID] ?? generation, generation)
    }

    /// The app is done with this generation (merged, or replaced by a newer one): it's delivered, and its pieces go.
    /// Older generations of that device count as delivered too.
    mutating func acknowledge(deviceID: String, generation: Int) {
        inbox.markDelivered(deviceID: deviceID, generation: generation)
    }

    mutating func inboxWritten(_ succeeded: Bool) { inboxOnDisk = succeeded }

    /// Saving the engine state moves its change token past every record fetched so far. That's only safe once the
    /// pieces among them are on disk too, or a relaunch would never fetch them again.
    var engineStateMaySave: Bool { inboxOnDisk }

    /// After a sign-out, an account switch or a deleted zone nothing kept is valid any more, except the generation
    /// number, which only grows.
    mutating func forgetAll() {
        let generation = ledger.generation
        self = ICloudBooks()
        ledger.generation = generation
    }
}

/// What `ICloudBooks.startup` decided.
enum ICloudStartup<State> {
    /// A file is there but can't be read yet: start nothing.
    case wait
    /// Start from these books and engine state. `startedOver`: a file didn't decode, so all three are to be deleted.
    case start(books: ICloudBooks, engineState: State?, startedOver: Bool)
}

/// The transport's three files as read at startup, and what to do with them.
struct ICloudOpening<State> {
    var startup: ICloudStartup<State>
    /// For logs: status words and error codes, never contents.
    var ledger: (kind: String, code: Int)
    var inbox: (kind: String, code: Int)
    var engineState: (kind: String, code: Int)
}

/// Rules for what goes up, kept pure so they're testable without CloudKit.
enum ICloudSending {
    /// How many times a record that failed without CKSyncEngine retrying it (its pending change dropped) is queued
    /// again before it waits for the next `upload`. Keeps a failure that repeats, such as a full iCloud, from looping.
    static let maxFailures = 3

    /// Whether a batch may carry the manifest: it must be of the generation being uploaded, and every chunk of that
    /// generation not yet confirmed saved must be in the same batch with that same generation (read from each record,
    /// not trusted from its name).
    static func manifestMayGo(manifestGeneration: Int?, snapshotGeneration: Int, unsavedChunks: Set<String>,
                              batch: [(name: String, generation: Int?)]) -> Bool {
        guard let generation = manifestGeneration, generation == snapshotGeneration else { return false }
        let sameGeneration = Set(batch.compactMap { $0.generation == generation ? $0.name : nil })
        return unsavedChunks.isSubset(of: sameGeneration)
    }

    /// Records of the bundle being uploaded that aren't confirmed saved and no longer pending, to queue again.
    /// CKSyncEngine keeps pending changes as a set of record IDs without versions, so a pending save can vanish under
    /// a newer bundle: an older copy's save completed under the same ID, a batch built before the newer upload removed
    /// it, or a failure CKSyncEngine doesn't retry dropped it. Records past `maxFailures` wait for the next upload.
    static func savesToRequeue(unsaved: Set<String>, pendingSaves: Set<String>, failures: [String: Int]) -> Set<String> {
        unsaved.subtracting(pendingSaves).filter { (failures[$0] ?? 0) < maxFailures }
    }
}

/// What reading one of the transport's files gave.
enum ICloudFileRead<Value> {
    /// No file: start fresh.
    case missing
    /// The file is there but couldn't be read, such as an iPhone not unlocked since it started.
    case unavailable(code: Int)
    /// Read but not decodable.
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

    /// For logs: a status word, never contents.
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

/// The transport's files: binary property lists with the store's protection class (readable once the device has been
/// unlocked after it started, so a push that wakes the app in the background can still read them), excluded from
/// backup.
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

    /// Tells a missing file apart from one that's there but can't be read or decoded.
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

    /// Deletes the three files a transport for `stateURL` keeps.
    static func removeAll(stateURL: URL) {
        remove(stateURL)
        remove(sibling(of: stateURL, "upload"))
        remove(sibling(of: stateURL, "inbox"))
    }

    /// Reads the files next to `stateURL` and decides how to start (`ICloudBooks.startup`); on a start over, deletes
    /// all three. Books already in memory (`books`) are used as they are, and then only the engine state is read.
    static func open<State: Decodable>(stateURL: URL, engineState: State.Type,
                                       books: ICloudBooks?) -> ICloudOpening<State> {
        let ledger: ICloudFileRead<ICloudUploadLedger> = books.map { .loaded($0.ledger) }
            ?? read(ICloudUploadLedger.self, from: sibling(of: stateURL, "upload"))
        let inbox: ICloudFileRead<ICloudInbox> = books.map { .loaded($0.inbox) }
            ?? read(ICloudInbox.self, from: sibling(of: stateURL, "inbox"))
        let state = read(State.self, from: stateURL)
        let startup = ICloudBooks.startup(ledger: ledger, inbox: inbox, engineState: state)
        if case .start(_, _, true) = startup { removeAll(stateURL: stateURL) }
        return ICloudOpening(startup: startup, ledger: (ledger.kind, ledger.code ?? 0), inbox: (inbox.kind, inbox.code ?? 0),
                             engineState: (state.kind, state.code ?? 0))
    }

    /// Writes `books` in place of the ledger and inbox files after a wipe (sign-out, account switch, deleted zone).
    /// Each old file is deleted first, so a write that fails leaves no file, which reads as empty, rather than the old
    /// one with another account's records. Returns the error code of each write that failed.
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

    /// A file next to the CKSyncEngine state file: `device-sync-ckstate.bin` gives `device-sync-ckstate-<suffix>.bin`.
    static func sibling(of stateURL: URL, _ suffix: String) -> URL {
        let base = stateURL.deletingPathExtension().lastPathComponent
        return stateURL.deletingLastPathComponent().appendingPathComponent("\(base)-\(suffix).bin")
    }
}
