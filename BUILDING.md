# Building Finances

Finances is an iPhone app and a Mac app (with widgets and a `finances` command-line tool), built from `project.yml`
with [XcodeGen](https://github.com/yonaskolb/XcodeGen). The generated `Money.xcodeproj` isn't kept in git.

## Your Apple identifiers

The repo holds placeholders (`com.example`, team `ABCDE12345`) in `Config/Shared.xcconfig`. Put your own in
`Config/Local.xcconfig`, which git ignores:

```
BUNDLE_ID_PREFIX = com.yourname
DEVELOPMENT_TEAM = YOURTEAMID
```

Your team ID is in Xcode › Settings › Accounts. Every identifier is built from these two values:

- bundle IDs: `<prefix>.money` (iPhone), `<prefix>.money.mac`, `<prefix>.money.widgets`, `<prefix>.money.mac.widgets`,
  `<prefix>.money.cli`
- App Groups: `group.<prefix>.money` on the iPhone; `<team>.<prefix>.money` and `<team>.<prefix>.money.cli` on the Mac
- iCloud container: `iCloud.<prefix>.money`
- Keychain items and logs: named from `<prefix>.money`

Choose them once. Changing either value on a device that already has Finances installed strands its data: its
Keychain items, App Group files and iCloud records are found by these names.

## Build

```
xcodegen generate
open Money.xcodeproj
```

With automatic signing, Xcode registers the App IDs for your team. The first time, you may need to add the iCloud
container and the iPhone's App Group to your team in Xcode's Signing & Capabilities or on developer.apple.com.

From the command line:

```
xcodebuild -project Money.xcodeproj -scheme MoneyMac build
xcodebuild -project Money.xcodeproj -scheme Money -destination generic/platform=iOS build
cd MoneyCore && swift test --no-parallel
```

Without `Config/Local.xcconfig` the placeholders apply: `xcodegen generate` and the MoneyCore tests still work, but
signing fails, because the placeholder team isn't yours.
