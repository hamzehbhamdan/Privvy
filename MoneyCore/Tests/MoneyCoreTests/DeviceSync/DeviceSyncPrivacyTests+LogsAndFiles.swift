import Foundation
import OSLog
import Synchronization
import Testing
@testable import MoneyCore

/// Task 10e, logs and files: what sync writes to the log, and what protection its files carry.
extension DeviceSyncPrivacyTests {
    // MARK: Reading the source

    /// The repository root, from this file: MoneyCore/Tests/MoneyCoreTests/DeviceSync/<file>.
    static var repositoryRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    /// Every folder named DeviceSync that holds sync's code (the global constraints name the three).
    static let sourceFolders = ["MoneyCore/Sources/MoneyCore/DeviceSync", "Money/Features/DeviceSync", "MoneyMac/Features/DeviceSync"]

    static func sourceFiles() throws -> [(path: String, text: String)] {
        var out: [(String, String)] = []
        for folder in sourceFolders {
            let url = repositoryRoot.appendingPathComponent(folder, isDirectory: true)
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0.hasSuffix(".swift") }.sorted()
            for name in names { out.append(("\(folder)/\(name)", try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8))) }
        }
        return out
    }

    /// A message as written in the source: literal pieces and the expressions interpolated between them.
    struct LogTemplate {
        var file: String
        var line: Int
        var literals: [String]
        var expressions: [String]

        /// A regular expression the message as logged must match: the literal text, and for each interpolation a number or
        /// a status word (letters, digits, dashes, no spaces, and not the "<private>" a withheld value is shown as).
        var pattern: String {
            var p = "^"
            for (i, literal) in literals.enumerated() {
                p += NSRegularExpression.escapedPattern(for: literal)
                if i < expressions.count { p += "[A-Za-z0-9.-]{1,40}" }
            }
            return p + "$"
        }
    }

    /// Every `log.<level>("…")` call in the file. The message must sit on one line, as it is everywhere in sync's code.
    static func logCalls(in text: String, file: String) -> (templates: [LogTemplate], unparsed: [String]) {
        var templates: [LogTemplate] = []
        var unparsed: [String] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard let call = line.range(of: #"\blog\.(debug|info|notice|warning|error|fault|trace|critical)\("#, options: .regularExpression)
            else { continue }
            let rest = Array(line[call.upperBound...])
            guard rest.first == "\"" else { unparsed.append("\(file):\(index + 1)"); continue }
            var literals = [""], expressions: [String] = []
            var i = 1, closed = false
            while i < rest.count {
                let c = rest[i]
                if c == "\\", i + 1 < rest.count, rest[i + 1] == "(" {
                    var depth = 1, j = i + 2, expression = ""
                    while j < rest.count, depth > 0 {
                        if rest[j] == "(" { depth += 1 } else if rest[j] == ")" { depth -= 1 }
                        if depth > 0 { expression.append(rest[j]) }
                        j += 1
                    }
                    expressions.append(expression)
                    literals.append("")
                    i = j
                } else if c == "\"" {
                    closed = true
                    break
                } else {
                    literals[literals.count - 1].append(c)
                    i += 1
                }
            }
            if closed { templates.append(LogTemplate(file: file, line: index + 1, literals: literals, expressions: expressions)) }
            else { unparsed.append("\(file):\(index + 1)") }
        }
        return (templates, unparsed)
    }

    /// What may be interpolated into a message: counts, sizes, durations, codes, versions, attempts and status words,
    /// each named here. A new one fails the test until someone has checked it holds no personal data.
    static let allowedInterpolations: Set<String> = [
        "attempt", "bundle.count", "byteCount", "changedCount", "code", "droppedCount", "elapsedMs", "finished.byteCount",
        "finished.chunkCount", "ids.count", "left.count", "milliseconds(since: started)", "names.count",
        "opening.engineState.code", "opening.engineState.kind", "opening.inbox.code", "opening.inbox.kind",
        "opening.ledger.code", "opening.ledger.kind", "phase.rawValue", "planned.chunkCount", "planned.leftoverCount",
        "receivedBytes", "receivedCount", "sentBytes", "version", "writtenCount", "(error as NSError).code", "Int(status)",
        // An Int: how many extras folders a locked iPhone couldn't open (their names aren't logged).
        "read.lockedFolders.count",
        // An Int: the code of the DeviceSyncError a failed Nearby exchange throws (`NearbyClient.code`).
        "failureCode",
        // An Int: how many bundles merged while the iPhone was locked wait for the unlock.
        "heldCount",
        // Ints: how many iCloud records a publish or a removal is still waiting on (Task 16).
        "pendingCount", "leftCount",
        // An Int: how many banks a restore with the recovery key left to sign in to again (Task 16).
        "relinkCount",
    ]

    // MARK: Logs

    /// Everything sync logs is a count, a size, a duration, a mode or a status word. Checked two ways: in the source (every
    /// interpolation of every log call in the three DeviceSync folders is on the list above, and nothing logs another way),
    /// and at run time (the messages a seeded run of both transports and a real Nearby exchange wrote, read back from the
    /// system log, each match a message written in the source, with a plain number or word in each blank, and none holds
    /// anything planted: a merchant, a note, an amount, an ID, a name or a secret).
    @Test func syncLogsCarryNoPersonalData() async throws {
        // Source.
        var templates: [LogTemplate] = []
        var loggers = 0
        for file in try Self.sourceFiles() {
            let (found, unparsed) = Self.logCalls(in: file.text, file: file.path)
            #expect(unparsed.isEmpty, "a log call isn't a one-line string: \(unparsed)")
            templates += found
            for banned in [#"\bprint\("#, #"\bdebugPrint\("#, #"\bdump\("#, #"\bNSLog\("#, #"\bos_log\("#, #"\bos_signpost\("#] {
                #expect(file.text.range(of: banned, options: .regularExpression) == nil, "\(file.path) logs with \(banned)")
            }
            // One Logger, in the devicesync category, never a second way of logging.
            for m in file.text.matches(of: /Logger\(subsystem: ([^,]*), category: "([^"]*)"\)/) {
                loggers += 1
                #expect(m.output.1 == "AppIdentity.main.baseID" && m.output.2 == "devicesync", "\(file.path) has another Logger")
            }
        }
        #expect(templates.count >= 40, "only \(templates.count) log calls were found")
        #expect(loggers >= 5, "only \(loggers) Loggers were found")
        for t in templates {
            for e in t.expressions {
                let name = e.replacingOccurrences(of: ", privacy: .public", with: "").trimmingCharacters(in: .whitespaces)
                #expect(Self.allowedInterpolations.contains(name), "\(t.file):\(t.line) logs \(name)")
                // A string would be withheld from the log unless marked public; a number needs no mark.
                let isWord = name.hasSuffix(".kind") || name.hasSuffix("rawValue")
                #expect(!isWord || e.contains("privacy: .public"), "\(t.file):\(t.line): \(name) is a word and isn't marked public")
            }
        }
        let patterns = try templates.map { try Regex($0.pattern) }

        // Run time. A seeded run of both transports (rebinds, restores, deleted data, dropped bundles), and a real exchange.
        await SimSlots.shared.enter()
        defer { Task { await SimSlots.shared.leave() } }
        let logStore = try OSLogStore(scope: .currentProcessIdentifier)
        let start = Date()
        var planted: [String] = [DeviceSyncPrivacyTests.Planted.note, "Test Coffee", "Test Grocer", "Test Bank", "Test Checking",
                                 "txn-privacy", "acct-privacy", "privacy-1", "Test second note", "Test Mac note",
                                 DeviceSyncPrivacyTests.Planted.mask, "123456", "47500", "4.75"]
        planted += DeviceSyncPrivacyTests.Planted.texts
        // Both seeds in both modes (the planted bank is named as the harness names the iPhone's, so any seed converges).
        for seed in [UInt64(2_001), 2_002] {
            for mode in [DeviceSyncMode.nearby, .iCloud] {
                let (world, _) = try await Self.plantedWorld(seed: seed, mode: mode, seededRun: true)
                try await world.run(steps: 60, mode: mode)
            }
        }
        // The Nearby session logs (a real exchange, a refused one and a dropped one).
        let duo = NearbyDuo.make()
        let macHello = duo.macHello, phoneHello = duo.phoneHello
        let rig = try await DeviceSyncNearbyTests.Rig.start(duo.keys, hello: macHello, outgoing: Data("Test Coffee bundle".utf8))
        defer { rig.listener.stop() }
        _ = try await NearbyClient.exchange(keys: duo.keys, endpoint: rig.endpoint, hello: phoneHello,
                                            outgoing: Data("Test Grocer bundle".utf8), timeout: .seconds(5))
        _ = await rig.outcomes.wait(for: 1)
        let wrong = duo.otherGroup().keys
        _ = try? await NearbyClient.exchange(keys: wrong, endpoint: rig.endpoint, hello: phoneHello, outgoing: Data(), timeout: .seconds(2))
        _ = await rig.outcomes.wait(for: 2)
        try await Task.sleep(for: .milliseconds(300))

        let predicate = NSPredicate(format: "subsystem == %@ AND category == %@", AppIdentity.main.baseID, "devicesync")
        let entries = try logStore.getEntries(at: logStore.position(date: start), matching: predicate)
            .compactMap { $0 as? OSLogEntryLog }
        let messages = entries.map(\.composedMessage)
        // The system log may not hand a test process its own lines (a sandbox, a lower log level): then there is nothing to
        // read, which is said plainly rather than passing for a clean log. The source half above still ran.
        guard !messages.isEmpty else {
            Issue.record("the system log returned no sync messages for this run; the run-time check couldn't happen")
            return
        }
        #expect(messages.count >= 3, "only \(messages.count) log messages were read back")
        for message in messages {
            #expect(patterns.contains { message.wholeMatch(of: $0) != nil }, "a log message matches no message written in the source: \(message)")
            for secret in planted { #expect(!message.contains(secret), "a log message holds \(secret): \(message)") }
        }
        #expect(messages.contains { $0.hasPrefix("Nearby session received") || $0.hasPrefix("Nearby exchange sent") },
                "the Nearby exchange wrote no log line: \(Set(messages).sorted().prefix(5))")
    }

    // MARK: Files

    /// Every file sync writes carries the store's protection class, stays out of backups, and is written atomically.
    /// In the source: every write in the three folders passes the protection class (`.privateFile`, or the store's
    /// `.completeFileProtectionUntilFirstUserAuthentication`) and `.atomic`, nothing else writes a file, and every file a
    /// write makes is marked out of backup. At run time: each file sync writes (state, journal, undo copy, the iCloud
    /// ledger, inbox and engine-state files) is written through the real code, then checked: out of backup, and with the
    /// class the file system reports where it reports one (iOS; macOS keeps no per-file class).
    @Test func everySyncFileWriteCarriesFileProtection() async throws {
        let protected = ["completeFileProtectionUntilFirstUserAuthentication", "privateFile"]
        var writes = 0
        for file in try Self.sourceFiles() {
            let lines = file.text.split(separator: "\n", omittingEmptySubsequences: false)
            var writesHere = 0
            for (index, line) in lines.enumerated() where line.contains(".write(to:") {
                writesHere += 1
                let call = String(line)
                #expect(call.contains(".atomic"), "\(file.path):\(index + 1) doesn't write atomically")
                #expect(protected.contains { call.contains($0) }, "\(file.path):\(index + 1) writes without a protection class")
                // Marked out of backup in the lines right after.
                let after = lines[(index + 1)...].prefix(6).joined(separator: "\n")
                #expect(after.contains("isExcludedFromBackup = true"), "\(file.path):\(index + 1) leaves the file in backups")
            }
            writes += writesHere
            for other in [#"createFile\(atPath"#, #"FileHandle\(forWritingTo"#, #"\.write\(toFile"#, #"OutputStream\(toFileAtPath"#,
                          #"\bcopyItem\("#, #"\bmoveItem\("#] {
                #expect(file.text.range(of: other, options: .regularExpression) == nil,
                        "\(file.path) writes a file another way (\(other)): it needs a protection class too")
            }
        }
        #expect(writes == 4, "found \(writes) file writes in sync's code; a new one needs this test to look at it")

        // Run time.
        let folder = try Self.temporaryFolder("protection")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (world, _) = try await Self.plantedWorld(seed: 3_001, mode: .nearby)
        try await Self.drive(world)
        let files = DeviceSyncFiles(directory: folder)
        var written: [URL] = []
        let state = try #require(await world.phone.saved)
        try state.save(to: files.state)
        written.append(files.state)
        let phoneUndo = await world.phone.undo
        let macUndo = await world.mac.undo
        let undo = try #require(phoneUndo ?? macUndo, "the run kept no undo copy")
        try DeviceSyncUndo.save(undo, to: files.undo)
        written.append(files.undo)
        // A journal and the transport's files, through the code that writes them.
        let captured = Mutex<DeviceSyncJournal?>(nil)
        var io = world.mac.io
        let kept = io.saveJournal
        io.saveJournal = { journal in captured.withLock { $0 = journal }; try await kept(journal) }
        try await world.phone.store.setTransactionNote(id: "txn-privacy-1", note: "Test journal note")
        let theirs = try await DeviceSyncApply.prepare(await world.phone.loadState(), io: world.phone.io, now: world.clock)
        _ = try await DeviceSyncApply.mergeAndApply(theirs.bundle, state: await world.mac.loadState(), io: io, now: world.clock)
        let journal = try #require(captured.withLock { $0 }, "the merge saved no journal")
        try journal.save(to: files.journal)
        written.append(files.journal)
        try ICloudFiles.save(ICloudInbox2(), to: files.directory.appendingPathComponent("ledger-test.plist"))
        try ICloudFiles.save(ICloudUploadLedger(), to: files.iCloudState)
        written += [files.directory.appendingPathComponent("ledger-test.plist"), files.iCloudState]

        for url in written {
            let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true, "\(url.lastPathComponent) isn't excluded from backup")
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if let protection = attributes[.protectionKey] as? FileProtectionType {
                #expect(protection == .completeUntilFirstUserAuthentication || protection == .complete,
                        "\(url.lastPathComponent) has protection \(protection.rawValue)")
            }
            #expect(try Data(contentsOf: url).count > 0)
        }
        // Nothing but the files named was left behind (an atomic write leaves no half-written copy).
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(names == Set(written.map(\.lastPathComponent)), "unexpected files: \(names)")
    }
}
