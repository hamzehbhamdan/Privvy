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
]

# (path, code) that must pass every rule
GOOD = [
    (DS, 'record.encryptedValues["chunk0"] = data'),
    (DS, 'let data = record.encryptedValues["chunk0"] as? Data'),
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
