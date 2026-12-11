#!/usr/bin/env python3
"""Device sync guard.

Checks the code against the anti-goals and non-goals of the iPhone <-> Mac sync design:
docs/superpowers/specs/2026-12-08-device-sync-design.md, section "Checked automatically".

  check.py scan [--strict] [--no-tests]  report on the working tree; exit 1 on problems
  check.py hook-post-edit                Claude Code PostToolUse (Edit|Write|MultiEdit); hook JSON on stdin
  check.py hook-stop                     Claude Code Stop and SubagentStop; hook JSON on stdin
  check.py pre-commit                    git pre-commit: what's being committed, plus the DeviceSync tests
  check.py install-git-hook              install the git pre-commit hook in this clone
  check.py lint REL                      check stdin as if it were the file REL (used by selftest.py)

Two kinds of problem:
  forbidden  code that breaks an anti-goal or non-goal. Blocks right away: on the edit, at the end of a turn,
             at commit.
  missing    a safeguard or test the design requires. Enforced once DeviceSync code is wired into an app
             (a DeviceSync file under Money/ or MoneyMac/), or always with --strict.

Sync code lives in folders named DeviceSync (or files named DeviceSync*), to keep it apart from the Plaid sync
engine in MoneyCore/Sources/MoneyCore/Sync. Python 3.9+, standard library only.
"""
import hashlib
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
DESIGN = "docs/superpowers/specs/2026-12-08-device-sync-design.md"
HOOK_MARK = "device-sync-guard"

GOALS = {
    "A1": "Anti-goal: bank or money data readable by Apple, a network observer or anyone but your two devices",
    "A2": "Plaid tokens are used on one device at a time, the main device; the only other copy is sealed to the "
          "recovery key. The Plaid client ID and secret never leave the main device.",
    "A3": "Anti-goal: the Mac creating a Plaid Item (a duplicate link)",
    "A4": "Anti-goal: an edit silently lost, or demo data reaching real data",
    "A5": "Anti-goal: Nearby connecting to, or accepting data from, any device but the paired one",
    "N2": "Non-goal: syncing with more than one other device, or with other people",
    "N3": "Non-goal: syncing Ask chat history",
    "N4": "Non-goal: a server of our own",
    "S": "Design: settings that stay on each device",
}
GOAL_ORDER = ["A1", "A2", "A3", "A4", "A5", "N2", "N3", "N4", "S"]


# ---------------------------------------------------------------------------------------------- where things live

def is_swift(p):
    return p.endswith(".swift")


def in_tests(p):
    return "/Tests/" in "/" + p


def is_ds(p):
    parts = p.split("/")
    return "DeviceSync" in parts[:-1] or parts[-1].startswith("DeviceSync")


def ds_src(p):
    return is_swift(p) and is_ds(p) and not in_tests(p)


def ds_test(p):
    return is_swift(p) and is_ds(p) and in_tests(p)


def ds_app(p):
    return ds_src(p) and p.startswith(("Money/", "MoneyMac/"))


def sec_src(p):
    """Swift code in a Security folder (the recovery-login code lives there, outside DeviceSync)."""
    return is_swift(p) and not in_tests(p) and "Security" in p.split("/")[:-1]


RECOVERY_FILES = ("MoneyCore/Sources/MoneyCore/Security/RecoveryBankLogins.swift",
                  "MoneyCore/Sources/MoneyCore/Security/RecoveryRestore.swift",
                  "Money/App/AppModel+RecoveryLogins.swift")


def key_src(p):
    """Code that handles keys or tokens: DeviceSync, the Security folders and the recovery-login files."""
    return ds_src(p) or sec_src(p) or p in RECOVERY_FILES


def app_swift(p):
    return is_swift(p) and not in_tests(p) and p.startswith(("Money/", "MoneyMac/", "MoneyCore/Sources/", "MoneyWidgets/"))


def mac_swift(p):
    return is_swift(p) and p.startswith("MoneyMac/")


def relevant(p):
    return is_swift(p) or p.endswith((".entitlements", ".plist")) or p == "project.yml"


# The only code allowed to create a Plaid Item: the Plaid client, the sync engine's link step, the iPhone's link flow.
LINK_CALLERS = ("MoneyCore/Sources/MoneyCore/Plaid/", "MoneyCore/Sources/MoneyCore/Sync/SyncEngine+Link.swift",
                "Money/App/AppModel.swift")


# ---------------------------------------------------------------------------------------------- special checks

LOG_CALL = re.compile(r"(?:\b\w*(?:log|Log|logger|Logger)\s*\.\s*"
                      r"(?:debug|info|notice|error|fault|warning|trace|critical|log)|\bos_log)\s*\(")
SAFE_LOG_VALUE = re.compile(r"count|Count|bytes|Bytes|size|Size|elapsed|Elapsed|duration|Duration|seconds|millis|"
                            r"\bms\b|attempt|Attempt|version|Version|mode|Mode|phase|Phase|state|State|status|Status|"
                            r"kind|Kind|code|Code")


