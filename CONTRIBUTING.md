# Contributing to Finances

Thanks for your interest. Finances handles people's money, so changes go in carefully. This page says how.

## Before you start

- **Bugs and ideas:** open an [issue](https://github.com/hamzehbhamdan/Finances/issues). The templates ask for what's
  needed.
- **Code:** open an issue first and wait for a reply before you start a pull request, so no one spends time on a change
  that won't go in.
- **Security problems:** never in a public issue. See [SECURITY.md](SECURITY.md).

## Setting up

[BUILDING.md](BUILDING.md) covers XcodeGen, signing and your own Apple identifiers. You don't need Plaid keys: Settings
› Start demo runs the app on made-up banks.

Install the sync guard's pre-commit hook once. It checks every commit against sync's design rules and runs the sync
tests:

```bash
python3 scripts/sync-guard/check.py install-git-hook
```

## Making a change

- **Logic goes in `MoneyCore`, with tests.** The apps hold views and wiring. Write the test with the change.
- **No new dependencies.** Plaid's LinkKit is the only one. Ask in an issue before adding anything.
- **Never commit real financial data.** Fixtures are made up. Never log access tokens, secrets or full account numbers.
- **No identifiers in code.** Bundle IDs, App Groups and the iCloud container come from `AppIdentity`, never a literal
  (a test checks this).
- **Swift 6 with strict concurrency.** Keep files small and focused; split one that mixes unrelated jobs.
- **Comments say why,** in plain words.
- **Keep the docs true.** If a change makes a line of [SPEC.md](SPEC.md) untrue, fix the line. Record a decision or a
  change of behavior in [DECISIONS.md](DECISIONS.md), with the date and the reason.

## Before you open a pull request

```bash
cd MoneyCore && swift test --no-parallel
```

Then build both apps in Xcode (the `Money` and `MoneyMac` schemes). CI runs the tests, the sync guard and both builds
on every pull request.

In the pull request, link the issue, say what changed and why, and say how you tested it.

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
