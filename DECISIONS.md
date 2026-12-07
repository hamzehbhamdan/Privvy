# Decisions

Format: date · decision · why.

- 2026-12-06 · D1: Plaid client_id and secret live in the Keychain on the device (`AfterFirstUnlockThisDeviceOnly`). · Each person uses their own Plaid keys, kept on their own iPhone behind Face ID, so there is no server of ours. If the phone is lost, rotate the secret in the Plaid dashboard.
- 2026-12-06 · D6: Income-to-categories flow diagram moves to v2. · Keeps v1 small.
- 2026-12-06 · D7: Store and Keychain use "until first unlock" protection. · Background sync must run while the phone is locked.
- 2026-12-06 · D8: Release order v1 (accounts, spending, net worth) → v1.1 budget → v1.2 AI. · Smaller first version.
- 2026-12-06 · S0: Recurring Transactions is not in Plaid's Trial product list, so the local recurring detector is the primary source until proven otherwise. · Plaid billing docs.
- 2026-12-06 · Logic, Plaid client, sync engine and SwiftData store live in a local Swift package `MoneyCore`; the Xcode app target holds only UI, LinkKit, Face ID and background tasks. · `swift test` runs the calculator tests on macOS in seconds without a simulator. Deviation from the single-app-target layout in spec section 4.
- 2026-12-06 · Project file generated with XcodeGen from `project.yml`. · Keeps the project file reviewable and avoids merge pain in a hand-edited pbxproj. XcodeGen is a build tool on the Mac, not an app dependency.
- 2026-12-06 · Screen titles use the system serif (New York) instead of bundling Newsreader. · Avoids downloading font files during the build; swap in Newsreader later by adding the .ttf files and one line in `Design/Typography.swift`.
- 2026-12-06 · Plaid LinkKit pinned from 6.5.10 (latest stable; 7.0 is still beta).

## 2026-12-06: Ask lives in the tab bar accessory, not a floating button
The spec puts Ask in a floating button at the bottom right. On every screen it covered right-aligned amounts
(balances, budget targets), and a sixth `Tab(role: .search)` overflowed into "More". Ask is now an
"Ask about your money" bar in `tabViewBottomAccessory`, directly above the tab bar, opening the Ask sheet.

## 2026-12-06: Net worth change is like for like
Plaid gives no investment history, so a brokerage's first reading appears as a jump in net worth. When a range starts
before the first investment reading, `NetWorthSeries.change` compares cash and debts only and reports
`investmentsSince`. Home shows "cash and debts since …" with "Investments tracked from …"; Ask states the caveat.

## 2026-12-06: Lock in its own window
SwiftUI sheets draw above root overlays, so the lock and privacy cover live in a UIWindow at alert level + 1 that
takes key status while shown and covers synchronously on `UIScene.willDeactivate`.

## 2026-12-06: Widgets read a small snapshot, amounts show without Face ID
Widgets (Safe to spend, Net worth, At a glance; Home Screen and Lock Screen) read `widget-snapshot.json` from the App
Group `group.com.example.money`, written after every reload and background sync. It holds totals only: net worth,
month change, a 30-point sparkline, budget totals and up to four upcoming bills by name. No tokens, account IDs or
account numbers. File protection matches D7 so the timeline can refresh while locked.
Widgets can't ask for Face ID, so anything on the Home Screen is visible to whoever holds an unlocked phone. Amounts are
`.privacySensitive()` (redacted on the locked Lock Screen when "Allow access when locked" is off), and Settings has
"Show amounts in widgets"; turning it off deletes the snapshot and the widgets say "Open Money to update".
Tapping a widget opens the matching tab through the `money://` URL scheme.