def interpolations(line):
    """The expressions inside each \\( ... ) of a line."""
    found, i = [], 0
    while True:
        j = line.find("\\(", i)
        if j < 0:
            return found
        depth, k = 0, j + 1
        while k < len(line):
            if line[k] == "(":
                depth += 1
            elif line[k] == ")":
                depth -= 1
                if depth == 0:
                    break
            k += 1
        found.append(line[j + 2:k])
        i = k + 1


def check_log_lines(rel, text, lines, rule):
    hits = []
    for n, line in enumerate(lines, 1):
        m = LOG_CALL.search(line)
        if m and any(not SAFE_LOG_VALUE.search(e) for e in interpolations(line[m.start():])):
            hits.append(n)
    return hits


def check_project_yml(rel, text, lines, rule):
    """The MoneyMac target must not depend on LinkKit."""
    hits, in_targets, in_mac = [], False, False
    for n, line in enumerate(text.split("\n"), 1):
        if re.match(r"^targets:\s*$", line):
            in_targets = True
            continue
        if in_targets and re.match(r"^\S", line):
            in_targets = in_mac = False
        if not in_targets:
            continue
        m = re.match(r"^  ([^\s:#][^:]*):\s*$", line)
        if m:
            in_mac = m.group(1).strip() == "MoneyMac"
        elif in_mac and re.search(r"package:\s*LinkKit\b", line):
            hits.append(n)
    return hits


# ---- sealed-only CloudKit records, and the old formats that must stay refused

DSD = "MoneyCore/Sources/MoneyCore/DeviceSync/"
RECORDS2_PATH = DSD + "ICloudRecords2.swift"

# Where encryptedValues[ and CKRecord(recordType: may appear, keyed by full repo path. ICloudRecords2.swift is the
# permanent home (see check_records2). The others are TEMPORARY allowances for the v1 code, line by line.
CK_ALLOWED = {
    # TEMPORARY until Task 16 removes the v1 builders (ICloudChunks.swift's chunk and manifest records).
    DSD + "ICloudChunks.swift": re.compile(
        r"^\s*(let chunk = CKRecord\(recordType: chunkType, recordID: id\)|"
        r"let manifest = CKRecord\(recordType: manifestType, recordID: id\)|"
        r"(chunk|manifest)\.encryptedValues\[Field\.\w+\] = )"),
    # TEMPORARY until Task 16 removes the v1 builders: the transport's generation read and its record copy.
    DSD + "ICloudTransport.swift": re.compile(
        r"^\s*(item\.encryptedValues\[ICloudChunks\.Field\.generation\]\s*$|"
        r"let copy = CKRecord\(recordType: item\.recordType, recordID: item\.recordID\)\s*$|"
        r"let value: \(any CKRecordValueProtocol\)\? = source\.encryptedValues\[key\]\s*$|"
        r"target\.encryptedValues\[key\] = value\s*$)"),
}
CK_PATTERN = re.compile(r"encryptedValues\[|CKRecord\(recordType:")
CK_WRITE = re.compile(r"encryptedValues\[[^\]]*\]\s*=(?!=)")

# ICloudRecords2.swift: the one place that writes a CKRecord, in `make`, from bytes that are already sealed.
R2_MAKE_LINES = (
    re.compile(r"^\s*let record = CKRecord\(recordType: type, recordID: CKRecord\.ID\(recordName: name, "
               r"zoneID: zoneID\)\)\s*$"),
    re.compile(r"^\s*record\.encryptedValues\[payloadKey\] = payload\s*$"),
)
# Every function there that returns a CKRecord must have exactly one of these headers (whole parameter list).
R2_ZONE = r"zoneID: CKRecordZone\.ID"
R2_BUILDERS = re.compile(
    r"^func (records\(for sealed: SealedBundle, " + R2_ZONE + r"\) -> \[CKRecord\]|"
    r"record\(epoch: Data, groupID: Data, " + R2_ZONE + r"\) -> CKRecord|"
    r"record\(recovery: Data, groupID: Data, " + R2_ZONE + r"\) -> CKRecord|"
    r"record\(recoveryBanks: Data, groupID: Data, " + R2_ZONE + r"\) -> CKRecord|"
    r"make\(_ type: String, _ name: String, _ payload: Data, _ zoneID: CKRecordZone\.ID\) -> CKRecord)\s*\{?$")
FUNC_START = re.compile(r"\bfunc\b")


def func_headers(lines):
    """(first line number, header text joined up to its `{`) for each func, so wrapped signatures are seen whole."""
    out = []
    for n, line in enumerate(lines, 1):
        m = FUNC_START.search(line)
        if not m:
            continue
        text, k = line[m.start():].strip(), n
        while "{" not in text and k < len(lines) and k - n < 12:
            k += 1
            text += " " + lines[k - 1].strip()
        text = re.sub(r"\s+", " ", text.split("{")[0] + ("{" if "{" in text else "")).replace("( ", "(")
        out.append((n, re.sub(r" \)", ")", text).strip()))
    return out


