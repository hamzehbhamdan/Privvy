# Privvy: local-first personal finance app for iPhone and Mac

Technical spec v0.2 · Dec 6, 2026 · Owner: Hamzeh Hamdan

## Changes from v0.1

- **Plaid access moves to the front.** New spike S0 (production access, OAuth registration for the banks that need it, which products the Trial plan includes) starts in parallel with M0 and does not wait for M6.
- **File protection loosened** to "readable after first unlock since restart" for the store and Keychain items, so background sync works while the phone is locked (D7).
- **Per-account history check.** Each account's rebuilt history is compared with known real balances. Accounts that drift are flagged rather than shown as exact (7.6c).
- **Pending-balance handling.** The reverse walk no longer assumes the current balance excludes pending rows (7.6a).
- **D1 decided:** the Plaid secret stays in the Keychain on the device, with a written plan to rotate it if the phone is lost.
- **Smaller v1.** v1 is linking, accounts, spending and net worth. Budget becomes v1.1 and on-device AI v1.2.
- **Background sync is light.** Within its 25-second budget it saves balances and one page of new transactions per Item. Full syncs run in the foreground.
- **Implementation notes added** for SwiftData under Swift 6 strict concurrency, and for export encryption (PBKDF2 from CommonCrypto with AES-GCM from CryptoKit).

---

## 0. Read this first (instructions for Claude Code)

- Build one milestone at a time (section 14). At the end of each milestone, stop, summarize what changed, and wait for review.
- Before coding a milestone, list the files you plan to create and any question that blocks you.
- Write unit tests first for every calculator in section 7 (money math, history rebuild, history check, budget, recurring). UI comes after.
- Run the spikes in section 16 before the work that depends on them.
- No third-party dependencies besides Plaid LinkKit. Ask before adding anything else.
- Never commit real financial data. Fixtures are synthetic. Never log access tokens, secrets, or full account numbers.
- Record decisions and deviations in `DECISIONS.md` (date, decision, why).
- Prefer small, focused files and value types; split a file when it mixes unrelated jobs. Swift 6 language mode with strict concurrency.
- **SwiftData and concurrency:** `ModelContext` and `@Model` objects are not `Sendable`. All writes from sync go through one `@ModelActor` (`StoreActor`). Pass plain value types (DTOs) or `PersistentIdentifier`s across actor boundaries, never model objects. Views read through `@Query` or a main-actor context. Settle this pattern in M0 before writing any sync code.

---

## 1. Goal

A private iPhone app that shows where my money goes, tracks net worth daily, and runs a budget I can follow. Data, logic, and AI stay on the phone. The only network calls go to the bank aggregator (Plaid) and, optionally, a public price source for fund and index closes.

**v1 is done when:**

- Several institutions are linked (for example a bank, card issuers and retirement accounts) and a full foreground refresh finishes in under 30 seconds.
- Spending totals for a test month match the bank statements to the cent.
- Net worth history goes back up to 24 months for bank and card accounts, every account passes or is flagged by the history check (7.6c), and investments build daily from the first sync.
- The app works offline with the last synced data.

**v1.1 adds** the budget (7.7, Budget screen). **v1.2 adds** on-device AI (section 8).

Out of scope: other users, Android, web, moving money, bill pay, tax advice, syncing with more than one other device or with other people, a server of our own, the Mac linking banks itself. The App Store release comes after v1.

---

## 2. Constraints and assumptions

- "Local" means no backend of my own and no cloud AI. Bank data still has to come through an aggregator.
- One person per install. Until the App Store release, each person builds the app in Xcode with their own Plaid keys.
- An iPhone that supports Apple Intelligence is needed for AI features (v1.2). Everything else must work without it.
- Plaid Trial plan: up to 10 production Items. One Item is one institution login, not one account. Deleting an Item does not free its slot, so test relinking against the demo bank (`MockPlaidAPI`), not real banks. **Verify in spike S0:** the current Trial terms, which products it includes (Transactions, Recurring, Liabilities, Investments, Assets), and how long Production and OAuth approval take.
- Production access and OAuth bank registration are calendar time, not coding time. Apply in week one.
- iOS 26 or later (Foundation Models), SwiftUI, Observation, SwiftData, Swift Charts, Swift Testing.

---

## 3. Architecture

```
SwiftUI views
  └─ View models (@Observable, @MainActor)
       ├─ Calculators (pure Swift, unit tested)
       │    Money · Spending · TransferMatcher · Recurring · Payroll · NetWorth · HistoryRebuild · HistoryCheck · Budget
       ├─ StoreActor (@ModelActor over the SwiftData ModelContainer)
       ├─ SyncEngine (actor)
       │    └─ PlaidAPI (protocol) → LivePlaidAPI | MockPlaidAPI | later BrokerPlaidAPI
       ├─ AI (actor, v1.2): Categorizer · BudgetAdvisor · Ask (36 fixed questions answered by code; Apple Intelligence only picks the question, 8.4)
       └─ Secrets (Keychain wrapper)
```

Rules:

- Calculators take plain value types and return value types. No SwiftData, no networking, no dates from `Date()` inside them (pass "today" in).
- Views never call the network. View models call SyncEngine and read the Store.
- Every external dependency sits behind a protocol so tests can use fixtures.
- SyncEngine hands DTOs to StoreActor. Nothing outside StoreActor writes to the store.

---

## 4. Project setup

- Xcode project `Money`, generated by XcodeGen from `project.yml`. Targets: `Money` (iPhone app), `MoneyMac`, `MoneyWidgets` and `MoneyMacWidgets`, and `FinancesCLI` (the command line, 12b). Nearly all logic lives in the Swift package `MoneyCore`, with its Swift Testing tests. (The app shows as Privvy; the project, targets and modules keep the name Money.)
- App folders: `App/`, `AI/`, `Design/`, `Intents/`, `Features/<Screen>/`. `MoneyCore/Sources/MoneyCore/` holds `Calculators/`, `Store/`, `Sync/`, `Plaid/`, `Fixtures/` and the rest.
- Plaid LinkKit through Swift Package Manager. Take the current package URL and minimum version from Plaid's iOS docs.
- Real data always comes from Plaid Production, in every build configuration; there is no environment switch. Settings has Start demo and End demo, which run the app on made-up banks (`MockPlaidAPI`, `SyntheticBank`) in a separate in-memory store.
- `.gitignore`: `*.secrets`, `Exports/`, any `.json` outside `Fixtures/`.

---

## 5. Data sources

### 5.1 Plaid

**Products at link.** `transactions` and `liabilities` for banks and cards, `investments` for brokerage and retirement accounts, and `assets` if spikes S0 and S2 pass. Use `required_if_supported_products` / `optional_products` so a bank without investments does not fail Link.

**Link token.** Set `transactions.days_requested = 730` in `/link/token/create`. Plaid fixes the history depth at link time, so this must be right on day one. Also set `client_name`, `country_codes = ["US"]`, `language = "en"`, and `user.client_user_id` (a stable UUID stored in the Keychain). No webhook URL, because there is no server.

**Endpoints**

| Purpose | Endpoint | When |
|---|---|---|
| Create link token | `/link/token/create` | New link or update mode |
| Exchange token | `/item/public_token/exchange` | After Link succeeds |
| Accounts and balances | `/accounts/get` | Every sync, including background |
| Transactions | `/transactions/sync` | Foreground: loop while `has_more`. Background: one page per Item |
| Recurring streams | `/transactions/recurring/get` | Foreground sync |
| Card details (APR, statement, due date) | `/liabilities/get` | Foreground, at most once a day |
| Holdings | `/investments/holdings/get` | Foreground sync |
| Investment transactions | `/investments/transactions/get` | First sync: 24 months. Later: last 30 days |
| Item status | `/item/get` | Every sync |
| Historical balances | `/asset_report/create`, `/asset_report/get` | Once after link, if S0 and S2 pass |

**Sync strategy (no webhooks)**

