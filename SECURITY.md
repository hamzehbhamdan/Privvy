# Security

Finances holds people's bank data, so security reports are taken seriously.

## Reporting a problem

Please don't open a public issue. Report it privately instead: on this repository's **Security** tab, choose
**Report a vulnerability**. Only the maintainer can see the report.

Include what you found, how to reproduce it, and what an attacker could do with it. Use made-up data in examples, never
real account numbers or balances.

You'll get a reply as soon as possible. Once a fix is in, the advisory is published, with credit to you unless you'd
rather stay anonymous.

## Supported versions

Finances has no releases yet. Reports should be against the `main` branch.

## What's in scope

- Data stored on the device: the store, the Keychain, App Group files and encrypted backups
- Sync between the iPhone and the Mac, over iCloud or Wi-Fi, and the recovery key
- How Plaid tokens and secrets are kept
- The `finances` command line and its access to the Mac app
- Anything that sends data off the device that shouldn't leave it

Problems in Plaid's or Apple's own services belong with them.

## How it's built

[SPEC.md](SPEC.md) describes the design: security and privacy in section 11, device sync in section 12a.
