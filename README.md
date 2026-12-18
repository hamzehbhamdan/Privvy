<p align="center">
  <img src="website/images/icon.png" width="128" height="128" alt="Finances app icon">
</p>

<h1 align="center">Finances</h1>

<p align="center">
  A clear picture of your money, kept on your own devices.
</p>

<p align="center">
  <a href="https://github.com/hamzehbhamdan/Finances/actions/workflows/ci.yml"><img src="https://github.com/hamzehbhamdan/Finances/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/platforms-iOS%2026%2B%20%7C%20macOS%2026%2B-lightgrey.svg?logo=apple" alt="Platforms: iOS 26+ and macOS 26+">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138.svg?logo=swift&logoColor=white" alt="Swift 6.2">
  <img src="https://img.shields.io/badge/Xcode-27-147EFB.svg?logo=xcode&logoColor=white" alt="Xcode 27">
  <img src="https://img.shields.io/badge/tracking-none-brightgreen.svg" alt="No tracking">
  <img src="https://img.shields.io/badge/App%20Store-coming%20soon-black.svg?logo=apple" alt="App Store: coming soon">
</p>

<p align="center">
  <img src="website/images/s-home1b.webp" width="200" alt="Home: net worth over time and this week's spending">
  <img src="website/images/s-spending.webp" width="200" alt="Spending: this month against last, by category">
  <img src="website/images/s-budget.webp" width="200" alt="Budget: free to spend and a safe amount per day">
  <img src="website/images/s-chat_answer.webp" width="200" alt="Ask: where the money went in November">
</p>

<p align="center"><sub>Every number in these screens comes from the app's demo: made-up banks, made-up money.</sub></p>

Finances is an iPhone and Mac app that brings your banks, cards and investments together. It works out spending, net
worth, budgets and bills right on your devices. There is no Finances server, and nothing is tracked.

## Contents

- [Features](#features)
- [Privacy](#privacy)
- [Getting started](#getting-started)
- [Command line](#command-line)
- [Project structure](#project-structure)
- [Documentation](#documentation)
- [Contributing](#contributing)
- [Security](#security)
- [License](#license)

## Features

- **Spending** by category and merchant, this month against last as it happens.
- **Net worth, day by day:** banks, cards, loans and investments in one total, with up to two years of history rebuilt
  from your transactions.
- **A budget you can keep:** free to spend, a safe amount per day, and your pace against last month.
- **Bills and subscriptions,** found for you and set on a calendar: paid, upcoming, late and payday.
- **Investments** valued daily, with an optional S&P 500 line.
- **Ask:** type a question and get the exact number. Small models on the device work out which question you asked, and
  code works out the answer from your accounts, the same way the screens do. No AI writes the figures.
- **Notifications** for large or unusual charges, new subscriptions and price increases, and a recap of your week.
- **Reports** for the whole year: income against spending, yearly totals, top merchants.
- **Search in plain words,** CSV import, CSV and Excel export, widgets, and encrypted backups.
- **A Mac app** with the same pages. The iPhone keeps the bank links, and the Mac gets an encrypted copy through iCloud
  or Wi-Fi.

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

## Getting started

### Requirements

- An iPhone on iOS 26 or later, and optionally a Mac on macOS 26 or later
- Xcode 27
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Build and run

```bash
git clone https://github.com/hamzehbhamdan/Finances.git
cd Finances
xcodegen generate
open Money.xcodeproj
```

To run on your own devices, put your Apple team and bundle ID prefix in `Config/Local.xcconfig`, which git ignores.
[BUILDING.md](BUILDING.md) has the details.

### Try the demo

Open Settings and tap **Start demo**. The app fills with made-up banks and money, so you can try every screen without
linking anything.

### Link real banks

Real bank data comes from Plaid, with your own Plaid keys. Enter them in Settings; they stay in the Keychain. Plaid's
Trial plan covers up to 10 bank logins.

### Run the tests

The logic lives in the `MoneyCore` Swift package, with over 2,000 tests:

```bash
cd MoneyCore && swift test --no-parallel
```

## Command line

The `finances` command asks the running Mac app, so it shows the same numbers as the screens. It only reads, stays off
until you turn it on, and asks for Touch ID.

```bash
finances summary
finances spending --by merchant
finances networth --history 1y
finances ask "what did I spend on groceries this month"
```

The [command reference](website/docs.md) lists every command and option.

## Project structure

| Folder | What's in it |
|---|---|
| [`Money/`](Money) | The iPhone app (SwiftUI) |
| [`MoneyMac/`](MoneyMac) | The Mac app |
| [`MoneyWidgets/`](MoneyWidgets) | Home Screen and desktop widgets |
| [`FinancesCLI/`](FinancesCLI) | The `finances` command |
| [`MoneyCore/`](MoneyCore) | The logic and its tests: money math, budgets, recurring bills, sync, Ask, import and export |
| [`website/`](website) | The website, with the command reference in `docs.md` |
| [`tools/`](tools) | The Ask evaluation, the training for Ask's models, and small build tools |
| [`scripts/sync-guard/`](scripts/sync-guard) | Checks the code against sync's design rules |
| [`docs/`](docs) | The sync design whose rules the sync guard checks |

## Documentation

- [SPEC.md](SPEC.md): what the app does and why
- [DECISIONS.md](DECISIONS.md): each decision, with its date and reason
- [BUILDING.md](BUILDING.md): Apple identifiers, signing and builds
- [Command reference](website/docs.md): the `finances` command

## Contributing

Bug reports and ideas are welcome as [issues](https://github.com/hamzehbhamdan/Finances/issues). For code, please open
an issue before you start, so we can agree on the change first. [CONTRIBUTING.md](CONTRIBUTING.md) has the details.

## Security

Please don't report security problems in a public issue. [SECURITY.md](SECURITY.md) says how to report one privately.

## License

Finances is released under the [MIT License](LICENSE).