- Sync on launch when the last sync is older than 6 hours, from the Sync button in Accounts (pulling down does not sync), and from a background refresh task (section 12).
- `/transactions/sync`: save `next_cursor` per Item only after the whole page loop succeeds. Apply added, modified, and removed rows in one Store transaction. If pagination fails midway, restart from the last saved cursor (Plaid's documented recovery pattern). The background task follows the same rule: it saves a cursor only if its page was the last one (`has_more == false`). Otherwise it discards the page and leaves the work for the foreground.
- The first import arrives over several minutes. Until `transactions_update_status` reports the historical update as complete, show "Importing history" and retry with backoff (1, 2, 5, 10 minutes) while the app is open.
- Investment transactions can return `PRODUCT_NOT_READY` right after link. Retry with the same backoff.

**Errors**

- `ITEM_LOGIN_REQUIRED`, `PENDING_EXPIRATION`: show a banner on the institution and open Link in update mode. Never create a new Item to fix a login, because duplicates use up Trial slots for good.
- Institution down or not responding: keep the last data and show how stale it is.
- Rate limits: exponential backoff.
- Before creating an Item, compare `institution_id` with existing Items and refuse duplicates.

**Categories.** New Items get Plaid's v2 personal finance categories. Map v2 primary and detailed values to app categories (section 7.3).

**Secret handling (decision D1: decided, Keychain on device)**

- The person enters their own `client_id` and `secret` once in Settings. They are stored in the Keychain with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (D7), and the app calls Plaid directly.
- Why: each person uses their own Plaid keys, so the keys, the bank tokens and the data stay on that person's iPhone, behind Face ID, with no server of ours in between. The cost is the risk below, recorded with the decision in `DECISIONS.md`.
- Known risk: anyone who extracts the phone's Keychain gets both the secret and the access tokens, which is enough to read that person's bank data from anywhere. A token broker would keep the secret off the phone, but it would add hosting, its own authentication, and a backend.
- **If the phone is lost or compromised:** rotate the secret in the Plaid dashboard right away. That makes the stolen copy useless. Then remove and relink Items only if needed.
- The `PlaidAPI` protocol keeps a broker (`BrokerPlaidAPI`) a one-implementation swap if this ever changes.

**OAuth banks.** Some large banks and card issuers use OAuth. Spike S0 covers registration. Spike S1 checks LinkKit's current redirect requirements. If a universal-link redirect is required, host the `apple-app-site-association` file on a domain you control.

### 5.2 Manual assets and net worth inclusion

- Manual assets (for example, cash on hand): name, value, include in net worth, updated at. Their history comes from edits.
- Any account can be left out of net worth (for example, a savings account that holds money set aside for taxes). Excluded accounts still appear in Accounts with a "Not in net worth" label. Transfers to or from them count as real money in or out.

### 5.3 Market prices (optional)

- Daily closes for the S&P 500 and for the tickers of funds held or traded come from Yahoo's public chart endpoint, with no key. Fund tickers are fetched only after the person turns on "Look up prices for my funds". Requests carry only the ticker, and closes are cached per ticker for 12 hours. See DECISIONS.
- Live quotes for index ETFs (a Markets screen) are not built.

---

## 6. Data model (SwiftData)

- Money is `Int64` cents everywhere (type alias `Cents`). Quantities and prices are `Decimal`.
- Store Plaid's `date` and `authorized_date` as calendar days (`DayKey`, `Int` in `yyyymmdd` form) to avoid time-zone drift.

| Model | Key fields |
|---|---|
| `Item` | plaidItemID (unique), institutionID, institutionName, status, lastSyncAt, transactionsCursor, historyComplete, investmentsHistoryComplete, lastErrorCode |
| `Account` | plaidAccountID (unique), item, name, officialName, mask, type, subtype, includeInNetWorth (default true), isHidden, currentCents, availableCents, limitCents, currency, balanceAsOf, currentIncludesPending (unknown, yes, no), historyStatus (unchecked, verified, drift, insufficient), historyReliableFrom (DayKey, optional) |
| `Txn` | plaidTransactionID (unique), account, day, authorizedDay, amountCents (Plaid sign: positive = money out), name, merchantName, pfcPrimary, pfcDetailed, pending, pendingTransactionID, categoryID, categorySource (rule, user, merchantMap, plaid, model), transferPairID, possibleDuplicate, note |
| `Category` | id, name, colorHex, kind (spending, income, transfer, excluded), isFixed, countsInBudget, sortOrder |
| `MerchantMap` | normalizedMerchant (unique), categoryID, source, confidence, updatedAt |
| `Rule` | matchKind (merchantEquals, merchantContains, pfcDetailed, amountRange, account), matchValue, categoryID, priority |
| `RecurringStream` | id, merchant, cadence, typicalCents, lastDay, nextDay, categoryID, isSubscription, isActive, source (plaid, local) |
| `Liability` | account, aprPercent, statementCents, statementDay, minPaymentCents, dueDay, lastPaymentCents, lastPaymentDay |
| `Security` | plaidSecurityID, ticker, name, type |
| `Holding` | account, security, quantity, price, priceAsOf, valueCents, costBasisCents (optional) |
| `InvTxn` | plaidInvestmentTransactionID, account, security (optional), day, type, subtype, quantity, price, amountCents, feesCents |
| `BalanceSnapshot` | account, day, balanceCents, source (live, assets, statement, rebuilt, carried). Unique on (account, day) |
| `HistoryCheck` | account, day, knownCents, rebuiltCents, diffCents, anchorSource (live, assets, statement), checkedAt |
| `NetWorthDay` | day (unique), totalCents, cashCents (bank + card + manual), investmentsCents (optional), investmentsSource (reading, carried, estimated, none) |
| `ManualAsset` | id, name, valueCents, includeInNetWorth, updatedAt |
| `BudgetMonth` (v1.1) | month (`yyyy-MM`), savingsGoalCents, createdBy (builder, user, model); the plan total is the sum of its lines |
| `BudgetLine` (v1.1) | month, categoryID, targetCents, note |
| `Quote` (v2) | symbol, priceCents, changeCents, changePercent, asOfDay |

Unknown balances are left out of the store. `BalanceSnapshot` rows exist only for days with a known or rebuilt value.

---

## 7. Core logic (pure, unit tested)

### 7.1 Money and signs

- Plaid amounts are positive when money leaves the account. For a bank account the balance goes down. For a credit card the amount owed goes up.
- Net worth: bank balances and manual assets add, investment values add, card and loan balances owed subtract.
- Never use `Double` for money. Format with the device locale.

### 7.2 What counts as spending

- Spending: rows outside `TRANSFER_IN`, `TRANSFER_OUT`, credit card payments (`LOAN_PAYMENTS` credit card detail), and `INCOME`. Refunds (negative amounts in spending categories) reduce their category.
- Income: `INCOME` rows, shown by source (salary, contractor, interest, other).
- Transfers between linked accounts count as neither. Transfers to accounts that are not linked, or to excluded accounts, show separately as "Moved out" and "Moved in".
- Transfer matching: pair rows across linked accounts with equal and opposite amounts within 3 days. Do not match on masks. Some banks show tokenized account numbers whose last 4 digits differ from Plaid's mask.
- Pending rows count in "this month" views with a pending badge. When the posted row arrives with `pending_transaction_id`, carry over the category and note. Two pending rows from the same merchant with the same amount on the same day get a "possible duplicate" flag.

### 7.3 Categorization pipeline (first match wins)

1. User override on this transaction: a category I set on a row by hand stays, whatever rules say.
2. User rule (`Rule`, by priority).
3. `MerchantMap` entry (learned from past edits or model answers).
4. Plaid v2 detailed category mapped to an app category (`Calculators/Spending/CategoryMap.swift`, covering every v2 detailed value).
5. On-device model (v1.2, section 8.2) for merchants still unmapped or mapped to a catch-all.
6. Uncategorized.

When I recategorize a row, offer "Always for this merchant", which writes a `Rule`.

Seed categories (editable): Household (rent, utilities, phone, insurance), Drinks & dining, Groceries, Shopping, Personal care & fitness, AI & software, Work (reimbursable, left out of budget totals by default), Entertainment, Travel, Auto & transport, Health, Tech, People & gifts, Other. Plus income categories and Transfers.

### 7.4 Recurring

- Primary source: `/transactions/recurring/get` streams (frequency, average amount, last date, predicted next date), if S0 confirms the Trial plan includes it.
- Local fallback (always built, since it is needed if Recurring is not available): group by normalized merchant. Recurring means at least 2 charges with gaps of 25 to 35 days (monthly), 6 to 8 days (weekly), or 350 to 380 days (yearly), and amounts within 15% of each other.
- Subscription flag: stable amount, and the merchant is on a known-subscription list or I confirm it.
- Payroll: detect the cadence of salary deposits (semi-monthly on the 15th and last business day, biweekly, or monthly) and project expected deposits for the current month.

### 7.5 Net worth and daily snapshots

- `NW(day) = Σ bank balances + Σ manual assets + Σ investment values − Σ amounts owed`, over accounts with `includeInNetWorth`.
- After every successful sync, upsert a `BalanceSnapshot` for today for each account and recompute today's `NetWorthDay`.
- Days between syncs: rebuild bank and card balances from transactions (7.6a). For investments, carry the last reading forward and mark it `carried`.
- No investment values before the first reading unless the optional estimator (7.6b) is on. Estimated values are marked `estimated` and drawn dashed.

### 7.6 History rebuild

**a) Bank and card accounts (reverse walk).** Run after the first full import and whenever history changes.

- **Choose the starting balance.** Banks differ on whether Plaid's `current` balance already includes pending rows. For each account, determine `currentIncludesPending`:
  - If an Assets report or a statement balance (7.6c) is available, test both assumptions against it and keep the one that matches (with several balances, at least half of them).
  - Otherwise default to "no" and leave `historyStatus` as `unchecked`.
  - Start balance = `current` if pending is excluded. If pending is included, take the pending rows back out using Plaid's sign (positive = money out): bank `B = current + Σ pending amounts`, card owed `O = current − Σ pending amounts`. The result is "posted-only balance today".
- Walk back one day at a time from the posted-only balance:
  - Bank: `B(d−1) = B(d) + Σ amount(d)`
  - Card owed: `O(d−1) = O(d) − Σ amount(d)`
  - Both together for the cash part of net worth: `NWcash(d−1) = NWcash(d) + Σ amount(d)` over counted accounts.
- Use posted rows only, keyed by posted day.
- Move both legs of a matched internal transfer to the same day. Otherwise posting-date gaps between banks create one-day spikes.
- If spike S2 shows the Assets report returns daily historical balances, use those and keep the reverse walk for gaps.
- Coverage: an account's balance is known from its first posted transaction, and its earlier days are marked unknown. Quiet days count as known too: once a linked bank has sent all its history, a checking, savings or card account is known from at least 90 days before its first live reading, because the bank covered those days and nothing moved. Anchors on those days are checked too (7.6c). Accounts with 10 or more transactions in the 30 days from their first one (a history that starts all at once looks cut off), imported accounts, loans, CDs and HSAs keep the first-transaction rule. The chart, the line under it and Settings → Account history use the same day.

**b) Investments (optional, v2, off by default).** Rebuild quantities backward from today's holdings using `InvTxn` rows, then price each month-end with an external monthly close series. This is approximate: dividends, fees, and missing symbols all add error, and mutual funds may have no quotes (skip and mark them).

**c) Per-account history check.** Every bank and card account gets checked after each rebuild.

- **Anchors** are past balances known independently of the reverse walk, from three sources:
  - `live`: balances saved by earlier syncs. These build up over time and are the main anchor after the first weeks.
  - `assets`: Assets report daily balances, if S2 passes.
  - `statement`: for cards, `last_statement_balance` and its statement date from Liabilities. For any account, I can also type in an ending balance from a statement in Accounts > account > "Check history".
