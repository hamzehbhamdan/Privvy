#!/usr/bin/env python3
"""Self-test for the device sync guard: every rule catches a bad example and lets a good one through.

  python3 scripts/sync-guard/selftest.py
"""
import importlib.util
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("sync_guard", os.path.join(HERE, "check.py"))
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

DS = "MoneyCore/Sources/MoneyCore/DeviceSync/Probe.swift"
DS_APP = "Money/Features/DeviceSync/Probe.swift"
DS_TEST = "MoneyCore/Tests/MoneyCoreTests/DeviceSync/ProbeTests.swift"
APP = "Money/Features/Settings/Probe.swift"
CORE = "MoneyCore/Sources/MoneyCore/Security/Probe.swift"
MAC = "MoneyMac/App/Probe.swift"
DSDIR = "MoneyCore/Sources/MoneyCore/DeviceSync/"
RECORDS2 = DSDIR + "ICloudRecords2.swift"
TRANSPORT = DSDIR + "ICloudTransport.swift"
JOINCODE = DSDIR + "Keys/JoinCode.swift"
KEYRING = DSDIR + "Keys/SyncKeyring.swift"
RECOVERY_BANKS = "MoneyCore/Sources/MoneyCore/Security/RecoveryBankLogins.swift"
RECOVERY_APP = "Money/App/AppModel+RecoveryLogins.swift"
RECOVERY_CTL = "Money/Features/DeviceSync/DeviceSyncController+Recovery.swift"