def check_records2(lines):
    hits = []
    for n, line in enumerate(lines, 1):
        if "CKRecord(recordType:" in line:
            if not any(rx.search(line) for rx in R2_MAKE_LINES):
                hits.append(n)
        elif CK_WRITE.search(line) and not any(rx.search(line) for rx in R2_MAKE_LINES):
            hits.append(n)
    for n, header in func_headers(lines):
        returns_record = re.search(r"->\s*[^{]*\bCKRecord\b", header)
        if returns_record and not R2_BUILDERS.search(header):
            hits.append(n)
    return sorted(set(hits))


def check_ck_sealed_only(rel, text, lines, rule):
    if rel == RECORDS2_PATH:
        return check_records2(lines)
    allow = CK_ALLOWED.get(rel)
    return [n for n, line in enumerate(lines, 1)
            if CK_PATTERN.search(line) and not (allow and allow.search(line))]


# "FINSYNC1" and the v1 record types may appear only where the old formats are refused or deleted.
LEGACY_ALLOWED = {
    # The refusal in JoinCode.swift compares against this one constant.
    "FINSYNC1": {DSD + "Keys/JoinCode.swift": re.compile(r"^\s*public static let legacyPrefix = \"FINSYNC1:\"\s*$"),
                 # TEMPORARY until Task 15 removes the v1 Nearby pairing code.
                 DSD + "NearbyPairing.swift": re.compile(r"^\s*static let qrPrefix = \"FINSYNC1:\"\s*$")},
    "SyncRecord": {
        # The v2 reader names the v1 types to return .legacy(recordName:) and to delete them.
        RECORDS2_PATH: re.compile(r"^\s*public static let legacy(Manifest|Chunk)Type = "
                                  r"\"Sync(Manifest|Chunk)\"\s*$"),
        # TEMPORARY until Task 16 removes the v1 builders.
        DSD + "ICloudChunks.swift": re.compile(r"^\s*static let (manifest|chunk)Type = \"Sync(Manifest|Chunk)\"\s*$"),
    },
}
LEGACY_PATTERNS = (("FINSYNC1", re.compile(r"FINSYNC1")),
                   ("SyncRecord", re.compile(r"\"Sync(Manifest|Chunk)\"")))
# The constants holding the v1 record types: used only to build .legacy pieces or to delete records.
LEGACY_CONST = re.compile(r"\blegacy(Manifest|Chunk)Type\b")
LEGACY_CONST_USE = re.compile(r"\.legacy\s*\(|[dD]elet")
LEGACY_CONST_DECL = re.compile(r"^\s*public static let legacy(Manifest|Chunk)Type = ")


def check_legacy_refused(rel, text, lines, rule):
    hits = []
    for n, line in enumerate(lines, 1):
        for kind, rx in LEGACY_PATTERNS:
            if rx.search(line):
                allow = LEGACY_ALLOWED[kind].get(rel)
                if not (allow and allow.search(line)):
                    hits.append(n)
                    break
        else:
            if LEGACY_CONST.search(line) and not LEGACY_CONST_USE.search(line) and \
                    not (rel == RECORDS2_PATH and LEGACY_CONST_DECL.search(line)):
                hits.append(n)
    return hits


# ---- keys never reach a log line

# Key words at the start of an identifier or after a camelCase boundary (nearbyPSK, newSyncKey, mldsaSeed).
KEY_IDENT = re.compile(r"[sS]yncKey|[sS]ecret|[sS]eed|[pP]sk|PSK|[iI]nnerKey|[bB]undleKey|[pP]rivateKey|"
                       r"[rR]ecoveryKey|[sS]igner|[aA]ccessToken")
KEY_LOG = re.compile(r"\bLogger\b|\bos_log\b|\bprint\s*\(|\bdebugPrint\s*\(|\bNSLog\b|\\\(")


def code_and_interpolations(line):
    """The line with the words of string literals blanked, so only code and \\( ... ) expressions remain.
    A key's name inside a literal ("plaid.token.\\(id)", a Keychain account name) is not a key value. The
    name in a func declaration is dropped for the same reason."""
    out, i, n, in_str = [], 0, len(line), False
    while i < n:
        c = line[i]
        if in_str:
            if c == "\\" and line.startswith("(", i + 1):
                depth, k = 0, i + 1
                while k < n:
                    depth += (line[k] == "(") - (line[k] == ")")
                    if depth == 0:
                        break
                    k += 1
                out.append(" " + line[i + 2:k] + " ")
                i = k + 1
                continue
            if c == "\\":
                i += 2
                continue
            if c == '"':
                in_str = False
        elif c == '"':
            in_str = True
        else:
            out.append(c)
        i += 1
    return re.sub(r"\bfunc\s+\w+", "func", "".join(out))


def check_key_logging(rel, text, lines, rule):
    return [n for n, line in enumerate(lines, 1)
            if KEY_LOG.search(line) and KEY_IDENT.search(code_and_interpolations(line))]


# ---------------------------------------------------------------------------------------------- forbidden code

# A join offer, code or secret on the same line as anything that stores it, in either order. The sinks include the
# app's own `AppProfile.defaults.set(..., forKey:)` form and the SwiftUI storage wrappers.
_JOIN_SUBJECT = r"(?i:join[._]?(?:offer|code|secret)|secret)"
_JOIN_SINK = (r"\bsave\s*\(|\bUserDefaults\b|\bSecItemAdd\b|\bwrite\s*\(|\bdefaults\s*\.\s*set\s*\(|"
              r"\.set\s*\([^)]*forKey|@AppStorage|@SceneStorage")
