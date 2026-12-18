# Sync between the iPhone and the Mac

Date: 2026-12-08. Status: draft for approval.

## Why

Someone using Finances on an iPhone and a Mac wants both to show the same money and the same edits:
a category changed on the Mac should be on the phone, and new bank activity on the phone should reach the
Mac. It has to stay private and safe: nothing readable by anyone else, bank logins never leave the iPhone,
and nothing that goes against Plaid's guidance.

## Goals

- Two ways to sync, picked in Settings on each device: **iCloud** or **Nearby (QR code)**. One at a time.
- **The iPhone is the only device that talks to Plaid.** It links banks, fixes logins, removes banks and
  refreshes, as today. It shares everything it has with the Mac except bank logins and Plaid keys.
- **Edits go both ways.** Anything the person changes on either device reaches the other.
- **Deletions carry over.** Removing a bank on the iPhone removes its data on the Mac. Deleting a rule,
  category, budget or manual asset on one device deletes it on the other.
- **Automatic.** No buttons in normal use; a Sync now button for when you want it.

## Non-goals

- The Mac linking banks itself. Not built, not planned for this work (see Approaches).
- Syncing with more than one other device, or with other people.
- Syncing Ask chat history. *Reversed on 2026-12-17: Ask conversations sync while each device's switch is on
  (`2026-12-17-ask-chat-design.md`). The guard changed on 2026-12-18.*
- A server of our own.

## Anti-goals (a failure even if sync "works")

- Any bank or money data readable by Apple, a network observer or anyone other than the two devices.
- Plaid access tokens, the client ID or the secret leaving the iPhone's Keychain.
- The Mac creating a Plaid Item (a duplicate link).
- An edit silently lost, or data from a demo reaching real data.
- Nearby connecting to, or accepting data from, any device other than the paired one.

## Constraints

- Plaid: tokens and the secret stay off other devices; prevent duplicate Items; data "encrypted in storage
  and during transit" with modern cryptography (Developer Policy); no handing data to a third party.
- Trial plan: 10 Items, deleting doesn't free a slot. Each linked bank uses one.
- No third-party dependencies (Apple frameworks only).
- Secrets in the Keychain only; never logged. Never commit real financial data; tests use synthetic data.
- The demo never touches real data, the Keychain or sync.
- iOS can't keep a listener running in the background; the Mac app has to be running to be reached.

## Approaches

**What syncs**

- A. Edits only; each device links its own banks. Rejected: linking a bank twice is a duplicate Item, which
  Plaid says to prevent and may bill twice; at some banks a second link "may" invalidate the iPhone's; linking
  each bank twice uses up Trial slots for good; it puts the secret and tokens on a second device; Plaid has no
  documented way for a Mac app with no server to run Link (webviews deprecated, Hosted Link expects a server
  and universal-link redirects); and edits could only be matched across links by guessing, since each link
  gets its own IDs.
- **B. The iPhone links banks and shares everything except logins and keys; edits go both ways. Picked.**
  One Item per bank, tokens on one device, IDs match exactly, nothing to build for Plaid on the Mac.
  Cost: the Mac is only as fresh as the last sync it received.

**How it travels**

- **iCloud: the app's private CloudKit database, using CloudKit's end-to-end encrypted fields. Picked.**
  *Updated 2026-12-11: the app now encrypts the copy itself, so Apple can't read it, with or without Advanced Data Protection (see `docs/superpowers/specs/2026-12-10-sync-encryption-design.md`).* Before that, it was end-to-end encrypted only with Advanced Data Protection on. It's the only iCloud option
  that wakes the iPhone in the background when something changes (CKSyncEngine with pushes). No QR needed:
  both devices are signed in to the same Apple ID.
- **Nearby: a direct connection, paired once by QR code. Picked.** Nothing leaves the two devices.
- Rejected: iCloud key-value storage (1 MB cap, not end-to-end encrypted), a file in iCloud Drive (doesn't
  reliably reach the phone in the background), any server.

## What the person sees

