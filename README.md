# Finances

A clear picture of your money, kept on your own devices.

Finances is an iPhone and Mac app that brings your banks, cards and investments together. It works out spending, net
worth, budgets and bills right on your devices. There is no Finances server, and nothing is tracked.

<p>
  <img src="website/images/s-home1b.webp" width="200" alt="Home: net worth over time and this week's spending">
  <img src="website/images/s-spending.webp" width="200" alt="Spending: this month against last, by category">
  <img src="website/images/s-budget.webp" width="200" alt="Budget: free to spend and a safe amount per day">
  <img src="website/images/s-chat_answer.webp" width="200" alt="Ask: where the money went in November">
</p>

<sub>Every number above is from the app's demo: made-up banks, made-up money.</sub>

## What it does

- **Spending** by category and merchant, this month against last as it happens.
- **Net worth, day by day:** banks, cards, loans and investments in one total, with up to two years of history rebuilt
  from your transactions.
- **A budget you can keep:** free to spend, a safe amount per day, and your pace against last month.
- **Bills and subscriptions,** found for you and set on a calendar.
- **Investments** valued daily, with an optional S&P 500 line.
- **Ask:** type a question and get the exact number. Small models on the device work out which question you asked, and
  code works out the answer from your accounts, the same way the screens do. No AI writes the figures.
- **Notifications** for large or unusual charges, new subscriptions and price increases, and a recap of your week.
- **Reports, search, CSV import, CSV and Excel export, widgets,** and encrypted backups.
- **A Mac app** with the same pages. The iPhone keeps the bank links, and the Mac gets an encrypted copy through iCloud
  or Wi-Fi.
- **A `finances` command** that asks the running Mac app, so it shows the same numbers as the screens. It only reads,
  stays off until you turn it on, and asks for Touch ID. See the [command reference](website/docs.md).

## Privacy

- Accounts and history are stored on your iPhone and Mac, not on a server.
- Your iPhone is the only device that talks to your banks, through [Plaid](https://plaid.com).
- Apart from Plaid and sync, the only network call is optional: a public price source for your funds, which is sent
  only the ticker.
- Ask and transaction sorting use models on the device. On a Mac, a local [Ollama](https://ollama.com) model can sort
  instead.
- Sync between your devices is encrypted with a key only they have, so Apple can't read it.
- The app opens with Face ID or your passcode, and backups are encrypted with your password.
- No analytics.

[SPEC.md](SPEC.md) covers the details: security and privacy in section 11, device sync in section 12a.

## Status

Finances is in active development and isn't on the App Store yet. It runs on iOS 26 and macOS 26 or later.

## Building

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). [BUILDING.md](BUILDING.md) has the full steps,
including where your own Apple team and bundle IDs go.

```
xcodegen generate
open Money.xcodeproj
```

To try it without a bank, open Settings and start the demo. Real bank data needs your own Plaid keys, entered in
Settings and kept in the Keychain. Plaid's Trial plan covers up to 10 bank logins.

The logic lives in the `MoneyCore` Swift package, with over 2,000 tests:

```
cd MoneyCore && swift test --no-parallel
```

## What's where

| Folder | What's in it |
|---|---|
| `Money/` | The iPhone app (SwiftUI) |
| `MoneyMac/` | The Mac app |
| `MoneyWidgets/` | Home Screen and desktop widgets |
| `FinancesCLI/` | The `finances` command |
| `MoneyCore/` | The logic and its tests: money math, budgets, recurring bills, sync, Ask, import and export |
| `website/` | The website, with the command reference in `docs.md` |
| `tools/` | The Ask evaluation, the training for Ask's models, and small build tools |
| `scripts/sync-guard/` | Checks the code against sync's design rules; `check.py install-git-hook` runs them before each commit |
| `docs/superpowers/` | The plans and designs the features were built from |

[SPEC.md](SPEC.md) says what the app does and why. [DECISIONS.md](DECISIONS.md) records each decision, with its
date and reason.

## How it was built

Finances is built with [Claude Code](https://claude.com/claude-code). Claude wrote most of the code under the
author's direction, and the commits say so with a `Co-Authored-By` line.

## License

[MIT](LICENSE)