JOIN_SECRET_PATTERN = r"%s.*(?:%s)|(?:%s).*%s" % (_JOIN_SUBJECT, _JOIN_SINK, _JOIN_SINK, _JOIN_SUBJECT)

RULES = [
    dict(id="secrets", goal="A2", scope=ds_src,
         pattern=r"\b(accessToken|access_token|transactionsCursor|plaidSecret|plaidClientID|plaidCredentials|"
                 r"PlaidCredentials)\b|\"plaid\.",
         message="DeviceSync code must not touch Plaid tokens, keys or sync cursors. Build the bundle from named "
                 "fields, never from the Keychain or an item's cursor."),
    dict(id="plaid-calls", goal="A3", scope=ds_src,
         pattern=r"\b(createLinkToken|completeLink|exchangePublicToken|PlaidAPI|LivePlaidAPI|PlaidClientFactory|"
                 r"LinkPresenter|SyncEngine)\b",
         message="DeviceSync never calls Plaid. Only the iPhone's own link and refresh flow does."),
    dict(id="mac-link", goal="A3", scope=mac_swift,
         pattern=r"\bimport\s+LinkKit\b|\bLinkTokenConfiguration\b|\b(exchangePublicToken|completeLink)\b|"
                 r"public_token",
         message="The Mac never runs Plaid Link or exchanges a public token: that would make a second Plaid Item "
                 "for a bank the iPhone already linked."),
    dict(id="mac-link-fails", goal="A3", scope=lambda p: p == "MoneyMac/App/MacLinkPresenter.swift",
         pattern=r"\.success\b",
         message="The Mac's LinkPresenter always returns .failed. A success would let AppModel exchange the "
                 "token and create a duplicate Item."),
    dict(id="link-callers", goal="A3",
         scope=lambda p: app_swift(p) and not mac_swift(p) and not ds_src(p) and not p.startswith(LINK_CALLERS),
         pattern=r"\b(completeLink|exchangePublicToken)\s*\(",
         message="Only the iPhone's link flow (AppModel, then SyncEngine.completeLink) may create a Plaid Item."),
    dict(id="mac-no-linkkit", goal="A3", scope=lambda p: p == "project.yml", raw=True, check=check_project_yml,
         message="The Mac app (MoneyMac target) must not depend on LinkKit."),
    dict(id="no-server", goal="N4", scope=ds_src,
         pattern=r"\b(URLSession|URLRequest)\b|\"https?://|NWEndpoint\s*\.\s*url\b",
         message="Sync never talks to a server: no URLSession or web addresses in DeviceSync code."),
    dict(id="fixed-host", goal="A5", scope=ds_src,
         pattern=r"NWEndpoint\s*\.\s*hostPort|\.hostPort\s*\(",
         message="Nearby reaches the paired Mac only through the Bonjour service named in its QR code, never a "
                 "fixed host or address."),
    dict(id="plain-socket", goal="A5", scope=ds_src,
         pattern=r"NWParameters\s*\.\s*(tcp|udp)\b|NWParameters\s*\(\s*\)|\b(tls|dtls)\s*:\s*nil",
         message="Every Nearby connection is TLS keyed with the pairing key "
                 "(sec_protocol_options_add_pre_shared_key). Plain TCP or UDP lets anyone on the network read or "
                 "inject data."),
    dict(id="multipeer", goal="A5", scope=ds_src,
         pattern=r"\bimport\s+MultipeerConnectivity\b|\bMC(Session|NearbyServiceAdvertiser|NearbyServiceBrowser|"
                 r"PeerID)\b",
         message="Use Network.framework with the QR pairing key. MultipeerConnectivity connects to any nearby "
                 "device that gets accepted."),
    dict(id="ck-asset", goal="A1", scope=key_src, pattern=r"\bCKAsset\b",
         message="CKAsset isn't covered by CloudKit's end-to-end encryption. Put the bundle, in chunks, in "
                 "record.encryptedValues."),
    dict(id="ck-plain-field", goal="A1", scope=key_src,
         pattern=r"\b\w*[Rr]ecord\w*\s*\[[^\]]+\]\s*=(?!=)|"
                 r"\b\w*[Rr]ecord\w*\s*\.\s*(setValue|setObject|setValuesForKeys)\s*\(",
         message="Write CloudKit fields only through record.encryptedValues[...], so Apple can't read them."),
    dict(id="ck-sharing", goal="N2", scope=app_swift,
         pattern=r"\b(CKShare|CKShareMetadata|UICloudSharingController|sharedCloudDatabase|publicCloudDatabase)\b",
         message="Sync uses only the private database of your own Apple ID: no sharing, no public data."),
    dict(id="icloud-kv-drive", goal="A1", scope=app_swift,
         pattern=r"\bNSUbiquitousKeyValueStore\b|forUbiquityContainerIdentifier",
         message="iCloud key-value storage and iCloud Drive aren't end-to-end encrypted (rejected in the design). "
                 "Use CloudKit's encrypted fields."),
    dict(id="icloud-entitlements", goal="A1", scope=lambda p: p.endswith(".entitlements"), raw=True,
         pattern=r"ubiquity-kvstore-identifier|ubiquity-container-identifiers|<string>CloudDocuments</string>",
         message="Only CloudKit is allowed: iCloud key-value storage and iCloud Drive aren't end-to-end "
                 "encrypted."),
    dict(id="ats", goal="A1", scope=lambda p: p.endswith(".plist"), raw=True, pattern=r"NSAllowsArbitraryLoads",
         message="App Transport Security stays on."),
    dict(id="keychain-sync", goal="A2", scope=lambda p: app_swift(p) or ds_src(p), pattern=r"\bkSecAttrSynchronizable\b",
         message="Keychain items stay on this device. A synchronizable item would copy Plaid keys or the pairing "
                 "key into iCloud Keychain."),
    dict(id="keychain-device-only", goal="A2", scope=lambda p: app_swift(p) or ds_src(p),
         pattern=r"\bkSecAttrAccessible(?!\w*ThisDeviceOnly\b)[A-Z]\w*",
         message="Keychain items use a ...ThisDeviceOnly class, so they're never restored or moved to another "
                 "device."),
    dict(id="recovery-logins", goal="A2", scope=lambda p: p in RECOVERY_FILES,
         pattern=r"plaidSecret|plaidClientID|PlaidCredentials|plaidCredentials|\"plaid\.",
         message="The recovery login files hold access tokens only. The Plaid client ID and secret never reach a "
                 "sealed payload."),
    dict(id="ck-sealed-only", goal="A1", scope=key_src, check=check_ck_sealed_only,
         message="CloudKit records are built only in ICloudRecords2.swift, from a SealedBundle, an epoch or a "
                 "recovery payload that is already sealed. No byte of a bank bundle reaches CloudKit unsealed."),
    dict(id="key-logging", goal="A1", scope=key_src, check=check_key_logging,
         message="A line that logs or interpolates must not name a key (syncKey, secret, seed, psk, innerKey, "
                 "bundleKey, privateKey, recoveryKey, signer, accessToken). Keys never appear in logs or strings."),
    dict(id="key-files", goal="A1", scope=ds_src,
         pattern=r"(\bwrite\s*\(\s*to\s*:|\bFileManager\b).*\b(SyncKeyring|DeviceIdentity|MainSigner|SyncGroup|"
                 r"RecoveryKey|JoinCode|JoinOffer)\b|"
                 r"\b(SyncKeyring|DeviceIdentity|MainSigner|SyncGroup|RecoveryKey|JoinCode|JoinOffer)\b.*"
                 r"(\bwrite\s*\(\s*to\s*:|\bFileManager\b)|"
                 r"\b(struct|class|enum|actor|extension)\s+(SyncKeyring|DeviceIdentity|MainSigner|SyncGroup|"
                 r"RecoveryKey|JoinCode|JoinOffer)\b[^{]*\b(Codable|Encodable)\b",
         message="Key types never go to a file and never conform to Codable or Encodable. Keys live in the "
                 "Keychain and nowhere else."),
    dict(id="join-secret", goal="A5", scope=ds_src, pattern=JOIN_SECRET_PATTERN,
         message="A join offer, join code or join secret is shown once and held in memory. It is never saved, "
                 "not even in defaults or app storage."),
    dict(id="legacy-refused", goal="A1", scope=ds_src, check=check_legacy_refused,
         message="The old formats stay refused. \"FINSYNC1\" appears only as JoinCode's legacyPrefix, and "
                 "\"SyncManifest\" and \"SyncChunk\" (not the 2 forms) only where v1 records are recognised "
                 "as .legacy or deleted."),
    dict(id="no-dump", goal="A2", scope=key_src,
         pattern=r"(?<![\w])dump\s*\(|\bMirror\s*\(\s*reflecting\s*:|\bString\s*\(\s*reflecting\s*:",
         message="No dump(...) and no Mirror-based printing: a Mirror shows every stored property, tokens and "
                 "keys included."),
    dict(id="logging", goal="A1", scope=ds_src, pattern=r"(?<![.\w])(print|debugPrint|dump|NSLog)\s*\(",
         message="DeviceSync code doesn't print. Log only counts and timings, with Logger."),
    dict(id="log-data", goal="A1", scope=ds_src, check=check_log_lines,
         message="Log only counts and timings: interpolate a count, size, duration, attempt, mode, state or "
                 "error code, never records, names or payloads."),
    dict(id="file-protection", goal="A1", scope=ds_src,
         pattern=r"\.write\s*\(\s*to\s*:|createFile\s*\(\s*atPath",
         unless=r"privateFile|completeFileProtection|protectionKey",
         message="Files DeviceSync writes carry a file-protection class: the store's [.atomic, .completeFileProtectionUntilFirstUserAuthentication] or .privateFile (encrypted at rest, readable only by this app)."),
    dict(id="chat-history", goal="N3", scope=ds_src, pattern=r"\b(AskHistory|ChatArchive|AskMessage)\b",
         message="Ask chat history never syncs."),
    dict(id="device-settings", goal="S", scope=ds_src,
         pattern=r"\"(ask|lock|notify|ollama|widgets|demo|plaid)\.[A-Za-z0-9_.]*\"",
         message="Device-only settings never sync. The shared ones are investments.backfillPrices, "
                 "investments.compareSP500, compare.monthsBack and rules.dismissed."),
]
for _r in RULES:
    if "pattern" in _r:
        _r["re"] = re.compile(_r["pattern"])
    if "unless" in _r:
        _r["unless_re"] = re.compile(_r["unless"])