**iPhone, Settings › Sync** (and a **Sync** tab in the Mac's Settings window):

```
Sync
  ( ) Off
  ( ) iCloud      Works anywhere. End-to-end encrypted only with Advanced Data Protection on.
  ( ) Nearby      Directly between your iPhone and Mac. Nothing leaves them.
                  Paired with MacBook Pro · Unpair
  Synced 2 minutes ago · Sync now
```

*Superseded 2026-12-11 by `docs/superpowers/specs/2026-12-10-sync-encryption-design.md`: the iCloud line now reads
"Works anywhere. Encrypted on your devices with a key only your devices have. Apple can't read it." (with the recovery
key on: "Only your devices and your recovery key can open it."). Kept here as the v1 design.*

- **Turning on iCloud** on both devices is all it takes. If iCloud isn't signed in or iCloud Keychain is
  off, the row says so and stays off.
- **Nearby pairing:** the Mac shows a QR code (Settings › Sync › Pair iPhone); the iPhone scans it
  (Settings › Sync › Pair with Mac). After that it's automatic. The phone needs camera and Local Network
  permission; it asks the first time.
- **Status line:** last synced, with which device, or what's wrong ("Your Mac wasn't found. Open Finances
  on your Mac.", "iCloud is full.").
- **On the Mac while sync is on:** Link a bank, Fix login and Remove bank say "Do this on your iPhone".
  The toolbar Sync (⌘R) syncs with the iPhone. The Mac's own Plaid refresh is off.
- **Turning sync off or unpairing:** each device keeps what it has. On the Mac, a second choice removes the
  synced bank data from the Mac.
- **Delete all data** on one device deletes that device's data, turns sync off on it, and (iCloud) removes
  what that device uploaded. It never wipes the other device.
- **Demo:** sync pauses while a demo runs and resumes after. Demo data never syncs.

## What syncs

**From the iPhone only (bank data):** Plaid items (status, institution, last sync; never tokens or
cursors), accounts' bank fields, transactions' bank fields, balance readings, holdings, securities,
investment transactions, recurring streams, liabilities, card statements. This includes each transaction's
**automatic category and where it came from** (rule, merchant match, Apple Intelligence), as the owner
worked it out, so both devices show the same categories. The receiver never re-runs categorization on rows
it doesn't own. (Builder-check call: recomputing would let Apple Intelligence give different answers on
each device.)

**Both ways (edits):** a transaction's category and note (and any other field the person sets on a
transaction; the builder lists them from the models), an account's hidden / in-net-worth / name changes, categories, rules, merchant category
matches the person set, budgets and their notes, manual assets, statements imported on either device
(they become imported accounts on both; the importing device owns them), reviewed Ask place lists
("your coffee list"), dismissed rule suggestions, saved statement import formats.

**Shared settings:** look up prices for my funds, compare investments to the S&P 500, comparison months.

**Never:** Plaid keys and tokens, Face ID and lock, notifications, Keep chat history and the chats, widgets,
Ollama, demo state, caches (prices, merchant descriptions; each device rebuilds its own). *Since 2026-12-17 Ask
conversations are the exception: they sync while each device's switch is on; the switch itself stays on each device.*

Derived data (net worth by day, history checks) is recomputed on the receiver after each merge rather than
trusted from the other device. Categories are not recomputed (above).

## How it merges

- **Ownership:** every item (bank or imported statement) has an owner device, the one that linked or
  imported it. The owner is authoritative for that item's bank-side records. Today every Plaid item is owned
  by the iPhone.
- **Bank removal is always explicit; absence never deletes.** Each bundle lists the items its device owns,
  and removing a bank on the iPhone writes a removal stamp for it. The receiver deletes a bank's data only
  on that stamp. A missing or empty bundle, a fresh install, iCloud signed out or a demo removes nothing.
  Within a bank the owner still lists, the owner's rows are the truth, so rows it dropped go away, except
  that a bundle that would empty a bank the receiver has rows for is skipped for that bank (it's almost
  certainly a half-loaded state). When a bank goes, the edits on its transactions go with them.
  (Builder-check call.)
- **Delete all data** turns sync off before deleting, so nothing is sent and the other device keeps its
  copy. (Builder-check call, consistent with "never wipes the other device".)
- **Edits:** each edit records a stamp (what, when, which device, deleted or not). On merge, the newer stamp
  wins; a tie goes to the iPhone. A deletion is a stamp too, so it carries over and isn't resurrected.
  Transactions and accounts are stamped per field (a category change on the Mac and a note on the iPhone
  both survive); everything else per record. (Builder-check call.)