# (path, code, the rule that must fire)
BAD = [
    (DS, "let t = item.accessToken", "secrets"),
    (DS, 'let key = "plaid.token.\\(id)"', "secrets"),
    (DS, "row.transactionsCursor = nil", "secrets"),
    (DS, "try await engine.completeLink(publicToken: p, institutionID: nil, institutionName: nil)", "plaid-calls"),
    (DS, "let api = LivePlaidAPI(credentials: c)", "plaid-calls"),
    (MAC, "import LinkKit", "mac-link"),
    (MAC, "let r = try await api.exchangePublicToken(p)", "mac-link"),
    ("MoneyMac/App/MacLinkPresenter.swift",
     'return .success(publicToken: "p", institutionID: "i", institutionName: "n")', "mac-link-fails"),
    (APP, "_ = try await engine.completeLink(publicToken: p, institutionID: nil, institutionName: nil)",
     "link-callers"),
    ("project.yml", "targets:\n  Money:\n    dependencies:\n      - package: LinkKit\n  MoneyMac:\n"
                    "    dependencies:\n      - package: MoneyCore\n      - package: LinkKit\n", "mac-no-linkkit"),
    (DS, "let (data, _) = try await URLSession.shared.data(from: url)", "no-server"),
    (DS, 'let url = URL(string: "https://example.com/sync")!', "no-server"),
    (DS, 'let c = NWConnection(to: .hostPort(host: "10.0.0.2", port: 5555), using: p)', "fixed-host"),
    (DS, "let params = NWParameters.tcp", "plain-socket"),
    (DS, "let params = NWParameters(tls: nil, tcp: .init())", "plain-socket"),
    (DS, "import MultipeerConnectivity", "multipeer"),
    (DS, "let asset = CKAsset(fileURL: url)", "ck-asset"),
    (DS, 'record["payload"] = data as CKRecordValue', "ck-plain-field"),
    (DS, 'ckRecord.setValue(data, forKey: "payload")', "ck-plain-field"),
    (APP, "let share = CKShare(rootRecord: root)", "ck-sharing"),
    (DS, "let db = container.publicCloudDatabase", "ck-sharing"),
    (APP, 'NSUbiquitousKeyValueStore.default.set(1, forKey: "a")', "icloud-kv-drive"),
    ("Money/Resources/Money.entitlements",
     "<key>com.apple.developer.ubiquity-kvstore-identifier</key>", "icloud-entitlements"),
    ("MoneyMac/Resources/Finances.entitlements",
     "<array>\n<string>CloudKit</string>\n<string>CloudDocuments</string>\n</array>", "icloud-entitlements"),
    ("Money/Resources/Info.plist", "<key>NSAllowsArbitraryLoads</key><true/>", "ats"),
    (CORE, "q[kSecAttrSynchronizable as String] = kCFBooleanTrue", "keychain-sync"),
    (CORE, "q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock", "keychain-device-only"),
    (DS, 'print("bundle: \\(bundle)")', "logging"),
    (DS, "NSLog(\"sent\")", "logging"),
    (DS, 'log.info("Merged \\(txn.merchantName)")', "log-data"),
    (DS, 'Self.logger.error("Upload failed: \\(error)")', "log-data"),
    (DS, "try data.write(to: url)", "file-protection"),
    (DS, "let h = AskHistory.load()", "chat-history"),
    (DS, "let chats = try ChatArchive.read()", "chat-history"),
    (DS, 'let on = defaults.bool(forKey: "ollama.enabled")', "device-settings"),
    (DS, 'let locked = defaults.bool(forKey: "lock.enabled")', "device-settings"),
    (DS_APP, 'let demo = defaults.bool(forKey: "demo.active")', "device-settings"),
    # Task 14: sealed iCloud data, keys, join codes and recovery logins
    (DS, 'log.info("\\(syncKey)")', "key-logging"),
    (CORE, 'print("restored \\(recoveryKey)")', "key-logging"),
    (TRANSPORT, 'manifest.encryptedValues["x"] = plain', "ck-sealed-only"),
    (DS, 'let r = CKRecord(recordType: "Bundle", recordID: id)', "ck-sealed-only"),
    (RECORDS2, "public static func records(for plain: Data, zoneID: CKRecordZone.ID) -> [CKRecord] {", "ck-sealed-only"),
    (RECOVERY_APP, "let s = credentials.plaidSecret", "recovery-logins"),
    (RECOVERY_BANKS, 'let k = "plaid.client"', "recovery-logins"),
    (DS, "struct JoinCode: Codable {", "key-files"),
    (DS, "extension SyncKeyring: Encodable {}", "key-files"),
    (DS, "try SyncKeyring.empty.bytes.write(to: url)", "key-files"),
    (DS, "FileManager.default.createFile(atPath: p, contents: JoinCode.generate().bytes)", "key-files"),
    (DS, 'let prefix = "FINSYNC1:"', "legacy-refused"),
    (DS, 'let t = "SyncManifest"', "legacy-refused"),
    (DS, 'let t = "SyncChunk"', "legacy-refused"),
    (RECORDS2, 'let t = "SyncManifest"', "legacy-refused"),
    (RECOVERY_CTL, "let t = login.accessToken", "secrets"),
    (KEYRING, "q[kSecAttrSynchronizable as String] = kCFBooleanTrue", "keychain-sync"),
    (KEYRING, "q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock", "keychain-device-only"),
    (RECOVERY_BANKS, "q[kSecAttrSynchronizable as String] = kCFBooleanTrue", "keychain-sync"),
    (RECOVERY_BANKS, "q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked", "keychain-device-only"),
    (DS, "UserDefaults.standard.set(offer.secret, forKey: k)", "join-secret"),
    (DS, "try keychain.save(joinCode.secret)", "join-secret"),
    (CORE, "dump(login)", "no-dump"),
    (DS, "dump(login)", "no-dump"),
    (CORE, "let m = Mirror(reflecting: login)", "no-dump"),
    (DS, "let s = String(reflecting: offer)", "no-dump"),
    # Task 14 fix round 1
    ("Money/Features/DeviceSync/ICloudRecords2.swift", "record.encryptedValues[payloadKey] = payload", "ck-sealed-only"),
    ("Money/Features/DeviceSync/JoinCode.swift", 'public static let legacyPrefix = "FINSYNC1:"', "legacy-refused"),
    (TRANSPORT, "let q = CKQuery(recordType: ICloudRecords2.legacyManifestType, predicate: p)", "legacy-refused"),
    (DS, "let t = ICloudRecords2.legacyChunkType", "legacy-refused"),
    (RECORDS2, 'static func attach(_ plain: Data, to record: CKRecord) { record.encryptedValues["bundle"] = plain }',
     "ck-sealed-only"),
    (RECORDS2, "public static func record(\n    plain: Data,\n    zoneID: CKRecordZone.ID\n) -> CKRecord {",
     "ck-sealed-only"),
    (RECORDS2, "public static func records(for sealed: SealedBundle, extra plain: Data, zoneID: CKRecordZone.ID) "
               "-> [CKRecord] {", "ck-sealed-only"),
    (RECORDS2, "private static func make(_ plain: Data) -> CKRecord {", "ck-sealed-only"),
    (RECORDS2, "static func f<T>(_ x: T) -> CKRecord {", "ck-sealed-only"),
    (RECOVERY_BANKS, 'let r = CKRecord(recordType: "SyncRecoveryBanks", recordID: id)', "ck-sealed-only"),
    (RECOVERY_BANKS, 'r.encryptedValues["payload"] = plainTokens', "ck-sealed-only"),
    # Task 15 removed NearbyPairing's FINSYNC1 allowance: caught again
    (DSDIR + "NearbyPairing.swift", 'static let qrPrefix = "FINSYNC1:"', "legacy-refused"),
    # Task 16: the v1 allowances are gone, so the v1 builder and copy lines are caught again
    (DSDIR + "ICloudChunks.swift", 'static let manifestType = "SyncManifest"', "legacy-refused"),
    (DSDIR + "ICloudChunks.swift", "chunk.encryptedValues[Field.index] = i", "ck-sealed-only"),
    (DSDIR + "ICloudChunks.swift", "let manifest = CKRecord(recordType: manifestType, recordID: id)", "ck-sealed-only"),
    (TRANSPORT, "item.encryptedValues[ICloudChunks.Field.generation]", "ck-sealed-only"),
    (TRANSPORT, "target.encryptedValues[key] = value", "ck-sealed-only"),
    (TRANSPORT, "let copy = CKRecord(recordType: item.recordType, recordID: item.recordID)", "ck-sealed-only"),
    # a rebase that takes anything but a record, or writes another field, is not the builder
    (RECORDS2, "public static func rebased(_ plain: Data, onto base: CKRecord?) -> CKRecord {", "ck-sealed-only"),
    (RECORDS2, "base.encryptedValues[payloadKey] = plain", "ck-sealed-only"),
    (RECOVERY_BANKS, 'record["payload"] = plainTokens as CKRecordValue', "ck-plain-field"),
    (DS, 'let label = "psk \\(nearbyPSK)"', "key-logging"),
    (CORE, "print(mldsaSeed)", "key-logging"),
    (CORE, 'let msg = "rotated \\(newSyncKey)"', "key-logging"),
    (CORE, 'logger.error("bad \\(signingPrivateKey.rawRepresentation)")', "key-logging"),
    (DS, "debugPrint(exportSecret)", "key-logging"),
    (RECOVERY_APP, "dump(logins)", "no-dump"),
    (RECOVERY_APP, 'print("\\(recoveryKey)")', "key-logging"),
    (DS, "AppProfile.defaults.set(offer.secret, forKey: Self.joinKey)", "join-secret"),
    (DS, "AppProfile.defaults.set(joinCode.text, forKey: k)", "join-secret"),
    (DS, '@AppStorage("join.code") var code = ""', "join-secret"),
]