# ---------------------------------------------------------------------------------------------- required once wired in

REQUIRED_TESTS = [
    ("A2", "bundleNeverContainsSecrets",
     "a bundle made from a store holding Plaid tokens, keys and cursors contains none of them, nor the pairing key"),
    ("A5", "nearbyRejectsWrongPairingKey", "a peer with a different pairing key can't connect or send anything"),
    ("A4", "malformedBundleIsRejectedWhole",
     "a malformed, tampered or newer-version bundle is rejected and nothing is written"),
    ("A4", "missingOrEmptyBundleRemovesNothing",
     "a missing or empty bundle (fresh install, signed out, demo) removes nothing"),
    ("A4", "bankRemovedOnlyByRemovalStamp",
     "a bank's data goes only on a removal stamp; a bundle that would empty a bank is skipped for that bank"),
    ("A4", "editsFromBothDevicesSurvive", "a category changed on one device and a note on the other both survive"),
    ("A4", "deletionsStayDeleted", "a deleted rule, category, budget or asset isn't brought back by an older copy"),
    ("A4", "mergeConvergesInEitherOrder", "merging twice, or in either order, leaves both devices identical"),
    ("A4", "firstSyncKeepsAnUndoCopy", "the first merge saves a protected copy first, and Undo restores it exactly"),
    ("A4", "demoDataNeverSyncs", "nothing is sent or merged while a demo runs"),
    ("A3", "mergeNeverMovesBankOwnership", "after any merge the iPhone still owns its banks; the Mac never does"),
    ("N2", "pairingKeepsOnlyOneDevice", "pairing a new device replaces the old one; there's never a second peer"),
    ("N3", "bundleHoldsNoChatHistoryOrDeviceSettings", "the bundle carries no Ask chats and no device-only settings"),
    ("A1", "bundleSealRejectsTampering", "a sealed bundle with any byte changed is rejected"),
    ("A1", "bundleSealRefusesRollback", "a sealed bundle older than the newest one seen is refused"),
    ("A5", "nearbyInnerLayerRejectsWrongKey", "the Nearby inner layer rejects a peer that has the wrong key"),
    ("A2", "recoveryLoginsOpenOnlyWithRecoveryKey", "the sealed bank logins open only with the recovery key"),
    ("N2", "epochSignedOnlyByMain", "an epoch record is accepted only when the main device signed it"),
    ("A5", "joinCodeWorksOnce", "a join code works once and then never again"),
    ("A4", "upgradeKeepsEngineID", "upgrading from the old format keeps the engine ID, so no edit is lost"),
    ("A1", "legacyFormatsAreRefused", "the old v1 bundle, pairing and join formats are refused"),
]


