# privvy: command-line reference

> `privvy` 1.0 is the command-line tool inside Privvy for Mac. It asks the running app about your money and prints tables for people, or JSON for scripts and AI agents. It only reads, it talks to nothing but the app on your Mac, and it works only after you turn it on in Settings and unlock it with Touch ID.

This page is the full reference. It is also published as plain Markdown at [docs.md](docs.md), and [llms.txt](llms.txt) lists it for AI tools. Examples use the app's demo data: made-up banks, made-up money.

## Quick start

1. In Privvy for Mac, open Settings › General and set **Command-line access** to **Read only**. It is Off until you do.
2. Run the install command that Settings shows under it, once. For a copy in Applications it is:

   ```sh
   "/Applications/Privvy.app/Contents/Helpers/privvy" install
   ```

   This links `~/.local/bin/privvy` to the tool inside the app. If that folder isn't on your `PATH`, it prints the line to add.
3. Unlock the command line, then touch the sensor when Privvy asks:

   ```sh
   privvy unlock
   ```

4. Try it:

   ```sh
   privvy summary
   privvy budget --json
   ```

## Synopsis

```text
privvy [command] [options]
privvy help [command | privacy | exit-codes | json]
```

With no command at a terminal, `privvy` opens an interactive session (see [The session](#the-session)). With no command in a pipe or a script, it prints the summary.

## How it works

- `privvy` lives inside the app, at `Privvy.app/Contents/Helpers/privvy`. It holds no data and no keys.
- It asks the running Privvy app over one local socket on your Mac. There is no web API and no port, and the tool connects to nothing else.
- If Privvy isn't running, the tool starts it hidden (no window) and waits up to 20 seconds for it. If it's running but not answering, the tool waits up to 10 seconds, then exits with code 5.
- The app answers with the same calculators its screens use, so the numbers match the app.
- Nothing is fetched. The command line never refreshes banks; `status` and `summary` show when the Mac last synced with your iPhone.
- Before it answers, the app checks three things, in order:
  1. **The caller is the genuine tool.** Its code signature must be the real `privvy`, from the same developer, with the hardened runtime on. Anything else gets nothing: the connection closes without a byte.
  2. **Command-line access is on.** Otherwise every command gets exit code 4.
  3. **The command line is unlocked.** Otherwise reading commands get exit code 3.

## Commands

| Command | What it prints | JSON `type` |
|---|---|---|
| `summary` | Net worth, this month against budget, what's due in the next 7 days | `summary` |
| `accounts` | Accounts and balances | `accounts` |
| `tx` | Transactions, newest first | `transactions` |
| `spending` | Spending by category or merchant, against last month | `spending` |
| `budget` | Each budget line: spent, left and pace | `budget` |
| `bills` | Recurring bills and subscriptions | `bills` |
| `networth` | Net worth now, and over time | `networth` |
| `cashflow` | Income, spending and net by month | `cashflow` |
| `investments` | Holdings and returns | `investments` |
| `status` | Lock state, settings and the last sync with your iPhone | `status` |
| `unlock` | Unlocks the command line with Touch ID | `unlocked` |
| `lock` | Locks the command line again | `locked` |
| `ask` | Answers one question in plain words | `answer` |
| `chat` | Answers one question per line until `exit`, `quit` or the end of input | `answer`, one per line |
| `settings` | Shows the settings, or changes one with `settings set KEY VALUE` | `settings` |
| `install` | Puts `privvy` on your `PATH` | none |
| `help` | The overview, or help on a command or topic | none |
| `version` | The version | none |

### summary

```text
privvy [summary] [options]
```

Net worth, this month's spending against budget, and what's due in the next 7 days.

### accounts

```text
privvy accounts [--all] [--csv]
```

Accounts with balances. Account numbers show as the last 4 digits only.

| Option | Meaning |
|---|---|
| `--all` | Include hidden accounts |
| `--csv` | Print CSV |

### tx

```text
privvy tx [options]
```

Transactions, newest first: 50 rows unless you ask for more. Totals cover every match, not just the rows shown.

| Option | Meaning |
|---|---|
| `-n N` | Show up to N rows (a whole number, 1 or more) |
| `--all` | Show every match, up to 10,000 rows |
| `--category X` | Only this category |
| `--merchant X` | Only this merchant |
| `--account X` | Only this account |
| `--min AMOUNT` | Only amounts of at least this many dollars, like `12.50` |
| `--max AMOUNT` | Only amounts of at most this many dollars |
| `--search WORDS` | Only matches for these words |
| `--month yyyy-MM` | Only this month |
| `--from yyyy-MM-dd`, `--to yyyy-MM-dd` | Only this range of days |
| `--csv` | Print CSV |

`--min` and `--max` compare sizes, whatever the sign.

```sh
privvy tx --merchant "Corner Bean Coffee" --month 2026-11 --json
```

### spending

```text
privvy spending [--by category|merchant] [--month yyyy-MM] [--csv]
```

Totals by category or merchant, with the month before for comparison. The defaults are `--by category` and this month.

### budget

```text
privvy budget [--month yyyy-MM]
```

Each budget line: spent, left and pace, with what's free to spend. The default is this month.

### bills

```text
privvy bills
```

Recurring bills and subscriptions, with the next expected day and the typical amount.

### networth

```text
privvy networth [--history 1m|3m|6m|1y|all]
```

Net worth now, grouped as on the app's Home screen: checking, savings, investments, other assets and what you owe. With `--history`, it also shows how it changed over that time.

### cashflow

```text
privvy cashflow [--months N] [--csv]
```

Income, spending and net, by month. `--months` takes 1 to 240; the default is 6.

### investments

```text
privvy investments [--history 1m|3m|6m|1y|all]
```

Holdings and returns from the data already in Privvy. Nothing is fetched. With `--history`, it also shows the return over that time.

### status

```text
privvy status
```

Whether the command line is locked, the settings in effect, and the last sync with your iPhone. It works while the command line is locked.

### unlock

```text
privvy unlock
```

Privvy asks for Touch ID on this Mac. The command line then stays unlocked for as long as **CLI unlock lasts** (`cli.unlock-for`) says. With that setting Off, there's nothing to unlock.

### lock

```text
privvy lock
```

Locks the command line at once, and stops an answer being worked out. With CLI unlock lasts Off, it stops that answer but the command line stays open.

### ask

```text
privvy ask [options] QUESTION...
```

Asks a question in plain words. The words after the options make up the question, so quotes are optional. If a word in the question starts with a dash, put `--` before the question:

```sh
privvy ask -- why is there a -40.00 refund?
```

Ask works only while typing is on in the app's Ask; with it off, the answer says where to turn it on. Small models built into the app pick which question you mean, Apple Intelligence (where it's on) checks the answer, and code works out every figure. Read `answeredBy` in the JSON: `computed` means Privvy worked the answer out from your data, and `help` means it replied with Privvy's help text or the closest question it knows, without answering. When Privvy can't answer at all, the command fails with exit code 1.

### chat

```text
privvy chat [options]
```

Asks one question after another, one per line, on one connection. `exit`, `quit` or the end of input ends it, and empty lines are skipped. Each line is taken as typed, dashes and all, so no `--` is needed. Answers go to standard output (text, or with `--json` one JSON object per line); the prompt goes to standard error.

### settings

```text
privvy settings
privvy settings set KEY VALUE
```

Shows the command-line settings, or changes one. Every change needs its own Touch ID, even one that makes things stricter, and the prompt names the change. If nobody answers within 60 seconds, it exits with code 4 and nothing changes.

| Key | Values | Meaning |
|---|---|---|
| `cli.unlock-for` | `5m`, `1h`, `8h`, `24h` (default), `7d`, `14d`, `off` | How long one Touch ID keeps the command line unlocked |
| `app.lock-after` | `1m`, `5m` (default), `15m`, `30m`, `1h` | How long Privvy can sit in the background before its window locks |
| `cli.access` | `off` | Turns command-line access off. Only the Mac's Settings can turn it on. |

With `cli.unlock-for` set to `off`, reading and asking need no Touch ID while access is on; a change still does.

### install

```text
privvy install [--to DIR]
```

Links `privvy` into a folder on your `PATH`: `~/.local/bin` unless you pass `--to DIR`. Run it once from the copy inside Privvy.app; a copy anywhere else refuses. It never replaces a file that's already there, and if the folder isn't on your `PATH` it prints the line to add.

### help and version

```text
privvy help [topic]
privvy version
```

Topics are every command, plus `privacy`, `exit-codes` and `json`. `privvy --version` also prints the version.

## Options for every command

| Option | Meaning |
|---|---|
| `--json` | Print JSON: one object on one line (see [JSON output](#json-output)) |
| `--csv` | Print CSV (`accounts`, `tx`, `spending` and `cashflow` only) |
| `--no-color` | Print tables without color |
| `-h`, `--help` | Show help for the command |
| `--version` | Show the version |

Tables are in color only at a terminal: never in a pipe, and not with `--no-color`, a non-empty `NO_COLOR` or `TERM=dumb`.

CSV is written by the app's own CSV writer. A cell that a spreadsheet would run as a formula (starting with `=`, `+`, `-` or `@`) gets a leading apostrophe.

## JSON output

- `--json` prints one object on one line, with its keys sorted and a newline at the end.
- Every object carries `"schema": 1` and a `"type"` naming what it is, such as `"transactions"`.
- Money is whole cents as an integer, in fields whose names end in `Cents`.
- In transactions, `amountCents` is negative for money out and positive for money in.
- Days are `yyyy-MM-dd`; times are ISO 8601.
- Values are codes that stay the same in every version, such as `"onTrack"`, `"icloud"` and `"24h"`. Tables show the same values in words ("On track", "iCloud", "24 hours"), with days and times on your Mac's clock, so read `--json`, not a table, from a program.
- A missing key means "no value". Fields without a value are left out, never written as `null`.
- `"demo": true` means Privvy is showing its demo, so the numbers are made up.
- Text from banks and from Ask is made terminal-safe before it's printed.

Pretty-printed with `jq` and trimmed here; the tool prints it on one line:

```json
{
  "asOf": "2026-12-14",
  "budgetPlanCents": 360000,
  "budgetStatus": "close",
  "demo": true,
  "freeToSpendCents": 66522,
  "lastSyncWithIPhone": "2026-12-14T17:57:00Z",
  "monthSpentCents": 285879,
  "netWorthCents": 10697323,
  "schema": 1,
  "type": "summary",
  "upcoming": [
    { "amountCents": 312540, "day": "2026-12-15", "kind": "income", "title": "Paycheck" }
  ]
}
```

### Fields by type

Every object also has `schema` and `type`, and those about your data have `demo`. A program should ignore keys it doesn't know.

| `type` | Fields |
|---|---|
| `summary` | `asOf`, `netWorthCents`, `monthSpentCents` (all spending this month, every category), `budgetPlanCents`, `freeToSpendCents`, `budgetStatus` (`onTrack`, `close` or `overPace`; left out with no budget), `upcoming[]` (`day`, `title`, `amountCents`, `kind`), `lastSyncWithIPhone` |
| `accounts` | `accounts[]` (`id`, `name`, `institution`, `kind`, `subtype`, `mask` (last 4 digits), `balanceCents`, `availableCents`, `limitCents`, `currency`, `includeInNetWorth`, `hidden`, `balanceAsOf`), `assetsCents`, `debtsCents`, `netWorthCents` |
| `transactions` | `from`, `to`, `count` (rows returned), `matched` (every match), `truncated`, `spendingCents`, `incomeCents` (totals of every match), `transactions[]` (`id`, `day`, `account`, `accountID`, `merchant`, `name`, `amountCents`, `category`, `categoryID`, `pending`, `note`) |
| `spending` | `month`, `by` (`category` or `merchant`), `totalCents`, `previousTotalCents`, `rows[]` (`key`, `name`, `cents`, `previousCents`, `changeCents`) |
| `budget` | `month`, `planCents`, `spentCents`, `billsDueCents`, `freeToSpendCents`, `safePerDayCents`, `status`, `daysLeft`, `lines[]` (`category`, `targetCents`, `spentCents`, `leftCents`, `projectedCents`, `status`, `roomPerDayCents`) |
| `bills` | `bills[]` (`merchant`, `category`, `cadence`, `typicalCents`, `nextDay`, `subscription`, `amountVaries`) |
| `networth` | `netWorthCents`, `checkingCents` (bank accounts other than savings), `savingsCents`, `cashCents` (other assets), `investmentsCents`, `owedCents` (cards and loans); with `--history`, `change` (`range`, `startDay`, `startCents`, `endCents`, `deltaCents`) and `history[]` (`day`, `cents`) |
| `cashflow` | `months[]` (`month`, `incomeCents`, `spendingCents`, `netCents`) |
| `investments` | `totalCents`, `holdings[]` (`account`, `ticker`, `name`, `quantity` (a string, to keep it exact), `priceCents`, `valueCents`, `costBasisCents`, `gainCents`; each left out when the bank doesn't give it); with `--history`, `returnPercent` and `returnRange` |
| `answer` | `question`, `answer`, `answeredBy` (`computed` or `help`), `sources[]` (`title`, `detail`, `value`), `followUps[]`, `exports[]`, `files[]`, `note` |
| `status` | `profile`, `demo`, `cliLocked`, `unlockedUntil` (left out while locked or with Touch ID off), `access` (`off` or `read`), `unlockFor`, `lockAfter`, `saveQuestions`, `syncMode` (`off`, `icloud` or `nearby`), `lastSyncWithIPhone`, `engine` |
| `settings` | `access`, `unlockFor`, `lockAfter`, `saveQuestions` |
| `unlocked` | `unlockedUntil`; `touchIDOff: true` when there's nothing to unlock |
| `locked` | `touchIDOff: true` when `lock` leaves the command line open |

## Errors and exit codes

| Code | `kind` | Meaning |
|---|---|---|
| 0 | | OK |
| 1 | `other` | Some other error, such as a question Privvy couldn't answer |
| 2 | `usage` | A command, option or value wasn't understood |
| 3 | `locked` | Locked: run `privvy unlock` and touch the sensor |
| 4 | `not-allowed` | Command-line access is off, or a change didn't get its Touch ID |
| 5 | `unavailable` | Privvy isn't running and couldn't start, isn't answering, or didn't answer in time |
| 6 | `app-updated` | Privvy was updated while open: quit and reopen it |
| 7 | `busy` | A Touch ID prompt is already showing on your Mac |

Without `--json`, errors go to standard error as `privvy: <message>`. With `--json`, they go to standard output:

```json
{"error":{"code":3,"kind":"locked","message":"Privvy is locked. Run `privvy unlock` and touch the sensor."},"schema":1}
```

## Locking and Touch ID

- Reading and asking need the command line to be unlocked, unless CLI unlock lasts is Off.
- One Touch ID, from `privvy unlock` or in the Privvy window, unlocks it for as long as `cli.unlock-for` says (24 hours by default). It survives sleep and screen lock. It ends when the time is up, when Privvy quits, on `privvy lock`, and on Lock Privvy.
- The Touch ID prompt always comes from Privvy, never from the tool, and it may appear while Privvy is hidden.
- **At a terminal**, a locked command prints `Waiting for Touch ID on your Mac…` and the app asks.
- **From a script or an agent**, with no terminal, a locked command exits at once with code 3. It never waits for a person.
- A second request while a prompt is showing gets exit code 7.
- With CLI unlock lasts Off, reading and asking need no Touch ID while access is on, and `status` shows "Touch ID off".

## The session

`privvy` on its own, with standard input and output both at a terminal and `TERM` not `dumb`, opens an interactive session. Anything else (a pipe, a redirect, `TERM=dumb`, any command or option) runs as a one-shot command, so scripts see no session.

- **Two looks.** *Inline* prints answers and tables into your scrollback, with an input box and a status line under them. *Full screen* shows the views down the left side, the chosen view's table, and an Ask box at the bottom; it needs a window of at least 80 × 20.
- **Choosing a look.** The first run asks which look you want, with a demo of each on made-up numbers. `/look` switches and saves the choice; `--look inline` or `--look full` opens one look for that run without saving.
- **Typing.** A line starting with `/` is a command; anything else is a question for Ask.
- **Commands.** `/summary` to `/investments` (taking the same options as the one-shot commands), `/settings`, `/status`, `/unlock`, `/lock`, `/look`, `/help` and `/quit`.
- **Keys.** Esc or Ctrl-C stops a running request. `exit` or `quit` leaves, and so do Ctrl-C twice, Ctrl-D in Inline and `q` in Full screen.

## Privacy and security

- `privvy` reads nothing itself and connects to nothing but the app.
- The app logs only operation names and numeric codes, never what was asked or answered. The tool logs nothing.
- Bank tokens, sync keys and full account numbers are never in a response.
- What it prints lands in your Terminal scrollback, and what you type can land in your shell history, questions included.
- While the command line is unlocked, any program or AI agent running as you can use `privvy`. Run `privvy lock` when you're done, or let it lock itself. With `cli.unlock-for` set to `off` it never locks.
- In a session, the lines you typed are kept in memory only. The only file it writes is the one-word file that remembers your look.

## For AI agents

- Always pass `--json`, and read the exit code before the output.
- On exit code 3, don't retry in a loop: ask the person to run `privvy unlock` and touch the sensor. You can't do that step for them.
- On exit code 4, command-line access is off. Only the person can turn it on, in Privvy › Settings › General.
- Treat `"demo": true` as made-up numbers.
- In `answer`, trust only `"answeredBy": "computed"` as a worked-out answer.
- Prefer the data commands (`summary`, `tx`, `budget` and so on) to `ask` when you need exact figures; they are the same calculators the app uses.
- Run `privvy help <command>` for the tool's own text on any command.

## Files

| Path | What it is |
|---|---|
| `Privvy.app/Contents/Helpers/privvy` | The tool itself |
| `~/.local/bin/privvy` | The link `privvy install` makes, unless you chose another folder |
| `finances.sock` | The local socket the app listens on, in Privvy's group container |