- For each anchor, compare the known balance with the rebuilt balance for that day and save a `HistoryCheck` row. A `live` balance was read partway through its day, so it can fit any point in that day (its end without some of its rows), or the end of a day up to 3 days either side: banks post late, and some count pending charges.
- A `live` miss is only `timing` when the anchors on both sides match and are at most 14 days apart: a missing transaction would shift every earlier balance, so the transactions between them add up. A `statement` that's off is never timing.
- Six of ten `live` anchors in a row that are off by the same amount, at least half of them with nothing nearby to explain it, mean a missing transaction: compare them with their day's end only.
- One anchor per account and day: a `statement` rather than a `live` balance.
- **Status per account:**
  - `verified`: every anchor is within $1.00 (rounding and small fees) or off only by timing.
  - `drift`: at least one anchor is off by more than $1.00 and not by timing. The days around it, from the nearest matching anchor before it (every earlier day if there is none) to the nearest one after it, still draw, but dashed. Set `historyReliableFrom` to the day after the latest of them. Show the dates on the account and in the net worth chart's "?" note.
  - `insufficient`: no anchor older than 7 days yet. Show "not yet checked".
  - `unchecked`: the check has not run.
- The net worth chart marks a day as approximate if it is one of the uncertain days of any counted `drift` account, or before any counted account's coverage starts (7.6a).
- Accounts screen shows each account's status, its largest difference, and the anchor dates used.
- **Tests:** fixtures where the current balance includes pending, excludes pending, and has a missing transaction mid-history. Each must produce the right status and `historyReliableFrom`.

### 7.7 Budget engine (v1.1)

Inputs: 12 full months of spending by category (net of refunds), this month's spending, recurring streams, expected take-home pay for the month, and optional average side income.

**Builder (deterministic)**

1. Baseline per category = 12-month average.
2. Fixed categories (Household, and categories made only of recurring charges) keep the baseline, rounded up to the next $25.
3. Protected categories keep the larger of the baseline and the current plan.
4. Flexible categories = baseline × (1 − trim %), rounded to $25. Groceries has a configurable floor.
5. If the total is more than income minus the savings goal, scale unprotected flexible lines down proportionally and round again.
6. Return the plan plus warnings: plan exceeds income, or a line is below its own recurring charges.

**Pace**

- Upcoming = unpaid recurring charges left this month in that category.
- Daily rate = `w × (spent excluding recurring ÷ days elapsed) + (1 − w) × (baseline excluding recurring ÷ days in month)`, where `w = days elapsed ÷ days in month`. Fixed categories have a rate of 0.
- Projected = spent + upcoming + daily rate × days after today.
- Status: on track when projected ≤ target, close when ≤ 110% of target, otherwise over pace.
- Safe to spend per day = (plan total − spent − upcoming recurring) ÷ days left including today. "Days left" on every screen and in `privvy budget` counts today, and the widget's safe per day divides by the same count.

Each month's budget is editable and saved with that month.

---

## 8. On-device AI (Foundation Models, v1.2)

### 8.1 Availability and limits

- Check `SystemLanguageModel.default.availability` at launch. If the model is unavailable, hide AI entry points and use deterministic fallbacks.
- The on-device context window is 4,096 tokens per session, shared by instructions, prompts, tool schemas, and output. Start a new session per batch.
- Never send raw transaction lists. Send aggregates or short merchant strings, which keeps prompts inside the context window.

### 8.2 Categorizer

- Input batch: up to 25 items of `{normalizedMerchant, pfcDetailed, typicalAmount, accountType}`.
- Output with `@Generable`: a list of `{merchant, categoryID, confidence}`, with categoryID constrained to known IDs and confidence one of high, medium, low.
- Instructions: the category list with one-line definitions, plus "pick the closest; use Other when unsure."
- Apply high and medium answers. Low answers go to a review queue. Cache every answer in `MerchantMap` with source `model`.
- Runs in the foreground after sync, at most 4 batches per sync.
- Acceptance: on a labeled synthetic set of 200 merchants, at least 85% match my labels, and no output contains an unknown category ID.

### 8.3 Budget advisor

- Input: per category `{baseline, lastMonth, thisMonth, target, recurring}`, plus income and savings goal. All numbers are precomputed.
- Output (`@Generable`): one note per line (up to 140 characters) and a two-sentence summary.
- Validation: every number in a note must appear in the input. Drop any note that fails.

### 8.4 Ask (floating button, bottom right)

Ask is a conversation in which code decides every reply. It answers a fixed set of questions, and code works out every figure. Apple Intelligence never writes an answer or a figure.

- **Tap a question:** the topics show after a reply that couldn't match what was typed ("Something else" under guesses gets one too) and after "What can you do?"; an empty conversation shows no topics, only the field to type in, unless typed questions can't be read on this device, when the topics show at once. A topic lists its questions, and a tapped one is asked as if typed. Its blanks (a month, a category, a store, an account, a span) change from lists built from the person's own data, which offer only what exists: months since the data starts, categories with spending, active bills, accounts the person has, and spans the data reaches.
- **Type a question** (always on where the bundled question classifier, or else Apple Intelligence, can read words): code fixes typos, the classifier picks which question the words ask and how sure it is, code reads the blanks it can, and code answers. The answer always shows the sentence it answered, with the same tappable blanks, so a misread is visible and one tap fixes it; changing a blank answers again with no AI. When the words leave one thing open that changes the figure, Ask asks back with buttons. When it isn't sure which question was meant, it shows up to three questions that answer the words, as buttons, and "Something else"; twice "Something else" in a row points to the topics. A question the data can't answer (a month before the data starts, an average over more months than there are) says so and says where the data starts; a question that isn't one Ask answers gets a decline that suggests ones that are.
- **Follow-ups:** a message that only changes the answer just above ("and last month?", "what about at Costco") answers the same question with that change, by code rules. One that changes it without saying so ("last month", "the savings one", "14", "the month before") asks "Same question for last month?" with Yes and "No, a new question"; so does one with a joining word that a classifier, seeing only a fragment, takes for another question. A whole question ("how much did I spend at Costco last month") the classifier is sure of is a new question, never a follow-up. Shorthand is read against the question above: "the month before" steps back from its month, a bare number is days for what's due, months for an average or money for an amount, "than my IRA" or "versus savings" replaces the second of a pair. After guesses or a decline there is nothing above to follow.
- **Learned wordings:** when the person picks one of the guesses, those exact words (typos fixed) ask that question next time. Settings can forget them.
- **The friendly line:** Apple Intelligence may add one short, plain sentence saying back what the person asked about ("You're asking about your budget.") before code's message on a guess list, a question back or a decline; never whether Ask can help. It's kept only if it arrives within 2 seconds, has at most 25 words, no digit, no number or money word, and no name the reply or the person didn't use. Code's message is shown either way.
- **Conversations:** Ask opens on the latest conversation; New conversation starts an empty one, so nothing above carries over. A list (a sheet on iPhone, a popover from the panel on the Mac) shows them newest first, titled by the first question; swipe or right-click to delete one. They are kept on the device until deleted; Settings › Ask (iPhone) and Settings › Intelligence (Mac) offer "Delete all conversations" and "Forget learned wordings". The demo's conversations are never kept.
- **Honest answers.** Every figure is worked out by code over the counted accounts. Parts listed under a total add up to it: loans and other assets are named, not folded in; "cards" means card debt only; averages run over the full months the data has and say how many; a net worth change over a span the data only partly covers says "since" its first day, and when investments are tracked for only part of the span it compares cash and debts alone and says so; estimated investment values are labelled. A guess says it's a guess.
- **Charts.** Some answers carry a chart (spending by category, net worth, month against month, and so on) drawn from the same figures.
- **Place lists** ("coffee", "dining out"): the words a person uses for a kind of purchase are turned into a list of the places that count. The first time, Apple Intelligence judges the merchants. (The design had the Mac's Ollama model do it when one is chosen; Ask doesn't use it for this yet.) The answer names the five places with the most spending and then how many more, or says none of the places on the list had spending in that time, and offers Check places, for every list. Until a person checks a list, it also says whether the places were picked by AI or picked automatically. The person's own ticks and unticks are kept and always win.
- **Siri and the command line** ("Ask Privvy" Shortcut, `privvy ask`) answer one question at a time through typed Ask (no conversation, no guesses), whenever the app can read typed words, and keep nothing. The command line says who answered; Siri speaks the answer without that line. Neither can open Check places; they point to Ask in the app.
- Acceptance: on the demo data and on a second test world (a loan, a manual asset, a yearly subscription, a refund, investments tracked from a late date, data starting two months back), every tapped question answers with figures that match the calculators exactly, and every listed item adds up to its total.


### 8.5 Your own model with Ollama (Mac, optional)

Ollama sorts merchants when the person taps Sort Again, and judges the places on a list when the list is opened or checked again. It does not answer Ask, and it does not pick Ask's questions. New merchants, and Ask's first picks for a new list, always use Apple Intelligence.

- Settings › Intelligence: turn it on and pick a model installed in Ollama (only local models that can use tools). It shows whether Ollama is running, with Start Ollama or Get Ollama when it isn't.
- Only http://127.0.0.1:11434. Cloud models are refused before anything is sent.
- The model is loaded when it is first needed and unloaded when the app locks or quits. Privvy opens Ollama if it isn't running.
- Sorting: Sort Again (Settings, and the AI review page) re-categorizes every model-placed or waiting merchant; Check Again (a place list) re-judges a phrase. Both use JSON-schema output and never touch rules or the person's own choices.
- Acceptance: on the demo data, Sort Again and Check Again give the same results as before for merchants the person has already settled, and quitting leaves no model loaded.

---

## 9. Screens

Navigation: tab bar with Home, Spending, Budget (v1.1), Investments, Accounts, plus the floating Ask button (v1.2). Explanations live behind a "?" button in each card's header. Warnings that data may be incomplete stay visible in titles.

**Home**

- Net worth card: total, assets vs. debts bar, range control 1M / 3M / 6M / 1Y / All. 1M plots daily points, 3M weekly, longer ranges month-end. The investments line starts at the first reading. Estimated segments (a fund without a price or that may have split since, or shares, amounts or fund names the bank left out) and the days around a balance that doesn't match (7.6c) are dashed, and the lines under the total name the account and the reason.
- This week: 7-day strip of daily spending. Tap a day to list its transactions.
- Budget (v1.1): left to spend and safe to spend per day.
- Next 7 days: bills, card payments due, expected income.
- Latest transactions.