class Problem(object):
    def __init__(self, kind, rule, goal, message, path=None, line=None, snippet=None):
        self.kind, self.rule, self.goal, self.message = kind, rule, goal, message
        self.path, self.line, self.snippet = path, line, snippet


def requirement_problems(files, read):
    found = []
    src = "\n".join("\n".join(strip_comments(read(p))) for p in files if ds_src(p))
    tests = "\n".join("\n".join(strip_comments(read(p))) for p in files if ds_test(p))
    if not re.search(r"\bisDemo\b", src):
        found.append(Problem("missing", "demo-pause", "A4",
                             "Sync pauses during a demo: DeviceSync code must check isDemo before sending or "
                             "merging."))
    if re.search(r"\bNW(Listener|Connection|Browser)\b", src) and \
            "sec_protocol_options_add_pre_shared_key" not in src:
        found.append(Problem("missing", "nearby-psk", "A5",
                             "Nearby opens connections, but none is keyed with "
                             "sec_protocol_options_add_pre_shared_key and the pairing key."))
    mac_sync = "MoneyMac/App/MacSync.swift"
    if mac_sync in files and "devicesync" not in "\n".join(strip_comments(read(mac_sync))).lower():
        found.append(Problem("missing", "mac-refresh-gate", "A3",
                             "While sync is on the Mac holds no Plaid tokens and must not refresh from Plaid: "
                             "MacSync.swift has to check DeviceSync before refreshing.", path=mac_sync))
    for goal, name, what in REQUIRED_TESTS:
        if not re.search(r"\bfunc\s+%s\s*\(" % name, tests):
            found.append(Problem("missing", "test:" + name, goal,
                                 "Missing test %s(): %s." % (name, what)))
    return found


# ---------------------------------------------------------------------------------------------- scanning