# (path, code) that must pass every rule
GOOD = [
    (RECORDS2, "record.encryptedValues[payloadKey] = payload"),
    (RECORDS2, 'let data = record.encryptedValues["chunk0"] as? Data'),
    (DS, 'log.info("Merged \\(changes.count) changes in \\(elapsed) ms")'),
    (DS, 'log.error("Upload failed: \\((error as? CKError)?.code.rawValue ?? -1)")'),
    (DS, "try data.write(to: url, options: .privateFile)"),
    (DS, "// never touches item.accessToken or the cursor"),
    (DS, "/* URLSession is not used here */ let x = 1"),
    (DS, "let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)"),
    (DS, "params.includePeerToPeer = true"),
    (DS, "let engine = CKSyncEngine(configuration)"),
    (DS, "try FileManager.default.removeItem(at: url)"),
    (DS, 'let months = defaults.integer(forKey: "compare.monthsBack")'),
    (DS, 'let dismissed = defaults.stringArray(forKey: "rules.dismissed")'),
    (DS, "let db = container.privateCloudDatabase"),
    (DS, 'let pending = records.filter { $0.recordType == "Bundle" }'),
    (CORE, "add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"),
    ("Money/App/AppModel.swift",
     "_ = try await engine.completeLink(publicToken: publicToken, institutionID: id, institutionName: name)"),
    ("MoneyCore/Sources/MoneyCore/Sync/SyncEngine.swift", "let token = try vault.accessToken(for: itemID)"),
    (DS_TEST, 'let bundle = try DeviceSyncBundle(store: store); #expect(!text.contains("access-sandbox"))'),
    (DS_TEST, "let t = item.accessToken; print(t)"),
    ("MoneyMac/App/MacLinkPresenter.swift",
     ".failed(\"Linking a bank isn't available on the Mac yet.\")"),
    # Task 14
    (RECOVERY_BANKS, "let t = item.accessToken"),
    (RECOVERY_APP, "let logins = try RecoveryBankLogins.open(sealed, with: recoveryKey)"),
    (DS, 'log.info("Joined \\(members.count) members")'),
    (DS, "let seed = SymmetricKey(size: .bits256)"),
    (DS, "struct SyncGroup: Equatable, Sendable {"),
    (DS, "struct SyncGroupStatus: Codable {"),
    (DS, 'let t = "SyncManifest2"'),
    (DS, 'let t = "SyncChunk2"'),
    (JOINCODE, 'public static let legacyPrefix = "FINSYNC1:"'),
    (JOINCODE, "if text.utf8.starts(with: legacyPrefix.utf8) { throw DeviceSyncError.unsupportedVersion(1) }"),
    (RECORDS2, 'public static let legacyManifestType = "SyncManifest"'),
    (RECORDS2, 'public static let legacyChunkType = "SyncChunk"'),
    (RECORDS2, "public static func records(for sealed: SealedBundle, zoneID: CKRecordZone.ID) -> [CKRecord] {"),
    (RECORDS2, "record.encryptedValues[payloadKey] = payload"),
    (RECORDS2, "let record = CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))"),
    # Task 16: the one builder that moves a sealed payload onto the server's copy of its record
    (RECORDS2, "public static func rebased(_ fresh: CKRecord, onto base: CKRecord?) -> CKRecord {"),
    (TRANSPORT, "s.setUnsaved(name, ICloudRecords2.rebased(current, onto: nil))"),
    (TRANSPORT, "let landed = ICloudRecords2.payload(of: saved)"),
    (KEYRING, "add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"),
    (RECOVERY_BANKS, "add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly"),
    (CORE, "override var customMirror: Mirror { Mirror(self, children: [\"id\": id]) }"),
    (CORE, "let count = logins.count"),
    # a key's name inside a Keychain account string or a func declaration is not a key value
    (CORE, 'static func plaidSecret(_ e: PlaidEnvironment) -> String { "plaid.\\(e.rawValue).secret" }'),
    (CORE, 'static func accessToken(_ itemID: String) -> String { "plaid.token.\\(itemID)" }'),
    # Task 14 fix round 1
    (DS, "let words = offer.secret.split(separator: \" \")"),
    (DS, "AppProfile.defaults.set(true, forKey: Self.syncOnKey)"),
    (RECORDS2, "public static func record(\n    epoch: Data,\n    groupID: Data,\n    zoneID: CKRecordZone.ID\n) "
               "-> CKRecord {"),
    (RECORDS2, "static func isHex(_ s: Substring, count: Int) -> Bool {"),
]