- **The first sync** is a union of both devices' data. Exact duplicates collapse: custom categories with the
  same name, rules with the same match and category. Manual assets, budgets lines and imported accounts are
  kept as they are. Edits made before sync existed have no stamp; where both devices have an unstamped edit
  to the same thing, the iPhone's wins. So nothing is lost silently, each device saves a protected copy of
  its data just before its first merge and then says what changed ("Your iPhone's version replaced 12
  changes made on this Mac"), with **Undo first sync** in Settings › Sync for 7 days, which restores the
  copy and turns sync off. (Builder-check call.)
- **Merging is safe to repeat** and both devices end up identical after syncing in either order.
- **The Mac's existing data** (from a restored backup or imported statements) merges in: restored Plaid
  items have the same IDs as the iPhone's, so the iPhone's copy replaces them and their "relink" banners go
  away; the Mac's imported accounts become shared.

## How it travels

**The sync bundle:** a versioned, compressed snapshot of what this device holds and owns plus its edit
stamps and shared settings. Full snapshots, not deltas, for now: the data is small (on the order of 1–5 MB
before compression) and a snapshot can't get out of step.

**iCloud:** CloudKit private database, a custom zone, CKSyncEngine. Each device keeps its own latest bundle
as one or more records (chunked to fit CloudKit's 1 MB record limit), every byte in encrypted fields. A
device uploads after a local change (after a short pause) and after each bank refresh, including the
iPhone's background refresh. Pushes tell the other device to fetch and merge. Both apps use one container
(`iCloud.com.example.money`).

**Nearby:** the Mac advertises a Bonjour service while Finances runs; the iPhone looks for it when Finances
opens, after a change, after a refresh and on Sync now (and tries during background refresh, best effort).
Peer-to-peer Wi-Fi is allowed, so no router is needed. Every byte is encrypted and authenticated with the
key from the QR code (32 random bytes made on the Mac, stored in each device's Keychain, this device only).
Each side proves it holds the key before anything is sent; anything else is dropped. The QR code holds the
key, the Mac's device ID and its service name.

## Security and privacy

- No bank data is readable outside the two devices: CloudKit encrypted fields for iCloud, the pairing key
  for Nearby. Nothing is logged except counts and timings.
  *Superseded 2026-12-11 (sync encryption design): the app seals each iCloud bundle itself with a key only the
  devices have, and Nearby uses a group key with a post-quantum inner layer; the QR holds a one-time join secret,
  never a key.*
- The bundle never contains Plaid tokens, the client ID, the secret, cursors or the Nearby key.
  *Superseded 2026-12-11 in part: still true of every bundle, but with the recovery key on, the main device puts the
  tokens and cursors in iCloud, sealed to the recovery key alone (sync encryption design, section 8).*
- Received bundles are decoded and validated before anything is written; a malformed or wrong-version bundle
  is rejected whole.
- Any bundle kept on disk uses the store's file protection and is excluded from backups.
- Nearby key: Keychain, this device only. Unpairing deletes it on that device.
  *Superseded 2026-12-11 (sync encryption design): there's no Nearby pairing key; each device keeps its identity and
  the group key in the Keychain, this device only, and leaving the group deletes them.*

## Setup this needs

- Both apps: iCloud (CloudKit) capability with the shared container, push notifications.
- iPhone: background mode for remote notifications; camera and Local Network usage descriptions; the
  Bonjour service type declared.
- Mac: the sandbox's incoming-connections permission (to accept the iPhone's connection).
- Both apps are personal builds run from Xcode, so both use CloudKit's Development environment; no schema
  deployment is needed. With a paid developer team, automatic
  signing should register `iCloud.com.example.money`. The Mac needs an explicit App ID instead of today's
  wildcard profile. If automatic signing can't do it, it's a click in Xcode's Signing & Capabilities.
  (Builder-check finding.)
- iCloud sync can only be fully tried on real devices signed in to iCloud.

## Testing

- MoneyCore unit tests (synthetic data): bundle round-trip; tampered or wrong-version bundles rejected; edit
  stamps win newest-first with the iPhone breaking ties; deletions carry over and stay deleted; owner
  replaces bank records and removed banks disappear only on a removal stamp; empty or missing bundles remove
  nothing; per-field transaction edits from both sides survive; first-sync duplicates collapse; unstamped first-sync conflicts; merge repeated and in
  either order converges; nothing secret ever in a bundle.
- Nearby end to end: the Mac app and the iOS Simulator on this Mac, paired with a debug-only "paste pairing
  code" in place of the camera.
- iCloud: build and run both with the capability; the end-to-end check needs real devices.
- The tests named under "Checked automatically" are required, with those exact function names.

## Checked automatically

`scripts/sync-guard/check.py` checks the code against the anti-goals and non-goals. It runs after every
Claude Code edit, when Claude or a subagent finishes a turn, and on every git commit (hooks in
`.claude/settings.json` and `.git/hooks/pre-commit`). `selftest.py` next to it proves each rule catches a bad
example and lets a good one through.

**Where sync code lives:** folders named `DeviceSync` (or files named `DeviceSync*`), in MoneyCore, the
iPhone app and the Mac app. That keeps it apart from the Plaid sync engine in `MoneyCore/.../Sync/`. Test
suites go in `MoneyCore/Tests/MoneyCoreTests/DeviceSync/` and are named `DeviceSync…Tests`.

**Blocked at once (forbidden code):**
- A1, readable by others: `CKAsset` or plain CloudKit fields (only `record.encryptedValues`); iCloud
  key-value storage or iCloud Drive (code or entitlements); App Transport Security turned off; printing; logs
  that interpolate anything but counts, sizes, durations, attempts, modes, states or error codes; files
  written without `.privateFile`.
- A2, secrets leaving the iPhone: Plaid tokens, keys, credentials or `transactionsCursor` in DeviceSync code;
  synchronizable Keychain items, or any Keychain class that isn't `…ThisDeviceOnly`, anywhere in the apps.
- A3 and the Mac-linking non-goal: DeviceSync calling Plaid at all; LinkKit, Link or token exchange anywhere
  in the Mac app; the Mac's LinkPresenter returning success; the MoneyMac target depending on LinkKit;
  `completeLink` or `exchangePublicToken` called outside the Plaid client, the sync engine and AppModel.
- A5, only the paired device: plain TCP or UDP, `tls: nil`, fixed hosts or addresses, MultipeerConnectivity.
- N2, one other device, no other people: CloudKit sharing or the public or shared database.
- Device-only settings: `ask.`, `lock.`, `notify.`, `ollama.`, `widgets.`, `demo.` or `plaid.` settings keys in
  DeviceSync code. (N3 has no name rule since 2026-12-18; its required test checks that the bundle carries Ask
  conversations only while that device's switch is on.)
- N4, no server: `URLSession`, `URLRequest` or web addresses in DeviceSync code.

**Required once DeviceSync is wired into an app** (a DeviceSync file under `Money/` or `MoneyMac/`), so the
engine can be built test-first in MoneyCore before that:
- DeviceSync code checks `isDemo` (A4).
- Nearby connections are keyed with `sec_protocol_options_add_pre_shared_key` (A5).
- `MoneyMac/App/MacSync.swift` checks DeviceSync before refreshing from Plaid (A3).
- These tests exist: `bundleNeverContainsSecrets`, `nearbyRejectsWrongPairingKey`,
  `malformedBundleIsRejectedWhole`, `missingOrEmptyBundleRemovesNothing`, `bankRemovedOnlyByRemovalStamp`,
  `editsFromBothDevicesSurvive`, `deletionsStayDeleted`, `mergeConvergesInEitherOrder`,
  `firstSyncKeepsAnUndoCopy`, `demoDataNeverSyncs`, `mergeNeverMovesBankOwnership`,
  `pairingKeepsOnlyOneDevice`, `bundleHoldsAskChatsOnlyWhileOnAndNoDeviceSettings` (named
  `bundleHoldsNoChatHistoryOrDeviceSettings` until 2026-12-18).

Once there are DeviceSync tests, the end-of-turn and commit checks run them (`swift test --filter
DeviceSync…`) whenever MoneyCore changed since they last passed, and a failure blocks too. If a turn is
blocked once and the problem is still there, the turn ends with a warning instead of looping; the commit
check has no such escape.

## Records to update

- DECISIONS.md: bank data now syncs from the iPhone (reverses "the Mac will link banks itself"); iCloud is
  an option (was out of scope), with why.
- SPEC.md: Sync section, the Mac's banks, security section, out-of-scope line.

## Left to the builder

Wire format and framing, chunk size, pause lengths, the handshake's exact construction (it must be mutual,
encrypted, authenticated and resist replay), error copy beyond the examples, and how the stamps table is
laid out.