def strip_comments(text):
    """Swift source with // and /* */ comments blanked, line numbers kept. String contents are kept."""
    out, in_block = [], False
    for line in text.split("\n"):
        res, i, n, in_str = [], 0, len(line), False
        while i < n:
            if in_block:
                j = line.find("*/", i)
                if j < 0:
                    break
                in_block, i = False, j + 2
                continue
            c = line[i]
            if in_str:
                res.append(c)
                if c == "\\" and i + 1 < n:
                    res.append(line[i + 1])
                    i += 2
                    continue
                if c == '"':
                    in_str = False
                i += 1
                continue
            if c == '"':
                in_str = True
            elif line.startswith("//", i):
                break
            elif line.startswith("/*", i):
                in_block, i = True, i + 2
                continue
            res.append(c)
            i += 1
        out.append("".join(res))
    return out


def check_file(rel, text):
    rules = [r for r in RULES if r["scope"](rel)]
    if not rules:
        return []
    raw_lines = text.split("\n")
    code_lines = strip_comments(text) if is_swift(rel) else raw_lines
    found = []
    for r in rules:
        lines = raw_lines if r.get("raw") else code_lines
        if "check" in r:
            hits = r["check"](rel, text, lines, r)
        else:
            hits = [n for n, line in enumerate(lines, 1)
                    if r["re"].search(line) and not ("unless_re" in r and r["unless_re"].search(line))]
        for n in hits:
            snippet = raw_lines[n - 1].strip() if n - 1 < len(raw_lines) else ""
            found.append(Problem("forbidden", r["id"], r["goal"], r["message"], rel, n, snippet[:140]))
    return found


def full_check(files, read, strict=False):
    found = []
    for p in files:
        if relevant(p):
            found += check_file(p, read(p))
    if strict or any(ds_app(p) for p in files):
        found += requirement_problems(files, read)
    return found


def report(problems, test_failure=None, intro=None):
    out = []
    n = len(problems) + (1 if test_failure else 0)
    out.append(intro or "Device sync guard found %d problem%s." % (n, "" if n == 1 else "s"))
    out.append("Rules: the anti-goals and non-goals in %s (\"Checked automatically\")." % DESIGN)
    forbidden = [p for p in problems if p.kind == "forbidden"]
    missing = [p for p in problems if p.kind == "missing"]
    for goal in GOAL_ORDER:
        group = [p for p in forbidden if p.goal == goal]
        if not group:
            continue
        out.append("")
        out.append(GOALS[goal])
        seen = []
        for p in group:
            if p.rule not in seen:
                seen.append(p.rule)
                out.append("  [%s] %s" % (p.rule, p.message))
                for q in group:
                    if q.rule == p.rule:
                        out.append("    %s:%d  %s" % (q.path, q.line, q.snippet))
    if missing:
        out.append("")
        out.append("Required now that DeviceSync is wired into an app:")
        for goal in GOAL_ORDER:
            for p in missing:
                if p.goal == goal:
                    out.append("  [%s, %s] %s" % (goal, p.rule, p.message))
    if test_failure:
        out.append("")
        out.append(test_failure)
    return "\n".join(out)


# ---------------------------------------------------------------------------------------------- git and files