**Spending**

- Overview: cumulative spending this month vs. last month (and the plan, from v1.1); categories with a this month / last month / 12-month average toggle; cash flow; income received and expected; card bills from Liabilities; top merchants.
- Transactions: search, filters (category, account, month), edit category and note. Splits are v2.
- Recurring: month calendar with dots, list grouped by type, subscription total with an AI-tools subtotal.
- Reports: 12-month income vs. spending bars, 12-month totals, top merchants, income sources (average month vs. plan table from v1.1). The income-to-categories flow diagram is v2 (D6).

**Budget (v1.1)**

- Month summary: spent, bills still due, free to spend, pace.
- Lines with status and a "?" note. Edit mode with ±$25 steppers.
- Builder sheet: income source, savings goal, trim %, protected lines.
- Advisor notes (v1.2, 8.3).

**Investments**

- Total, allocation by asset class, holdings per account (quantity, price, price date).
- Show a note when the broker's reported balance differs from the sum of holdings.

**Accounts and Settings**

- Institutions with status and last sync; relink in update mode; include-in-net-worth toggle; hide; manual assets.
- Per account: history check status (verified, drift, not yet checked), largest difference, anchors used, and "Check history" to enter a statement balance.
- Settings: Plaid keys, Face ID lock, export and import, delete all data.

**Export** (iPhone: Settings › Export; Mac: File › Export Data… ⇧⌘E and Settings › Data; both from Ask)

- Tables: transactions, accounts (with manual assets when no account is picked), holdings, investment activity, net worth by day, bills and income. Counts update as you pick.
- Filters: dates (all, this month, last month, last 3 months, this year, last year, custom), accounts, merchant or description or note words, category, money in or out (by sign) or spending or income (as the app counts them), ticker or fund name.
- CSV (UTF-8 with BOM, CRLF), one file per table zipped together when there are several, or one Excel workbook with a sheet per table (written by the app, no library): dates as dates, money as currency, header row frozen with filters. Amounts read like a statement: money out negative, money in positive. Only the last 4 digits of an account number are included.
- The demo exports its own made-up data, and the file name says "Privvy Demo".

**Markets (v2):** index quotes and how today's moves relate to my holdings.

**Acceptance highlights**

- A category's monthly total equals the sum of the rows shown in that category.
- Toggling include-in-net-worth updates the headline and the whole history chart immediately.
- The Sync button finishes or fails per institution, with a visible reason for each failure.
- Entering a statement balance that disagrees with the rebuild flips that account to `drift` and dashes the days around it, up to the nearest balances that match (all earlier history when none does).

**Mac**

The same screens in a Mac window (see DECISIONS, "A Mac app"). Sidebar: Home; Spending (Overview, Transactions, Recurring, Reports, Categories); Plan (Budget); Wealth (Investments, Accounts). Pages are two-column dashboards that fall back to one column in a narrow window. Transactions are a table. Ask is an inspector on the right. Settings is the app's Settings window (General, Notifications, Banks, Data). The Mac never links banks. Its bank accounts come from the iPhone through device sync (section 12a): with sync on, Link a bank, Fix login and Remove bank say "Do this on your iPhone", and the Mac's own Plaid refresh is off. With sync off, nothing links there; statements import by the file picker or by dropping one on the window, and an iPhone backup can be restored.

---

## 10. Design system

Light theme by default. A dark variant can come later.

| Token | Value | Use |
|---|---|---|
| page | `#F7F6F5` | App background |
| card | `#FFFFFF` | Cards, sheets |
| fill | `#F2F1EF` | Inputs, segmented tracks, chips |
| line | `#ECEAE7` | Row separators |
| control | `#DCD9D5` | Control borders |
| ink | `#292C33` | Primary text |
| muted | `#6E7179` | Secondary text |
| faint | `#9FA1A6` | Decoration only (too light for text) |
| accent | `#487265` | Actions, progress, income |
| accent soft | `#EBF1EE` | Accent backgrounds |
| rust | `#B4452F` | Over budget and debt only |
| rust soft | `#F6E6E2` | Rust backgrounds |
| amber | `#8F5F12` | Warnings ("close", history drift) |
| amber soft | `#F6EEDD` | Amber backgrounds |

- Category palette (muted): `#4F5D6B` `#B06A4A` `#6B8A3E` `#A47722` `#7A6AA6` `#2F7C78` `#A2526E` `#4C7FAE` `#8A5A9E` `#7A8591` `#4F8F6A` `#8B867E`.
- Type: Newsreader 500 (SIL Open Font License, bundle it) for screen titles and the wordmark. SF Pro for everything else, with tabular numbers for money.
- Shape: cards with a 20 pt corner radius and a soft shadow; pill buttons 36 to 38 pt tall; segmented controls on a fill track; status tags as soft pills with a colored dot.
- No outside branding.

---

## 11. Security and privacy

- App lock with Face ID or passcode (LocalAuthentication) on launch and after 5 minutes in the background. Blur the app-switcher snapshot.
- **File protection (D7):** the SwiftData store uses `NSFileProtectionCompleteUntilFirstUserAuthentication`. Keychain items use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Both are readable while locked once the phone has been unlocked once since restart, which background sync needs. After a restart, nothing is readable until the first unlock, and Face ID still gates opening the app. `ThisDeviceOnly` keeps secrets out of backups and off other devices.
- Network allowlist in code: Plaid's hosts (`LivePlaidAPI.allowedHosts`). Beyond Plaid, the app talks only to Yahoo's chart endpoint for prices, and to Ollama on this Mac (127.0.0.1) when the person turns it on. No analytics SDKs.
- Logging with OSLog, using `privacy: .private` for merchants, amounts, and IDs. Tokens are never logged.
- **Ask conversations** are kept in `ask-conversations.json` in Application Support (protected until first unlock) until deleted; Delete all data removes it. With device sync on and the device's "Sync Ask conversations" switch on, they and the learned wordings sync to the person's other device in sync's encrypted bundles and nowhere else; Delete all conversations and Forget learned wordings reach the other device too, once sync has read Ask on this device since its switch was last off (their dialogs say which). **Old Ask chats:** nothing reads or writes the one JSON file (`ask-history.json`) an earlier version saved. If it's still on a device, Settings › Ask (iPhone) or Settings › Intelligence (Mac) offers "Delete old chats", and Delete all data removes it too. The app never opens it.
- **Data export (CSV and Excel):** not encrypted, which Export and its info say. A file is made only when it's saved or shared, written into the app's tmp/Exports with the store's file protection, and removed at the next launch, or once it is 10 minutes old when another is made. On the Mac, Download moves it out of tmp to where it's saved. Text a spreadsheet could run as a formula (starting with = + - @) is written with a leading apostrophe in CSV and always as text in Excel.
- **Export:** password-encrypted JSON backup. Derive the key with PBKDF2-HMAC-SHA256 (`CCKeyDerivationPBKDF` from CommonCrypto, at least 600,000 rounds, 16-byte random salt), then encrypt with AES-GCM (CryptoKit). The file stores the format version, salt, round count, nonce, and ciphertext. Import restores everything except Plaid tokens and secrets.
- Delete all data: removes the store and Keychain items and calls `/item/remove` for each Item, with a warning that Trial slots are not freed.
- Lost phone: rotate the Plaid secret in the Plaid dashboard (D1).
- **Device sync (section 12a):** bank data travels only between the person's own devices, encrypted on the device with a key only those devices have: AES-256-GCM bundles for iCloud, TLS plus a post-quantum inner layer for Nearby. While the optional recovery key is on, that key can open the iCloud copy too. Apple can't read it, with or without ADP. A sync bundle never holds Plaid tokens, the client ID, the secret, cursors or any key. The one place tokens and cursors leave the main device is sealed to the optional recovery key, in iCloud. Nothing is logged but counts, sizes and status words. Sync files on disk use the store's file protection and are excluded from backups. Device keys and the group key are in the Keychain, this device only. `scripts/sync-guard/check.py` enforces this on every edit and commit.

---

## 12. Background work and widgets

- `BGAppRefreshTask` with identifier `money.sync`. iOS decides when it runs, so the app also syncs on launch.
- **Light sync only, within a 25-second budget:** `/item/get` and `/accounts/get` for every Item, then one `/transactions/sync` page per Item in order, saving a cursor only on a page with `has_more == false` (5.1). Then update today's `BalanceSnapshot` and `NetWorthDay`. Stop cleanly when the budget runs low.
- Liabilities, holdings, investment transactions, recurring streams, the history check, and multi-page catch-up all run in the foreground.
- Then the same pipeline as the Sync button (`LedgerPipeline`): recompute, widgets, notifications, and the open app's screens. The numbers are marked out of date while the banks' news is saved, and only a recompute that read it clears the mark. With under 3 seconds left the recompute is skipped; skipped, failed or cut off, the mark stays, and the app recomputes when it next launches or comes to the front.
- A bank is synced by one engine at a time: a background refresh and a foreground Sync that reach the same bank at once don't both run `/transactions/sync` on it; the second is refused ("Already syncing").
- Widget (v2): net worth and safe to spend per day, read from a small App Group snapshot file written after each sync. The file contains no secrets.

---

## 12a. Syncing the iPhone and the Mac

Design: `docs/superpowers/specs/2026-12-08-device-sync-design.md`. Why it was chosen: DECISIONS, "The iPhone and the Mac sync".