failures = []
for path, code, rule in BAD:
    fired = [p.rule for p in guard.check_file(path, code)]
    if rule not in fired:
        failures.append("missed  [%s] %s: %s (fired: %s)" % (rule, path, code, fired or "nothing"))
for path, code in GOOD:
    fired = [p.rule for p in guard.check_file(path, code)]
    if fired:
        failures.append("false alarm %s at %s: %s" % (fired, path, code))

# The real project.yml and the real Mac LinkPresenter pass.
for real in ("project.yml", "MoneyMac/App/MacLinkPresenter.swift"):
    fired = [p.rule for p in guard.check_file(real, guard.read_worktree(real))]
    if fired:
        failures.append("false alarm %s on the real %s" % (fired, real))


# Requirements: off until DeviceSync code is in an app, then every safeguard and test is needed.
def reqs(files, strict=False):
    rules = [p.rule for p in guard.full_check(sorted(files), lambda p: files[p], strict=strict)
             if p.kind == "missing"]
    return rules


core_only = {DS: "struct Bundle {}"}
if reqs(core_only):
    failures.append("requirements enforced before DeviceSync is wired into an app: %s" % reqs(core_only))

wired = {DS: "let l = NWListener(using: p)", DS_APP: "final class DeviceSyncController {}",
         "MoneyMac/App/MacSync.swift": "if app.hasLinkedItems { await app.refresh() }"}
got = reqs(wired)
for needed in ["demo-pause", "nearby-psk", "mac-refresh-gate"] + ["test:" + n for _, n, _ in guard.REQUIRED_TESTS]:
    if needed not in got:
        failures.append("requirement %s not enforced once wired in" % needed)

complete = {
    DS: "let l = NWListener(using: p)\nsec_protocol_options_add_pre_shared_key(o, key, id)",
    DS_APP: "guard !app.isDemo else { return }",
    "MoneyMac/App/MacSync.swift": "if app.hasLinkedItems && !app.deviceSync.isOn { await app.refresh() }",
    DS_TEST: "\n".join("@Test func %s() {}" % n for _, n, _ in guard.REQUIRED_TESTS),
}
if reqs(complete):
    failures.append("requirements still reported when everything is there: %s" % reqs(complete))
if reqs(dict(complete, **{DS_APP: "// TODO isDemo"})) != ["demo-pause"]:
    failures.append("a comment mentioning isDemo satisfied the demo requirement")

total = len(BAD) + len(GOOD) + 6
if failures:
    print("Sync guard self-test: %d failure%s" % (len(failures), "" if len(failures) == 1 else "s"))
    for f in failures:
        print("  " + f)
    sys.exit(1)
print("Sync guard self-test: all %d checks pass (%d bad examples caught, %d good ones allowed)."
      % (total, len(BAD), len(GOOD)))