def git(*args):
    r = subprocess.run(["git"] + list(args), cwd=ROOT, capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""


def zlist(out):
    return [f for f in out.split("\0") if f]


def tree_files():
    files = zlist(git("ls-files", "-z", "--cached", "--others", "--exclude-standard"))
    return sorted(set(f for f in files if os.path.isfile(os.path.join(ROOT, f))))


def read_worktree(rel):
    try:
        with open(os.path.join(ROOT, rel), "r", encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def read_index(rel):
    r = subprocess.run(["git", "show", ":" + rel], cwd=ROOT, capture_output=True)
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else ""


def rel_to_root(path):
    full = os.path.realpath(path if os.path.isabs(path) else os.path.join(ROOT, path))
    root = os.path.realpath(ROOT)
    if not full.startswith(root + os.sep):
        return None
    return os.path.relpath(full, root)


# ---------------------------------------------------------------------------------------------- tests

def run_tests_if_needed(files):
    """Run the DeviceSync tests when there are any and MoneyCore changed since they last passed."""
    if not any(ds_test(p) for p in files):
        return None
    names = [name for _, name, _ in REQUIRED_TESTS]
    h = hashlib.sha256("\n".join(names).encode())
    for p in sorted(f for f in files if f.startswith("MoneyCore/")):
        h.update(p.encode() + b"\0")
        try:
            with open(os.path.join(ROOT, p), "rb") as f:
                h.update(f.read())
        except OSError:
            pass
    digest = h.hexdigest()
    stamp = os.path.join(ROOT, ".build", "sync-guard", "tests-passed")
    try:
        with open(stamp) as f:
            if f.read().strip() == digest:
                return None
    except OSError:
        pass
    cmd = ["swift", "test", "--package-path", "MoneyCore", "--filter", "DeviceSync|" + "|".join(names)]
    try:
        r = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=540)
    except OSError as e:
        return "The DeviceSync tests couldn't run (%s)." % e
    except subprocess.TimeoutExpired:
        return "The DeviceSync tests ran past 9 minutes and were stopped."
    if r.returncode == 0:
        os.makedirs(os.path.dirname(stamp), exist_ok=True)
        with open(stamp, "w") as f:
            f.write(digest)
        return None
    lines = (r.stdout + "\n" + r.stderr).splitlines()
    keep = [l for l in lines if re.search(r"error:|failed|✘|Expectation failed|recorded an issue", l)]
    return "The DeviceSync tests failed (%s):\n%s" % (
        " ".join(cmd[:4]), "\n".join("  " + l[:220] for l in (keep or lines)[-30:]))


# ---------------------------------------------------------------------------------------------- modes

def stdin_json():
    try:
        data = sys.stdin.read()
        return json.loads(data) if data.strip() else {}
    except ValueError:
        return {}


def emit(obj):
    sys.stdout.write(json.dumps(obj))


def hook_post_edit():
    data = stdin_json()
    ti = data.get("tool_input") or {}
    tr = data.get("tool_response") if isinstance(data.get("tool_response"), dict) else {}
    path = ti.get("file_path") or tr.get("filePath")
    rel = rel_to_root(path) if path else None
    if not rel or not relevant(rel) or not os.path.isfile(os.path.join(ROOT, rel)):
        return 0
    found = check_file(rel, read_worktree(rel))
    if found:
        emit({"decision": "block",
              "reason": report(found, intro="This edit breaks the device sync design. Fix it before going on.")})
    return 0


def hook_stop():
    data = stdin_json()
    files = tree_files()
    found = full_check(files, read_worktree)
    failure = None if found else run_tests_if_needed(files)
    if not found and not failure:
        return 0
    text = report(found, failure)
    if data.get("stop_hook_active"):
        lines = text.split("\n")
        short = "\n".join(lines[:18]) + ("\n..." if len(lines) > 18 else "")
        emit({"systemMessage": "Device sync guard: problems remain after one fix attempt.\n" + short})
    else:
        emit({"decision": "block", "reason": text + "\n\nFix these before finishing."})
    return 0


def pre_commit():
    staged = zlist(git("diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR"))
    if not any(relevant(p) for p in staged):
        return 0
    unstaged = set(zlist(git("diff", "--name-only", "-z")))
    index = [p for p in zlist(git("ls-files", "-z", "--cached")) if relevant(p)]

    def read(p):
        return read_index(p) if p in unstaged or not os.path.isfile(os.path.join(ROOT, p)) else read_worktree(p)

    found = full_check(index, read)
    failure = None
    if not found and any(p.startswith("MoneyCore/") for p in staged):
        failure = run_tests_if_needed(tree_files())
    if found or failure:
        sys.stderr.write(report(found, failure) + "\n\nCommit stopped by the device sync guard.\n")
        return 1
    return 0


def scan(args):
    files = tree_files()
    found = full_check(files, read_worktree, strict="--strict" in args)
    failure = None if (found or "--no-tests" in args) else run_tests_if_needed(files)
    if found or failure:
        print(report(found, failure))
        return 1
    print("Device sync guard: no problems (%d files checked%s)." % (
        sum(1 for f in files if relevant(f)), ", strict" if "--strict" in args else ""))
    return 0


def lint(args):
    if not args:
        sys.stderr.write("usage: check.py lint REL < file\n")
        return 2
    found = check_file(args[0], sys.stdin.read())
    if found:
        print(report(found))
        return 1
    return 0


HOOK_SCRIPT = """#!/bin/sh
# %s: stops a commit that breaks the sync design's anti-goals or non-goals.
# Installed by scripts/sync-guard/check.py install-git-hook.
root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
script="$root/scripts/sync-guard/check.py"
[ -f "$script" ] || exit 0
exec python3 "$script" pre-commit
""" % HOOK_MARK


def install_git_hook():
    common = git("rev-parse", "--git-common-dir").strip()
    if not common:
        sys.stderr.write("Not a git repository.\n")
        return 1
    hooks = os.path.join(common if os.path.isabs(common) else os.path.join(ROOT, common), "hooks")
    os.makedirs(hooks, exist_ok=True)
    dest = os.path.join(hooks, "pre-commit")
    if os.path.exists(dest):
        with open(dest) as f:
            if HOOK_MARK not in f.read():
                sys.stderr.write("%s already exists and isn't this guard; not replacing it.\n" % dest)
                return 1
    with open(dest, "w") as f:
        f.write(HOOK_SCRIPT)
    os.chmod(dest, 0o755)
    print("Installed %s" % dest)
    return 0


def main(argv):
    mode, args = (argv[0], argv[1:]) if argv else ("scan", [])
    modes = {
        "scan": lambda: scan(args),
        "hook-post-edit": hook_post_edit,
        "hook-stop": hook_stop,
        "pre-commit": pre_commit,
        "install-git-hook": install_git_hook,
        "lint": lambda: lint(args),
    }
    if mode not in modes:
        sys.stderr.write(__doc__)
        return 2
    return modes[mode]()


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as e:  # never exit 2 by accident: that would read as a blocking hook error
        sys.stderr.write("device sync guard crashed: %r\n" % (e,))
        sys.exit(1)