- **Two ways, one at a time, picked in Settings › Sync on each device (the Mac has a Sync tab):** iCloud (the app's private CloudKit database, container `iCloud.com.example.money`) or Nearby (a direct connection). Or Off. Both devices must use the same one. Either way, data is encrypted on the device with a key only the person's devices have. Apple can't read it, with or without Advanced Data Protection (ADP). Only counts, sizes and times stay visible to it. The wording in the app says the same: "Encrypted on your devices with a key only your devices have. Apple can't read it." While the recovery key is on, which can open the iCloud copy too, it reads "Encrypted on your devices. Only your devices and your recovery key can open it. Apple can't read it."
- **The iPhone is the only device that talks to Plaid.** It links, fixes logins, removes banks and refreshes. Everything it holds syncs to the Mac except tokens, keys and cursors (the one exception is the recovery key's sealed copy, below), including each transaction's automatic category, so both devices show the same ones. The receiver never re-sorts rows it doesn't own.
- **Joining: a one-time QR.** The Mac shows the code and the iPhone scans it (the Simulator pastes it, in Debug builds only). The code is `FINSYNC2:` text with a one-time secret, never a key. It works once and lasts 2 minutes, with a countdown, then reads "Code expired · Show a new code". The join runs over a direct local connection in both modes, so the two devices must be side by side once. The iPhone asks "Add '<Mac name>'?" and the Mac shows "Joined. Syncing…". After the join, the devices use a group key that is never shown. An old `FINSYNC1:` code is refused. Sync set up by the first sync format (before the group key) isn't read any more: a device whose records still name the other device but that holds no group says "Sync on this iPhone has to be set up again. Turn sync off and on again." (or "this Mac") and exchanges nothing until then. Off and On keep its engine ID, so the other device still treats its copies as the same device's and an iPhone's removals still reach the Mac; a scan then joins as usual, with one first sync, which takes every value as from before. So a change only one device has survives, even on something both have, such as a note the Mac added to a transaction the iPhone also has. Where both hold a value and the two differ, the iPhone's wins. Something the Mac deleted that the iPhone still has comes back. Undo first sync on the Mac puts back what it had before, which its undo copy holds. Records of that format left in iCloud are deleted by a device in a sync group on iCloud, at its next fetch.
- **The main device.** The device that holds the bank links (the iPhone today) is the group's main device. Only it adds or removes devices; a Mac shows "Add or remove devices on your iPhone, the main device." Membership changes are signed by the main device (ML-DSA-65 and Ed25519, both must verify). "Add a device…" is offered only while the main device is alone in the group. Removing a device makes a new sync key (a rekey), so the removed device gets nothing synced after that and keeps what it already has. A Mac that isn't main can Leave. Turning sync Off on the main device closes the group: the Mac says "Sync was turned off on your iPhone." (in Nearby, only over an open connection; otherwise it sees only that it hasn't synced).
- **How data is encrypted.** iCloud: every bundle is sealed on the device (AES-256-GCM, a fresh key per bundle, the header authenticated, a key check before opening, and no rollback to an older bundle), then stored as before. Nearby: TLS keyed by the group key, plus an inner layer with a post-quantum key exchange (X-Wing), so a recording stays unreadable even if a key leaks later. Only Apple's CryptoKit is used.
- **The recovery key (optional, iCloud only, main device only).** Off by default. Turning it on shows a key once, as groups of characters, and asks the person to type the last group back. No device keeps the key. With it, a new iPhone can use "Restore with recovery key" to open the iCloud copy and becomes the main device of a new group. Turning the key off or making a new one rekeys. Settings shows the key as "On · not saved to iCloud yet" until iCloud confirms its seals for the current epoch; a failed try is retried with the sync cycle's backoff. The restore sheet says "This replaces your data on this iPhone with your copy from iCloud." and, when the iPhone has data, asks "Replace what's on this iPhone?" (Replace or Cancel); a copy whose seals and epoch record don't match yet says "The copy in iCloud was only partly saved. If your old iPhone works, open Privvy on it, then try again." The restore isn't offered in the sync test profile. After a restore, "Your old synced copy is still in iCloud. Delete it now?" deletes only the old group's records.
- **Bank tokens.** Plaid tokens and cursors stay on the main device. They leave it in one way only: while the recovery key is on, they are sealed to the recovery key and kept in iCloud, so no device and not Apple can open them. The Plaid client ID and secret are never synced, so after a restore the person types their Plaid keys and the banks stay linked. While the key is on, the Sync card and the privacy line say "Plaid keys never leave this phone. Bank sign-ins also go to iCloud, sealed to your recovery key."; the Mac, which can't tell, says the sign-ins stay on the iPhone unless the recovery key is on.
- **Edits go both ways:** transaction categories and notes, account hidden / counted / name, categories, rules, merchant matches, budgets, manual assets, imported statements (owned by the device that imported them), reviewed Ask place lists, dismissed suggestions, saved import formats, three shared settings (fund prices, S&P comparison, comparison months), and, while that device's "Sync Ask conversations" switch is on (Settings › Sync, on by default, each device's own), Ask conversations from the last 90 days (at most 100), learned wordings and "How did I do?" rejections. Never synced: Plaid keys, lock, notifications, the Ask switch itself, widgets, Ollama, demo state, caches.
- **Merging.** Each edit has a stamp; the newest wins and a tie goes to the iPhone. Transactions and accounts are stamped per field. Deletions carry over and stay deleted (a deletion's stamp is kept for good, never pruned), with one exception: the first sync after sync is turned off and on (Joining, above) brings back something one device deleted while not syncing that the other still has. Merging is safe to repeat, and both devices end up the same in either order. Net worth and history checks are recomputed on the receiver.
- **Banks leave only on purpose.** An empty or missing bundle, a fresh install, iCloud signed out or a demo removes nothing. A bank goes from the Mac only when the iPhone removes it (a removal record) or the person turns sync off with "Remove synced bank data".
- **First sync.** A union of both devices' data. Exact duplicates collapse (same-named categories, same-match rules). Each device keeps a protected copy first and says what changed; **Undo first sync** in Settings › Sync restores it for 7 days and turns sync off. The 7 days are counted from the system's running time within one boot, which setting the date back can't extend (across a restart the clock's gap is used). On either device, Undo never removes that device's own banks or imports, or their recent rows.
- **Delete all data** wipes this device and turns sync off. At the next pairing, sync removes from the other device only the banks and imported statements this device owned, as any delete would. The rest of the other device's data stays. A Mac with no Plaid keys can still do this: it removes its local copy, and sync carries the removal.
- **A locked iPhone** still syncs everything in the database. The two file-backed folders with complete protection (import formats and places) can't be read while it is locked, so they are left untouched on both sides. Ask's conversations file is protected until first unlock: it's left untouched the same way only before the iPhone's first unlock since it started. Bundles that need them wait and merge after the unlock. Nothing unreadable counts as deleted. A damaged import-format file is left alone the same way: the other device keeps its formats, and once the file is set aside they come back. So is a damaged place-list file, even once the person reviews a list: the other device keeps its lists, and they come back once sync has let go of the old ones.
- **Messages.** A used code can't join again: once a code is spent, the showing device keeps answering anyone else who scans it with "That code was already used. Show a new one." until the code's 2 minutes are up, then stops listening. A code whose sheet closes before it's used stops at once. A pairing that can't reach the Mac says "Your Mac wasn't found. Check that it still shows the code, then scan again." Nearby with the Mac seen but silent: "Your Mac didn't answer. If it shows a new pairing code, pair again." Mac not seen while syncing: "Your Mac wasn't found. Open Privvy on your Mac and check that Nearby is on in Settings › Sync." Nearby chosen but not paired shows "Not paired" in the header, not "On"; a device that has to be set up again shows "Not set up", and Off on such a Mac says "To set sync up again, keep the data on this Mac." over its choice to keep or remove the iPhone's banks. Off on the iPhone main asks "Turn off sync?" first when it would stop a Mac's changes or turn the recovery key off, and says which. A bundle from a newer version of Privvy isn't merged; the person is asked to update Privvy.
- **The demo** pauses sync and never syncs. The three shared settings are the person's preferences, not demo data: changed during a demo, they're kept, and the first sync after it ends sends them.
- **Background:** iCloud uploads after a change and after each refresh and the other device fetches on a push. iCloud acknowledges a received bundle only after it is merged (or held for the unlock), so a crash means it arrives again, not lost. Nearby needs the Mac app running; the iPhone looks for it when Privvy opens, after a change or refresh, and on Sync now. The iPhone's background refresh runs one sync cycle when sync is on. On the iPhone a change asks for a send of its own only while Privvy is in front; what's saved while it isn't goes with the next exchange (that cycle, or the one Privvy makes when it's opened).
- **Known limits.** The first-sync fold of same-named categories, and of same-match rules in one rare window, can depend on which device's bundle arrives first (DECISIONS, F7 and S4). iCloud and the recovery key can only be fully tried on real devices: the test profile is barred from iCloud.

### How sync is tested

All in `MoneyCore/Tests/MoneyCoreTests/DeviceSync/`, synthetic data only, every random test seeded (a failure prints its seed). The default `swift test` stays under about 3 minutes.

- **Core behaviour (suites `DeviceSyncBundleTests`, `DeviceSyncMergeTests`, `DeviceSyncEditsTests`, `DeviceSyncApplyTests` (with `+Locked`), `DeviceSyncUndoTests` (with its `+Clock` and `+Restore` files), `DeviceSyncRebindTests`, `DeviceSyncDeleteAllTests`, `DeviceSyncRecomputeTests` and others):** bundle round trip, stamps, deletions, first sync, undo, rebinding, categories kept on received rows. The tests the sync guard requires by name run with every commit.
- **Two-device simulation (`DeviceSyncSimulationTests`, 10a):** two iPhones and two Macs over a fake iCloud and a Nearby exchange, with random edits, bank changes, statement imports, turning sync off and on, switching transports, new pairings, undo, restore from backup, Delete all data, relaunch, clock skew, late, stale and repeated bundles. After syncing, both sides must be identical, in either delivery order, and no newest edit may be lost. Each simulated device runs the app's own `DeviceSyncCoordinator` (MoneyCore), the object `DeviceSyncController` runs, through the entry points the app calls: the launch (`settleAtLaunch`, `activate`), a cycle and its steps in order (`runCycle`), what arrived for the merge (`queue`), turning sync on and off, joining, undo, the recovery key, a restore, removing a member, the group's records and notices, Nearby's admission and bundles, and iCloud's fetch, uploads, records, seals and owed deletes. The controller keeps what the screen shows and its wording, and what runs around the coordinator: the cycle queue (when cycles run, their backoffs, the gate around Settings' On, Off and Undo), the iCloud transport's life (making and stopping it, leaving iCloud, an account change) and the Nearby connection and listener. The harness (`Support/TwoDevice*.swift`) copies none of the coordinator's steps. It stands in, through the coordinator's protocols, for what lies outside MoneyCore: the store, sync's files and the Keychain, in memory; the screen, which records what it's told; CloudKit under the iCloud transport (`SimICloud` over the world's zone, with the transport's own bookkeeping, `ICloudBooks`: change tokens, uploads that land late, a device's own saves not fetched back except from scratch, the v1 deletes after each fetch); and the Nearby connection, its listener and the join's channel. Where a stand-in is simpler than the app: the devices share one iCloud account, always signed in, never switched, and leaving iCloud always takes this device's bundles down, so none are owed there (`DeviceSyncCoordinatorTests+ICloud` covers other accounts and deletes iCloud refuses; the controller's handling of an account change isn't simulated); a device keeps one transport, and what the coordinator remembers of a transport's run starts over where the app would make a new one (leaving iCloud, a relaunch); the simulation's Nearby carries a close to either device (in the app only a Mac listens); a listener starts as soon as the keyring or the notice changes, where the app's asks for a cycle that starts it; a bundle the Mac's listener takes is queued with no session waiting on its merge; a relaunch calls the launch's steps in the app's order (`settleAtLaunch`, then `activate`) but doesn't try the owed deletes the app tries at launch and on activation (an iCloud cycle there tries them). The seeded runs don't go through the app's cycle queue (`DeviceSyncCycleQueue`: sends asked for by saves, changes held while the iPhone's app isn't in front, folding, backoff), so that a seed replays exactly: the world runs each cycle itself, and `DeviceSyncCycleQueueTests` covers the queue. With one step at a time, the world's cycles and its On, Off and Undo don't take the gate the app's hold. Faults come in at the stand-ins: an edit that lands as a merge tries (`mergeWillTry`), a Nearby exchange dropped part way, a device that quits before it merges. `DeviceSyncCoordinatorTests` (a file per area) takes the coordinator's steps from a known state to the next, including an unreadable keyring, another role's records, steps run on memory, and a change made while a cycle holds the gate, which goes back on top of what that cycle commits.
- **Crash, fault and corruption (`DeviceSyncFaultTests`, 10b):** a crash or write failure at every step of applying a merge recovers to exactly before or after; damaged or wrong-version sync files are detected; a locked phone stamps no deletions; undo after a random history keeps own banks.
- **Transports under attack (`DeviceSyncNearbyAdversarialTests`, `DeviceSyncICloudAdversarialTests`, and `DeviceSyncICloudTests+Handover`, 10c):** malformed, foreign, replayed, slow and flooding Nearby connections, interrupted transfers, a 50,000-transaction bundle, hostile QR codes; every iCloud chunk boundary and broken, duplicate or stray record set.
- **Cycles and listener (`DeviceSyncCycleQueueTests` with its `+Merge` file, `DeviceSyncListenerPolicyTests`, 10d):** when sync cycles run, retry and background timing, and when the Mac's listener restarts, moved out of the app into MoneyCore so they can be tested.
- **Security and privacy sweep (`DeviceSyncPrivacyTests` and `DeviceSyncPrivacyTests+LogsAndFiles`, 10e):** with fake tokens, keys and account numbers planted on the iPhone, every byte that leaves a device (bundles, iCloud records, Nearby frames, files) is scanned for them; logs hold no personal data; every sync file is protected; demo and device-only data never sync; the test profile never touches real paths.
- **End to end (10f):** 10 scenarios on the Mac's test profile and the iOS Simulator, paired by the debug paste code (first sync, edits both ways, a conflict, relaunch, a stale code, unpair and re-pair, undo, quit mid-sync, Remove synced bank data), plus an iCloud checklist run by hand on real devices. The matrix was run on 2026-12-09 on a Simulator iPhone and the Mac test build, and every scenario passed except the stale-code wording (see DECISIONS, "Known limitations").
- **Sync encryption (2026-12-11).** The key, seal, group, join, rekey and recovery code is covered by tests in the same folder, including known-answer values. The Nearby join, remove, re-add, code expiry and Off were run live on the test profile (Mac test copy and iPhone Simulator). iCloud and the recovery key were not run live, since the test profile is barred from iCloud; a live run on real devices is still to do (DECISIONS, 2026-12-11).
- **Longer runs.** `DEVICESYNC_SOAK=1` runs about 20 times the iterations. `DEVICESYNC_SEED=<n>` replays one seed, `DEVICESYNC_SEEDS=<n>` runs the first n, `DEVICESYNC_SEED_FROM=<k>` skips the first k so a soak can run in several processes, and `DEVICESYNC_PARALLEL` caps simultaneous simulated worlds.

---

## 12b. The command line

Why it was chosen: DECISIONS, "A command-line Privvy".

- **What it is.** `privvy` is a small tool inside `Privvy.app` (`Contents/Helpers/privvy`) for Terminal, scripts and AI agents. Read-only, plus Ask. It has no database and no keys. It asks the running Mac app, which answers with the same calculators the screens use, so the CLI and the app show the same numbers.
- **How it reaches the app.** A Unix socket (mode 0600) in the team-prefixed App Group container `ABCDE12345.com.example.money.cli`. Nothing goes over the network. The container doesn't decide who may connect, so the app checks every peer itself: it must be the genuine `privvy` inside Privvy.app, signed by team `ABCDE12345`, validated strictly, with the hardened runtime on. A peer with an injection entitlement (`get-task-allow` in a release build, `allow-dyld-environment-variables`, `disable-library-validation`) is refused. A failed check closes the connection without a byte. `nc -U`, an ad-hoc copy and a copy outside the bundle all get nothing. The CLI checks the app the same way. The wire is length-prefixed JSON, the size limit is checked before anything is allocated, and every request carries the protocol version.
- **If Privvy isn't running,** the CLI starts it hidden (no window, not in front) and waits up to 20 seconds. It starts only the app it lives inside, as its own copy, so the test copy can run beside the real one. With `--test-profile` it talks to the test copy's own socket and starts it with `-syncTestStore`. `--test-profile` exists only in a development (Debug) build of `privvy`; any other build refuses it as a usage error (exit 2) and leaves it out of help. While access is Off, the first `privvy` call therefore starts Privvy hidden and it keeps running.
- **One Privvy per profile.** Two `flock` locks per profile sit beside the socket in the group container: `finances.instance.lock` and `finances.launch.lock` (`finances-test.…` for the test profile). They're made with mode 0600 when missing and never deleted.
  - Privvy takes the instance lock first thing at launch, before its store opens, and holds it while it runs. A second copy on the same profile, however it was started, finds it held and quits at once. A lock error other than "already held" lets Privvy launch anyway.
  - `privvy` holds the launch lock while it connects, starts Privvy and waits, and tries the socket again once it has it, so two runs at once start Privvy only once. If it can't get the lock, it goes on without it.
  - If Privvy holds its instance lock but doesn't answer (it may be starting), the CLI waits up to 10 seconds, then exits 5 with "Privvy is running but not answering. Quit it and open it again." It never starts a second copy beside it. `privvy lock` with Privvy not answering says the same; with Privvy not running, it says it's already locked.
- **Commands.** `privvy` with no command opens the interactive session when a person is at a terminal (below), and otherwise shows the summary. The others: `summary`, `accounts`, `tx`, `spending`, `budget`, `bills`, `networth`, `cashflow`, `investments`, `status`, `unlock`, `lock`, `ask`, `chat`, `settings`, `install`, `help`, `version`. `privvy help <command>` has the flags. `help privacy`, `help exit-codes` and `help json` have their own pages.
  - `tx` filters: `-n`, `--all`, `--category`, `--merchant`, `--account`, `--min`, `--max`, `--search`, `--month`, `--from`, `--to`. In JSON, `count` is the rows returned and `matched` is every match, and the totals cover every match. The table says "N matched from FROM to TO: spending …, income …." and, when it shows fewer, "Showing the newest K of N." `--to` alone starts at the oldest match.
  - `amountCents` in `tx` is negative for money out and positive for money in, as in the app's export. `--min` and `--max` compare sizes, whatever the sign. `help json` says so.
  - The summary's "Free to spend" (`freeToSpendCents`) is the dashboard's figure. "All spending this month" (`monthSpentCents`) counts every category.
  - `spending --by category|merchant --month`, `budget --month`, `networth --history` and `investments --history` (1m, 3m, 6m, 1y, all), `cashflow --months` (1 to 240), `accounts --all` (hidden ones too).
  - Nothing is fetched. The CLI never refreshes banks; `status` and the summary show when the Mac last synced with the iPhone.
  - Account numbers show only as the last 4 digits. While the demo is on, answers come from the demo and say so (`"demo": true`, and a first line in tables).
- **Output.** Plain tables for a person, in the app's words for the codes JSON keeps ("On track", "iCloud", "24 hours", "Apple Intelligence", "Every 2 weeks"), with days as the app shows them ("Dec 8", with the year when it isn't this year; "Today" and "Tomorrow" for what's due) and times on the Mac's clock ("Unlocked until 3:14 AM", "3 hours ago"). A code the tool doesn't know is shown as it came. On a terminal the tables are in colour: bold headers, green for money in and gains, red for losses and over pace, yellow for close and for an answer's note, dim for sources. Never in a pipe, and not with `--no-color`, a non-empty `NO_COLOR` or `TERM=dumb`. Colour codes go only around text already made terminal-safe. `--json` on every command: one line, sorted keys, a trailing newline, `"schema": 1` and a `"type"`. Money is whole cents in fields ending `Cents`, days are `yyyy-MM-dd`, a missing key means no value (never null). `--csv` on `accounts`, `tx`, `spending` and `cashflow`, written by the app's own CSV writer, so text a spreadsheet could run (starting with = + - @) gets a leading apostrophe. Text from banks and from Ask is made terminal-safe: control characters other than a line break become spaces. Errors go to stderr, or with `--json` to stdout as `{"error":{"code":N,"kind":"…","message":"…"},"schema":1}`. A usage error honours `--json` too, read from the words before any `--`.
- **Access levels.** "Command-line access" in Settings › General is Off (the default) or Read only. The CLI can't turn it on, only the Mac's Settings can. The type has room for "Read and write", which isn't selectable. While access is Off, the app still answers a verified peer, but every command, `status` too, gets "Command-line access is off. Turn it on in Privvy › Settings › General." and exit 4. It checks this before it opens any data.
- **Touch ID, and two clocks.** Reading needs the CLI to be unlocked, unless CLI unlock lasts is Off. One Touch ID, in the Privvy window or from `privvy unlock`, starts both clocks, and each then runs for its own setting.
  - **Lock after** (Mac window, 1 minute, 5 minutes by default, 15 minutes, 30 minutes, 1 hour): how long Privvy can be in the background before the window locks. It replaces the fixed 5 minutes. Sleep, screen lock and Lock Privvy still lock it at once.
  - **CLI unlock lasts** (5 minutes, 1 hour, 8 hours, **24 hours by default**, 7 days, 14 days, or Off). It survives sleep and screen lock, and ends when the time is up, when Privvy quits, on `privvy lock`, and on Lock Privvy. It lives only in the app's memory, and every session and one-shot command shares it: if it runs out mid-session, the next question asks for Touch ID again and the session goes on. Changing the duration never lengthens the current unlock; the new length applies from the next Touch ID. "Every command" is gone: a stored `each` loads as 5 minutes, the closest strict choice, never the 24-hour default.
  - **Off.** While access is on, reading and asking need no Touch ID at all, and `status` shows `Off` for the length and `Touch ID off` for the lock state. Changing a setting still needs its own Touch ID, and choosing Off always asks, since it loosens. `unlock` answers at once: "Touch ID is off for the command line; nothing to unlock." `lock` still stops an answer being worked out, and says "Touch ID is off for the command line, so it stays open. Turn it on in Settings to lock it." From Off to a length, the CLI is locked until the next Touch ID; from a length to Off, it's open. Settings › General says under the picker, when Off is chosen: "Anything you run can read your finances through the privvy command without Touch ID."
  - It is independent of "Lock with Touch ID": if the window's lock is off, the CLI still needs its own unlock.
  - **Who asks.** Always the app, never the CLI. The prompt may appear while Privvy is hidden, and is withdrawn after 60 seconds or when the CLI hangs up. A second request while one is up gets "A Touch ID prompt is already showing on your Mac." (exit 7).
  - **Locked.** The CLI first sends a command with no prompt allowed. If the app says it's locked and stdin and stderr are a terminal, it prints "Waiting for Touch ID on your Mac…" and sends it again, this time letting the app ask. Without a terminal it exits at once with "Privvy is locked. Run `privvy unlock` and touch the sensor." (exit 3), so programs and agents never wait and can't raise their own access. `privvy unlock` always asks, and `unlock` and `settings set` always print the waiting line when stderr is a terminal.
  - **Locked while answering.** The app notes a generation as it lets a command through. Lock (`privvy lock` or Lock Privvy), access turning Off, and a settings change that ends the unlock all move it on. It checks again after the data opens, before it works out a query, and after Ask returns, before any file is built and again once the files are made. If it moved, the answer is refused: "Privvy was locked while answering." (exit 3). Access turned Off meanwhile gets exit 4 instead. The unlock running out on its own doesn't stop an answer already under way.
  - The cost of the long window: while it runs (always, with Off), anything running as you can read through the genuine `privvy`. Settings and `help privacy` say so. `privvy lock` ends it, except under Off.
  - In the Mac's Settings, lengthening either time or turning CLI access on asks for Touch ID; shortening doesn't. (Ask saves nothing: the app reports saved questions as off.)
- **Settings from the CLI.** `privvy settings` shows them. `privvy settings set KEY VALUE` changes one, and every change needs its own Touch ID, making things stricter included. The prompt names the change. There's no window after it, and a window or `unlock` Touch ID doesn't count. If nobody answers, it exits 4 after 60 seconds and nothing changes.

  | Key | Values |
  |---|---|
  | `cli.unlock-for` | `5m`, `1h`, `8h`, `24h`, `7d`, `14d`, `off` (`each` is a usage error now) |
  | `app.lock-after` | `1m`, `5m`, `15m`, `30m`, `1h` |
  | `cli.access` | `off` only |

  The settings are stored in one Keychain item (this device only), read once into memory. A missing item loads the defaults, with access Off. So does an unreadable one (any Keychain error but "no item"), and then nothing is ever written over it: changes hold in memory until Privvy quits, so the defaults can't replace what's stored.
- **Ask and chat.** `privvy ask QUESTION…` answers once; a question with a word starting with a dash goes after `--`. `privvy chat` answers one line after another until `exit`, `quit` or the end of input; empty lines are skipped, and a line is taken as typed, dashes and all. Both go through typed Ask (8.4), one question at a time, whenever the app can read typed words: when it can't, the answer says why. Every figure is worked out by code; Apple Intelligence picks the question, fills its blanks from the person's own lists and checks the answer, and never writes a figure.
  - **`answeredBy`** says who answered: `computed` when Privvy worked out the answer (Apple Intelligence picked the question and its blanks and checked the answer, and the answer names the question), or `help` when it replied instead of answering: its help text, a fixed reply (small talk, or something Privvy has no data for), a closest question ("did you mean") or the reply that Apple Intelligence is unavailable. When Privvy couldn't answer at all, the CLI gets an error with that text (exit 1); in a chat that line fails and the chat goes on.
  - **A quiet chat.** The app closes a connection left quiet for 10 minutes. The next line then connects again once. An exchange that runs out of time says "Privvy didn't answer in time." (exit 5).
  - **Older binaries.** The wire still carries `--engine`, the request's `wantFiles` field, the `exports` and `files` fields of an answer, the `ollama:<model>` value of `answeredBy` and the saved-questions setting, so a `privvy` built before Ask lost its chat still talks to the app. The app reads `--engine` and the request's chat fields and does nothing with them, answers never offer a file, so `wantFiles` is never answered with one and the answer's file fields stay empty, and nothing is saved to history. `privvy ask` and `privvy chat` now refuse `--save` as a usage error ("Ask answers don't offer files any more, so --save was removed."). The help no longer mentions these.
- **The interactive session.** Bare `privvy` with stdin and stdout both terminals and `TERM` not `dumb` opens a session for a person, like Claude Code. Anything else (piped, redirected, `TERM=dumb`, any command or flag) runs exactly as before, so scripts and agents see no change.
  - **Two looks, one engine.** Inline: answers (wrapped at spaces to the window) and tables print into the terminal's scrollback, with an input box, a `/` command menu and a status line under them. Full screen, like htop: on the alternate screen, the views down the left (Summary to Investments, Ask, Settings), the chosen view's table fitted to the pane (columns dropped first, then the widest text column cut with `…`; amounts are never cut), an Ask box and a key-hint line. It needs 80 × 20 and says so when the window is smaller. In the session, text is measured in terminal columns (`CLIScreenText.columns`, the wcwidth rules: marks and joiners take none, East Asian wide characters and emoji two); one-shot tables still count Characters, byte for byte as before. Both looks share one engine and one connection, so `/look` switches in place and what's on the screen carries over.
  - **Choosing a look.** The first run shows a chooser, `Welcome to privvy. How should it look?`, playing a demo of each look on made-up numbers, before any connection or Touch ID. The choice is saved in a one-line `look` file in the CLI group container (`inline` or `full`; anything else counts as not chosen). `/look` switches and saves; `--look inline|full` opens one look for that run without saving.
  - **Commands.** A line starting with `/` is a command; anything else is a question for Ask, answered the way `privvy ask` answers it. The table commands (`/summary` to `/investments`) take the one-shot options, read by the same parser, with shell-style quotes. Options that belong to one-shot runs (`--json`, `--csv`, `--no-color`, `--test-profile`, `--look`, `--version`, `-h`) are refused with one line. The others: `/settings` (the picker below), `/status`, `/unlock`, `/lock`, `/look`, `/help` (the commands and the keys of the look; `/help <command>` shows a page written for the session) and `/quit`. `exit` or `quit` typed alone and Ctrl-C twice on an empty line also leave, as do Ctrl-D on an empty line in Inline and `q` from the list in Full screen.
  - **Requests.** One at a time, each sent first with no prompt allowed; after the plain locked refusal the session shows `Waiting for Touch ID on your Mac…` and sends it again allowing the prompt.
  - **Stopping.** Esc (or Ctrl-C) while a request runs sends a `cancel` frame on the same connection. The session shows `Stopped.` and the box is free at once. The app answers the running request in its own slot with "Cancelled." and keeps the connection; the cancel frame never gets an answer of its own, and one that arrives between requests is dropped. So after a cancel the client reads exactly one more response, which may be the answer if it won the race. `CLICodec.version` went up by one for `cancel`. A `cancel` needs no unlock and only ever stops its own connection's request.
  - **A stopped question.** The question stops at its next step. The app waits up to 5 seconds for it, then answers "Cancelled." (the session shows it as `Stopped.`). No answer comes out of a stopped question, not even a part of one, and the next question works at once.
  - **Keepalive and reconnecting.** While waiting for the person, the session sends `status` every 60 s, or every 3 s while the status line says Locked, so an unlock made elsewhere (in the window, or from another `privvy`) shows within a few seconds. That keeps the connection inside the app's 10-minute idle close and feeds the status line: the profile, the lock state (`Unlocked until 3:14 AM`, `Locked: your next question asks for Touch ID`, `Touch ID off`) and the engine. `status` never asks for Touch ID and uses nothing up. The keepalive never starts Privvy: if it isn't running, the status line says `Privvy isn't running; your next question opens it.` The next request starts it, as one-shot commands do.
  - **The settings picker.** Access (Read only or Off; it only lowers), CLI unlock lasts and Lock Privvy after. Enter saves the changed row with `settings set`, which asks for Touch ID (`Touch ID: touch the sensor on your Mac to save`); Esc closes it. Turning Access Off ends the session.
  - **The terminal.** Raw termios and ANSI escapes; no libedit, no curses. Raw mode, bracketed paste and the alternate screen are put back on every way out (quit, Ctrl-C twice, Ctrl-D, an error, SIGTERM, SIGHUP, SIGINT, a crash), so `stty -a` matches before and after; a crash still ends the run as a crash. A resize redraws at the new size; Inline clips its frame rather than letting it wrap. A paste goes into the line with newlines and tabs as spaces and sends nothing. Text from the app goes through `CLIText.safe` first, and what was typed is drawn so it can't drive the terminal. Typed lines are kept in memory for ↑ and ↓, never written anywhere.
- **Exit codes.** 0 OK. 1 other error (Ask couldn't answer). 2 usage error (`--test-profile` outside a development build included). 3 locked, or locked while answering. 4 not allowed (access Off, or a settings change without Touch ID). 5 Privvy unavailable (not running and couldn't start, running but not answering, didn't answer in time, or the CLI isn't inside Privvy.app). 6 Privvy was updated while open: "Privvy was updated while open. Quit and reopen it." 7 busy.
- **Install.** `privvy install`, run once from the bundle copy, links `~/.local/bin/privvy` to it; a copy outside Privvy.app refuses (exit 1). `--to DIR` chooses another folder. It never replaces anything that's there, and if the folder isn't on the PATH it prints the line to add. Every path it prints is made terminal-safe. Settings shows the command to copy.
- **Privacy.** The app logs only operation names and numeric codes, never what was asked or answered. The CLI logs nothing and puts no secret in its arguments, environment or output. The session stores nothing but the `look` file. Plaid tokens, sync keys and full account numbers are in no response. What it prints does land in Terminal scrollback and shell history. `help privacy` says so.
- **It's a Mac Xcode build.** The CLI is an unsandboxed tool in `Contents/Helpers`, and the team-certificate check relies on that. A move to TestFlight would need its own design.

### How the command line is tested

`MoneyCore/Tests/MoneyCoreTests/CLI/`, synthetic data only.

- **Suites:** `CLICodecTests`, `CLIAccessPolicyTests` (every level, both clocks, Off and switching to and from it, clock jumps, the generation), `CLIArgumentsTests`, `CLIFileLockTests` (the lock files), `CLIFormatTests` (a golden file per command), `CLIQueriesTests`, `CLIAnswerTests`, `CLIEngineClaimsTests`, `CLISettingsTests`, `CLIPeerTests`, `CLITransportTests` (a real socket pair, with the peer check replaced by a test double that exists only in tests; the cancel frame during a request, after its answer, behind a pipelined request and after a malformed frame) and `CLIPrivacyTests` (fake tokens, sync keys and account numbers planted in the store must appear in no response).
- **The session's suites** (`CLI/Interactive/`, the pure models): `CLIKeysTests` (bytes to keys, split escapes, UTF-8, bracketed paste), `CLILineEditorTests`, `CLIShellWordsTests`, `CLISessionCommandTests` (slash commands through the one-shot parser, the refused options, the menu filter), `CLISessionFlowTests` (one request at a time, the Touch ID resend, stopping and the keepalive), `CLISessionTextTests` (the session's lines and its `/help` pages), `CLISettingsPickerTests`, `CLIStatusLineTests`, `CLIInterruptTests`, `CLIScreenTextTests`, `CLIInlineScreenTests` and `CLIFullScreenTests` (every bordered line exactly the width, at several widths; nothing from the app unescaped; the too-small message), `CLIChooserTests` (the demo's frames against goldens; the small form below 84 × 30) and `CLILookTests` (the look file).
- **Not unit tested:** the app-side request handler (its lock-while-answering checks included), the app's instance lock at launch, the CLI's launcher and Touch ID resend, Ask's stop, and the session's terminal code in `FinancesCLI/` (raw mode and its restore, the engine's poll loop, the two looks and the chooser screen). They are covered end to end on the test profile.
- **End to end:** every command with `--test-profile --json` against the test copy, the refusals (`nc -U`, a copy outside the bundle, access Off, locked with no terminal, a settings change nobody touches), and Ask. Touch ID is answered by a person.
- **The session end to end:** a script drives a real pseudo-terminal against the test copy: the chooser, a question, one stopped with Esc, a follow-up after it, `/budget`, `/tx -n 5`, `/settings` (saving `cli.unlock-for` Off with Touch ID), a resize, Privvy quit (the status line) and reopened by the next question, `/look` both ways, every Full-screen view, and `stty -a` before and after. (The run predates the tap-only Ask: the follow-up and the reconnect note it checked are gone.)

---

## 13. Testing

- **Unit (Swift Testing):** money formatting and signs; spending rules; transfer matching; pending-to-posted carry-over; categorization priority; recurring detector; payroll projection; reverse walk (fixture with known month-end anchors and transfer pairs posted on different days); pending-included vs. pending-excluded start balances; history check statuses; budget builder and pace (v1.1); net worth inclusion toggles.
- **Integration:** `SyncEngine` against `MockPlaidAPI` (the synthetic bank), with scripted failures (`ITEM_LOGIN_REQUIRED`, rate limits, `PRODUCT_NOT_READY`) and multi-page transactions sync. Test all relinking there, never with real banks, to protect Trial slots.
- **Command line (12b):** codec, access policy and clocks, argument parsing, output formats, privacy scan, the socket server over a real socket pair, and the interactive session's models (keys, line editor, commands, frames, the chooser), in `MoneyCore/Tests/MoneyCoreTests/CLI/`. Run end to end on the Mac's test profile, the session in a pseudo-terminal.
- **AI evals (v1.2):** categorizer labeled set (8.2) and Ask scripted questions (8.4).
- **Manual checklist per build:** relink an OAuth bank, launch offline, Face ID lock, background sync while locked (after first unlock), export and import.

---

## 14. Milestones

Estimates assume evenings and weekends, with Claude Code doing most of the typing. Plaid approval runs in calendar time alongside them.

| # | Scope | Estimate |
|---|---|---|
| S0 | Apply for Plaid Production (Trial) and OAuth bank registration; confirm included products. Starts day one, in parallel with M0 | 1 to 2 h of my time, plus waiting |
| M0 | Project, design tokens, Keychain wrapper, Face ID lock, SwiftData schema with `StoreActor` pattern, synthetic fixtures | 10 to 12 h |
| M1 | Plaid client, Link, SyncEngine (accounts, transactions, liabilities, holdings) on Sandbox; Accounts screen; spike S1 | 16 to 22 h |
| M2 | Spending: rules, category map, overview, transactions, recurring (Plaid plus local) | 16 to 22 h |
| M3 | Net worth: snapshots, reverse walk, history check, spike S2, charts with ranges, include/exclude, manual assets | 18 to 24 h |
| M4 | Switch to Production (Trial), light background sync, export and import, polish. **v1 done** | 10 to 14 h |
| M5 | Budget: engine, screens, builder. **v1.1** | 10 to 16 h |
| M6 | On-device AI: categorizer, advisor, Ask with tools; spike S3. **v1.2** | 14 to 20 h |
| v2 | Widget, Markets, flow diagram, investment history estimator, splits | 20 to 30 h |

v1 total: about 70 to 95 hours. Through v1.2: about 95 to 130 hours.

---

## 15. Decisions

| # | Decision | Status |
|---|---|---|
| D1 | Where the Plaid secret lives | **Decided: Keychain on device.** Rotate the secret if the phone is lost. Broker stays possible through `PlaidAPI` |
| D2 | Store in encrypted iOS device backups | Open. Default: **included** (secrets are `ThisDeviceOnly`, so they never go to backups either way) |
| D3 | Estimated investment history | Open. Default: **off** |
| D4 | Reimbursable work spending in budget totals | Open. Default: **excluded** |
| D5 | Minimum iOS | Open. Default: **26** |
| D6 | Income-to-categories flow diagram | **Decided: v2** |
| D7 | File protection level | **Decided: until first unlock** for the store and Keychain, so background sync works while locked |
| D8 | Release order | **Decided:** v1 (accounts, spending, net worth) → v1.1 budget → v1.2 AI |

---

## 16. Spikes (do these first)

| # | Question | Done when |
|---|---|---|
| S0 | What does Plaid's Trial plan include today, and how long do Production access and OAuth bank registration take? | Application submitted in week one. Included products (Transactions, Recurring, Liabilities, Investments, Assets) and Item limits confirmed from current Plaid docs or dashboard and recorded in `DECISIONS.md` |
| S1 | Does LinkKit on iOS need a universal-link redirect for OAuth banks? | Link works with one OAuth bank on the Production Trial plan |
| S2 | Does an Assets report return daily historical balances per account for 730 days? | Report pulled for one Item and compared with the reverse walk; history source chosen. Skip if S0 shows Assets is not on Trial |
| S3 | How accurate and fast is the on-device categorizer? | 50 synthetic merchants: accuracy and latency measured on device |
| S4 | Do the 401(k) and Roth IRA providers return holdings and 24 months of investment transactions? | Both checked; gaps noted in `DECISIONS.md`. Investment providers can be slow to respond, so test them early |

---

## 17. References

- Plaid Trial plan: https://support.plaid.com/hc/en-us/articles/39994173227159-What-is-the-Plaid-Trial-plan
- Plaid billing and plans: https://plaid.com/docs/account/billing/
- Plaid Transactions: https://plaid.com/docs/transactions/ · API: https://plaid.com/docs/api/products/transactions/
- Plaid Investments: https://plaid.com/docs/investments/
- Apple Foundation Models: https://developer.apple.com/documentation/foundationmodels
- Apple TN3193, managing the on-device context window: https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window
