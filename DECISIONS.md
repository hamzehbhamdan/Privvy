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

## 2026-12-06: Ask is a button at the top right of every tab
The spec puts Ask in a floating button at the bottom right; it covered right-aligned amounts. A sixth
`Tab(role: .search)` overflows into "More" on iPhone, and the full-width tab bar accessory took a whole row. Ask is now
a sparkles button in its own glass circle at the far right of each tab's navigation bar (`askButton()`), opening the
Ask sheet.

## 2026-12-06: Charts and page headers
- Anything with time on the x axis is a line: monthly income and spending (Reports), a merchant's months, and the
  last seven days on Home (straight segments, since each point is one day's total; tapping a day still opens it).
  Monthly lines show complete months only, because a month in progress reads as a sudden drop. Bars stay for
  comparing categories.
- Controls above a list stay to one row where possible. On Transactions, the Transactions/Merchants switch and the
  category, account and month filters live in one menu button on the list's card; filters in use show as removable
  chips inside the card. The categorization menu uses a tag icon so it isn't mistaken for a filter.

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

## 2026-12-06: Apple Intelligence search, rules and review
- **Search is parser-first.** `QueryParser` (MoneyCore) reads amounts, dates, direction and category names exactly.
  When Apple Intelligence is available, `SmartSearch` asks it for the same filters and `QueryMerge` keeps only what
  is grounded in the typed text: its merchant words must appear in the request, accounts only when named, categories
  only when the parser found none. If the merged search finds nothing but the parser's does, the parser's wins. The
  model sees the request, today's date and category and account names; never transactions (spec 8.1). The filters it
  produced show as removable chips.
- **Merchants** are a directory built from the ledger (`MerchantDirectory`): totals, usual amount, a 12-month chart, and
  "Always use…" which saves an exact-merchant rule.
- **Rules drafted by Apple Intelligence are proposals.** "Describe a rule" turns a sentence into up to six rules,
  each checked by `RuleValidator` and shown with what it would change (`RulePreview`) before anything is saved. Amount
  clauses come from `RuleClauseParser` (the search parser) rather than the model, which skipped them in testing. The
  model sees the sentence, category names and up to 30 merchant names that share a word with it.
- **Rule priority follows specificity** (`RulePriority.suggested`): exact merchant 50, merchant contains 51–70 (longer
  text wins), amount 80, bank category 85, account 90. A new merchant rule replaces an older rule for the same
  merchant text instead of being outranked by it.
- **Suggested rules** come from the user's own edits: a merchant moved to the same category at least twice.
- **Review queue.** Merchants the model was unsure of wait in "Needs a look" without being changed; confident ones are
  listed under "Sorted by Apple Intelligence" with one-tap correction. A correction is saved as a user mapping, which the
  model never overrides.
- **Ask** gained a `findTransactions` tool that runs the same `TransactionSearch` and returns totals plus at most a few
  short rows.

## Reading values on charts
Touch and drag on any line chart to read its values: a vertical rule snaps to the nearest point and a small card shows the date or month with every series' value (newest first). The card is drawn above all other marks. Vertical swipes that start on a chart still scroll the page. On Home's This week chart a tap opens that day, so tapping and scrubbing both work.

## S&P 500 comparison
The Investments "Value over time" card can overlay the S&P 500 as % change since the first day of the range. Closes come from Yahoo's public chart endpoint (`query1.finance.yahoo.com`, `^GSPC`, 2 years daily), the only non-Plaid host the app talks to. It is unofficial and may break or change without notice, so a failed fetch just shows "S&P 500 data isn't available right now." and keeps the portfolio line. It is fetched only after the user turns the toggle on, with an ephemeral session, no cookies, a generic User-Agent and no personal data in the request. Parsed closes are cached in memory and in the Caches directory (12 hours per ticker since the backfill; see "Fund prices for the backfill"). Each close is mapped to its New York trading date and carried forward over weekends and holidays. The portfolio line includes money added or withdrawn, so it isn't a pure return.

## Production only, with a demo session
Real data always comes from Plaid Production; the Demo/Sandbox/Production switch is gone. Settings has Start demo / End demo: a demo builds made-up banks (and a year of made-up investment readings) in a separate in-memory store with a throwaway vault, so the real store, Keychain tokens and background syncs are never touched. Backup and Delete everything are hidden during a demo. Data saved under the old Demo or Sandbox choice (or the old debug default of Demo) is cleared once on upgrade.

## Sync is scheduled, with a button
Pulling down no longer resyncs. Background refresh keeps data current; Accounts has a Sync button next to Link a bank.

## Budget computes in the background
Budget numbers for a month are computed off the main thread and cached per ledger version; the current and previous month warm up at launch, and the month before the one shown warms up as you browse. Screens show the last numbers with a small spinner while new ones compute, or "Loading budget" the first time.

## Comparisons
Spending this month and the Budget summary compare against a month you pick (1 to 12 months back) or the 12-month average, from a "vs November" menu in the card. The choice is shared between the two cards. Home's weekly card is bars ("Spend this week"): seven separate days, not a trend.

## Line breaks
Card descriptions ("?") break into short paragraphs where they change topic; one-idea descriptions stay one paragraph. Ask answers are one short paragraph, or a lead sentence plus one line per item when they name three or more things; the answer view renders "- " lines as bullets and drops stray markdown. Budget suggestions are one sentence per note.

## Statement import
Accounts → Statements imports a CSV or PDF statement entirely on the phone. PDFs are read from their text layer (one-character selections, so each glyph's text and box agree); pages without one go through Vision OCR. No model is involved: the first file from a bank is drafted by layout heuristics (`StatementReader.draft`), the user checks two sample rows next to a snippet of the page (date, description, amount, money in/out) and names the layout, and `StatementReader.learn` finds the column, sign and date choices that reproduce exactly what they confirmed. The layout is saved as a template; later files that match it parse with no edits and get the same two-row spot check. An on-device model fallback for unknown layouts was considered and left out for now.
- **Checks before saving.** Opening + transactions = closing (sparse UK-style running balances are checked between printed balances); a mismatch names the first row that's off. Rows already saved for the account (same day, amount and cleaned description, count-aware) are skipped, and the file's SHA-256 is remembered so a repeat import says so.
- **Where it lands.** Into an existing imported account or a new one (bank account or credit card). Imported items have ids starting `import:` and never sync with Plaid; transaction ids are a hash of the row's key and occurrence, so re-imports can't duplicate. The account's balance becomes the closing balance when the statement is the newest, and the closing balance is saved as a `.statement` snapshot, which also anchors the investment backfill.
- **Storage.** Templates and file fingerprints live in `import-library.json` (Application Support, complete file protection). They hold column positions, markers and date formats, not transactions, and they are not part of encrypted backups. Delete everything removes them.
- **Limits.** One currency (amounts are read as the account's currency), files up to 25 MB and 50,000 rows, amounts under $100 billion (so totals can't overflow).

## Investment statements
Retirement, brokerage and insurance statements usually have no transaction table, so `ValueStatementReader` (MoneyCore, pure) reads only the statement period and labeled money figures, to save a starting and ending account value as balance anchors. Every line with a two-decimal amount and some label words is a figure (the rightmost amount wins on fund rows; percentages, dates, years and unit counts are skipped; an amount-only line takes the label printed just above it). The closing figure is chosen by label, strongest first: ending/closing balance or value, account value, vested balance, cash value, market value, total value, "your balance", "balance as of"; labels about death benefit, contributions, changes, fees, loans, premiums, units, prices or year to date are never picked. The opening figure is beginning/opening/previous balance or value. The user confirms the figure once; the layout is saved as the figure's normalized label (no digits or dates) plus a few header phrases, and later statements with the same header and label are read with the same choice, even when the heuristic would pick another line. Nothing is read from amounts alone, and dates after today are ignored.

In the app, a file with a closing value and no transactions (or fewer than 3 rows on an investment-looking page) opens a balance-only check: the ending value and optional starting value, each with a clip of the page, a figure picker, and date and amount fields. The user saves them to an investment account or a new imported one (an empty account name takes the layout name). Values are saved as `.statement` snapshots. An imported account's balance is its newest statement; a linked account keeps the balance its institution reports, and the statement only fixes its history. Saving the same file again replaces the same days' values.

Statements can be older than the bank history. The backfill window starts at the earliest live or statement value when that's earlier than the first cash day (at most two years back), and net worth gains those days, carrying back the cash balance from before the first known transaction (marked approximate when there are bank or card accounts). Without holdings, the value after the latest statement is carried flat (`.carried`), not projected with the S&P 500, so the chart ends at the balance the account shows. When the newest value is more than a week old, Investments says which day it's from, and the S&P comparison stops the portfolio line there.

`Recompute.version` is bumped when stored results are computed differently; the app reruns the pipeline at launch when the version or the day changed, so an update or a new day doesn't wait for the next sync.

## Investment history backfill
Net worth used to have no investment value before the first live reading, so the chart jumped by the whole portfolio on link day. `InvestmentBackfill.rebuild` now fills those days (pure, in MoneyCore; the app fetches Yahoo closes and passes them as `MarketPrices`).
- **Holdings walk (preferred).** Start from today's holdings and walk back day by day through investment transactions: undo each transaction's share quantity and add its `amountCents` back to cash. Splits are skipped because Yahoo closes are split-adjusted. Buys and sells of cash-like funds (type "cash" or `CUR:` tickers) are skipped entirely, since both sides sit inside the cash pool and counting them would create phantom cash. Value = shares x close (carried over weekends) + cash. A day is `.rebuilt` only if every held security used a real close; otherwise the price is today's price scaled by the S&P 500 (or flat without an index) and the day is `.estimated`.
- **Fallbacks.** Without holdings, the earliest real anchor (live or statement) is scaled by the S&P 500 (`indexScaled`), or carried back flat; after the latest anchor the value is carried flat. With nothing, there is no backfill.
- **Anchor pinning.** Walk results are compared with real anchors (live and statement snapshots); more than max(2%, $50) off marks the walk unreliable. Unreliable walks and all fallbacks are multiplied by a correction factor interpolated linearly between the anchor/estimate ratios, constant before the first anchor, so statements and readings line up with no jumps. Anchors always win on their own day. A walk within tolerance is left alone.
- **Net worth.** Backfill is used only before an account's first live reading. A day is `.estimated` if any account is estimated, else `.reading` if any account has a reading that day, else `.rebuilt`, else `.carried`. Backfilled days no longer make the range change "cash only"; `NetWorthChange.investmentsEstimatedUntil` gives the last estimated/rebuilt day. The UI shows `.estimated` days differently from real and `.rebuilt` days.

## Fund prices for the backfill
To price past holdings, the app fetches 2 years of daily closes per held ticker from the same Yahoo endpoint, plus the S&P 500 for estimates. Settings → Investment history → "Look up prices for my funds" is off by default and controls the ticker requests (the Investments chart offers to turn it on when values are estimated); with it off only the S&P 500 is fetched and past values are index estimates. The S&P 500 is fetched automatically when there are investment accounts, since the estimates need it; that request carries nothing about the user. Requests send only the ticker symbol (no amounts, account names or identifiers), use an ephemeral session with no cookies, and are cached per ticker in Caches for 12 hours (file protection until first unlock, like the store, so background syncs can read it); a ticker that fails isn't retried until the next launch. The pipeline only reads the cache, then the app refreshes stale tickers in the background and recomputes if anything changed. Demos never send tickers. Delete everything clears the price cache.

## Charts in Ask
Ask has a `showChart` tool. The model picks only the subject (spending, income, net worth, investments), the split (month, week, day, category, merchant), a period from a fixed list, an optional category or merchant, and a short title. The app computes every value from the same calculators as the rest of the app and draws a native chart under the answer (bars over time, a line for net worth and investments with estimated stretches dashed, ranked bars for categories and merchants: top 7 plus Other). The model gets back a one-line summary (total, largest, smallest or start and end) so it can write one sentence; it never receives or writes the series, which keeps the 4,096-token window free and the numbers exact. Without Apple Intelligence, questions with "chart", "graph", "trend", "over time" or "by month" get the same chart from keyword rules.

## Small talk in Ask
"hi", "thanks", "ok", "bye" and "what can you do" never reach the model. With "always call a tool" in its instructions and the last question in its context, the model answered "hi" by calling every tool and printing a figure, which read as a repeat of the last answer. `SmallTalk.classify` (MoneyCore) matches a message made only of greeting, thanks, acknowledgement, farewell or help phrases plus filler words, and Ask replies with fixed text; greetings and help add three tappable questions. A message with anything else in it ("hi, what did I spend this week?") goes to the model as before. "yes" or "no" right after an answer that ends in a question also goes to the model. The instructions now say to answer only the newest message, never to repeat an earlier answer, and to answer small talk without tools, for anything the classifier misses. When the model's reply has no words (it sometimes answers "- $82.98") and one tool ran, Ask shows that tool's own sentence instead; a lone bullet renders as plain text.

## 1W range
Net worth and investment value charts have a 1W range (the last 7 days, daily points). Ask's net worth tool takes "1W", the keyword fallback maps "week" to it, and Ask charts have a "past week" period drawn as daily bars. The net worth card's filled area used to pull its axis down to $0, which drew a week's move on a six-figure balance as a flat line; balance charts (`fitToData`) now scale to their values and fill down to the bottom of that range, and axis labels gain a decimal when the range is narrow ($66.4K, $66.6K). Spending so far against the plan keeps its $0 baseline.

## Money in transit between accounts
*Replaced by "Money between accounts is lined up in history only" below: nothing is held as on its way any more.*

Money moving between the user's own counted accounts never counts as a gain or a loss. Matched transfer legs (both posted) were already moved to the same day; the jumps came from legs that post days apart, pending legs, and imported rows with no Plaid category.
- **Wider matching.** `TransferMatcher` pairs legs up to 7 days apart, the same week money is held as on its way (3 when no accounts are passed). Rows with no Plaid category, such as imported statement rows, qualify by wording (`TransferKeywords`: "payment thank you", "autopay", "online transfer", ...), unless the user filed them under another kind of category. The Categorizer uses the same list to file them under Card payments or Transfers. Every account counted in net worth takes part, hidden ones included, since hiding an account doesn't take it out of net worth.
- **In transit.** `TransferTransit.adjustments` adds the amount back to net worth for each day from the posted leg's day through today when the other side hasn't arrived yet (still pending, or not shown). For a pending counterpart, today is adjusted only if that account's reported balance doesn't already include pending. After 7 days with no other side, the leg counts as a real outflow on its own day.
- **Plausible only.** A leg with no visible other side is held only when it plausibly moves between counted accounts. In order: (1) history: earlier settled legs of the same kind from the same account (same description; for a card, any payment when none match) in the last 180 days, on days every possible target account already had history. If any paired with a counted account it's held; if none did, its other side is an account that isn't linked or counted (a store card paid from checking but never linked, a card paid from another bank), so it's money in or out the day it posts. (2) Last digits written in the description ("x4821", "ending in 1177", "SAV...9032"; bare dates and amounts don't count): naming a counted target account means held, naming none means not, this account's own digits are ignored. (3) Wording: a card payment between a counted bank and a counted card is held; a plain transfer needs wording that points at one of the user's bank accounts. Zelle, Venmo, PayPal, Cash App and wires are never held. Excluded and investment accounts never take part.
- **Balance already moved.** Some banks lower a card's balance before they list the payment. A leg isn't held when the other account's latest sync reading before the leg's day, moved forward by the rows listed since, already explains the leg's amount (within $1 or 0.5%). Its history is then lined up as if both sides posted on the leg's day, instead of counting the payment twice until the next sync lists it.
- **Headline.** `Insights.inTransitCents` (today's adjustment) is part of `netWorthCents`, so the headline, widgets, Siri and Ask match the chart's last point. The balance breakdown stays as reported; Ask's accounts answer names the amount on its way. `Recompute.version` is 5.

## Weekly recap and alerts
Both are local notifications worked out on the phone after each foreground reload and background sync. No server is involved, nothing is sent, and demo data never sends any.
- **Recap.** `WeeklyRecap.build` (MoneyCore, pure) covers Monday to Sunday: spending against last week (or the same days of last week while the week is in progress), the top three categories, bills due the next week and the net worth change. Clauses are dropped from the end past 180 characters. The app schedules it for the coming Sunday at 6 PM and rebuilds it on every sync, so it carries the latest numbers. With fewer than three days of the week synced it just says the recap is ready.
- **Alerts.** `MoneyAlerts.detect` finds large charges (over a chosen amount, $500 by default), unusual charges (at least $50 and three times the median of at least three earlier charges at the same place in the past year), new subscriptions (a recurring stream whose first charge is in the last 60 days, with history before it), and price increases (a set price, the same for the two charges before, that rose by at least 5% and $1). A known bill at its usual amount is never a large charge, and bills that differ every time (utilities) never get price alerts.
- **No floods, no repeats.** Alert ids are stable (`charge:<pending id or id>`, `sub:<merchant>`, `price:<merchant>:<day>`), so a pending charge that posts doesn't alert twice. Shown ids are kept for 120 days. Turning alerts on marks everything current as seen, alerts look back at most a week, and at most three are shown per sync.
- **Privacy.** Bodies have merchant, amount and account name, never account numbers or masks. Both categories set a hidden-preview placeholder, so with iOS's default Show Previews (When Unlocked) a locked phone shows only "Open Money to see it". "Hide amounts and merchants" makes every notification say only that.
- **Taps.** The recap opens Home; an alert opens Spending with that charge's edit sheet.

## Siri and Shortcuts
App Intents answer from the same `AppModel` the screens use, registered with `AppDependencyManager` at launch, so Siri and the app never disagree; a demo answers with demo numbers. Intents: Spending (period, optional category), Net Worth (with the month's change), Upcoming Bills (days ahead), Budget Status, and Ask Money (runs the same on-device Ask and reads the last answer as one sentence). Every intent requires an unlocked device (`.requiresAuthentication`), because Siri reads amounts out loud. App Shortcuts phrases work without setup ("What's my net worth in Money"), and Settings links to the Shortcuts app. `AppModel.load()` is shared and idempotent, so an intent that launches the app loads the store once.

## Net worth breakdown
The net worth card's assets and debts bar moved into an "Assets and debts" row that opens in place (collapsed by default, remembered between launches). Collapsed, it shows the two totals; open, it shows the bar, then every counted account and manual asset grouped as Checking, Savings, Investments and Other assets, then Credit cards and Loans. Each group lists the largest balance first, and each account opens its detail page. `NetWorthParts.build` (MoneyCore) builds this from the same ledger as `Insights.netWorthCents`, and the lines always add up to the headline: money on its way between accounts is its own line when there is any, and the footer shows the net worth total. Accounts left out of net worth are left out here too. Details show the bank and last four digits, skipping the bank when the account is already named after it.

## Past net worth: statement timing and payroll-funded plans
Two things made rebuilt history wrong or needlessly dashed.
- **Statement timing.** A card statement covers activity through its closing date, which can be a few days before the date it carries; some issuers (and the demo) date it the day after closing, before that day's charges. Statement anchors now match when the rebuilt end-of-day balance on their day or any of the 3 days before is within $1 (`HistoryCheck.rebuilt(for:in:)`, also used to infer pending inclusion). Sync readings still match their exact day. Before this, one day's charges on the statement date flagged the card as drift, and every day before the statement was drawn dashed.
- **Payroll-funded plans.** Workplace plans (401(k), 403(b), 457(b), pensions and similar subtypes) that report buys but no contributions are funded from paychecks that never appear. Walking them back turned each buy into cash that was never there, so past values stayed near today's (in the demo, $21K too high a year back). For those plans the cash pool comes from a forward pass instead: a buy is paid from cash on hand (sale proceeds, dividends) and the rest from that day's paycheck; cash today that this doesn't explain was there from the start. Plans that report contributions, and every other account, walk back as before. The demo IRA now reports its contributions; the demo 401(k) doesn't, like many real plans.
- **Saying why.** `Insights.historyGap` names the counted bank or card that sets the dashed boundary (its history starts then, or it doesn't match a balance it reported), and the Home card says so under the chart when the range reaches before it. Dates outside the current year show the year. `Recompute.version` is 6.

## Transactions: full history once, then only what changed
- **First sync.** `/transactions/sync` starts with no cursor, so Plaid sends everything it has (up to 730 days, as requested at Link). Later syncs pass the saved cursor and get only what was added, changed or removed since, so a sync in the middle of the day misses nothing: a row that posts after it comes in the next one, and pending rows that settle arrive as removed plus added. If any page fails, the whole run is thrown away and restarts from the saved cursor; the cursor moves only after the rows are saved. Background refresh keeps a single page only when it's the last one.
- **Investment rows.** `/investments/transactions/get` has no cursor. The first fetch reads 730 days. Later fetches read from 14 days before the last fetch day (`Item.investmentsSyncedThrough`), and the stored rows in that window are replaced by what came back, so late trades are added and canceled ones go away. Before this, every fetch read only the last 30 days and never removed anything.
- **Resync all history.** Settings → Sync downloads everything again for every linked bank (`SyncMode.rebuild`): no cursor, 730 days of investment rows and fresh card statements. Stored transactions are replaced only when Plaid says the history is complete, and categories, notes and other changes the user made are kept. If anything fails, nothing is replaced. Imported statement rows live in their own accounts and are never touched. It's off during a demo. `Recompute.version` is 7.

## Bills come from their own charges
Bills from Plaid showed blank names, a bare "Pro", "next Nov 1" in December and Late marks on bills that were paid. Plaid sends an empty `merchant_name` for streams it can't name (often transfers), sometimes only the plan name, and a predicted date it never moves forward; and a bill counted as paid only when a charge's merchant name matched the bill's name. `BillResolver` (MoneyCore) now rebuilds every stream from its charges: Plaid's `transaction_ids` (now decoded and stored), plus later rows on the same account with the same merchant and a similar amount.
- **Name.** What the charges are called in the transaction list, then Plaid's name, then the bank wording cleaned up (the company out of ACH lines, "Zelle to Jane Doe", processor prefixes, store numbers and places dropped), then the category. Blank and one-word plan or filler names ("Pro", "Payment") never win; a plan word is added back ("Acmeai Pro").
- **What's a bill.** Transfers between the user's own accounts aren't bills. Neither are card payments into a linked card, since the card's due date already shows those. Peer payments (rent paid to a person) and payments to cards that aren't linked are bills ("Northwind Card payment"). Recurring paychecks the payroll schedule already shows, and transfers in, aren't listed as income. The bill's category is the one most of its charges are filed under, so budgets see rent as Household instead of Other.
- **Schedule.** Due days come from when it actually charged (the most common day of the month; both days for twice a month). The next due day is the first after the last charge. A bill that missed two due days in a row, or is 45 days late, has stopped and isn't shown.
- **Paid, upcoming, late.** Each charge pays the due day it's closest to, within half a period, so early and late payments count. An unpaid due day is late 5 days after (2 for weekly). Nothing is expected before the first charge. The same bill seen twice (two streams, same name, cadence and amount) shows once.
- **Bill page.** Tapping a bill, a deposit or a calendar entry opens its schedule, the account it's paid from, the bank's wording and every charge behind it. Alerts for new subscriptions and price increases use the bill's own charges too. `Recompute.version` is 8.

## Investment returns are time-weighted
The "vs S&P 500" chart used to compare the change in account value against the index, so a deposit read as a gain and a withdrawal as a loss. In the demo, plain value change over a year was +45% against a market return near zero. The portfolio line is now a time-weighted return, which is how funds and indexes quote theirs (`InvestmentReturns`, MoneyCore).
- **Daily return.** The change not explained by money moving, over what was invested that day: `(value − yesterday's value − money in) / (yesterday's value + money in)`, summed over the investment accounts that had a value both days. Days chain into a growth index, stored as `NetWorthDay.investmentsGrowth`, and a range's return is the ratio of its ends. Counting the deposit at the start of the day means a balance that shows a deposit a day after its transaction still evens out.
- **What counts as money moving.** Cash rows that are contributions, deposits, withdrawals, rollovers or transfers; transfers of shares in or out, at their price; and for workplace plans that report only buys, the paycheck money behind each buy (the same forward pass as their rebuilt cash). Buys, sells, dividends, interest and fees are returns, not money moving. So are splits, mergers and other corporate actions.
- **Gaps and new accounts.** Money moved while an account's value is only carried forward (no reading that day) is counted on its next reading, so it doesn't show as a dip and then a jump. A newly linked account joins without counting as a gain.
- **No transactions to go on.** An investment account that reports no investment transactions (or a statement-only one) can't say when money moved, so a one-day change of more than 15% there is taken as money moved, not a return.
- **Demo.** The demo's year of investment readings is walked back from today through the S&P 500's cached closes (a made-up market when there are none) and its own deposits, so its line tracks the index. `Recompute.version` is 9.

## Money between accounts is lined up in history only
Holding money as "on its way" guessed at legs whose other side hadn't shown up yet (from history, last digits, wording and balances) and was often wrong about today. That estimate is gone: today's net worth is the balances as the banks report them, and a leg whose other side hasn't posted counts as it is. Once both sides have posted, the past is lined up so a transfer never draws a dip and a jump.
- **Banks and cards.** `TransferMatcher` pairs posted legs up to 7 days apart, and `CashSeries` moves both to the earlier leg's day (unchanged).
- **Banks and investment accounts.** A posted transfer-like bank row and an investment account's cash deposit, contribution, withdrawal or transfer (`InvestmentReturns.cashFlow`) in the same amount, going opposite ways, at most 7 days apart, are a pair (`TransferAlignment.investmentLegs`). The investment value already moves on its own row's day, so cash is shifted on the days between, as if the bank row posted that day too. Today is never adjusted.
- **Removed.** `TransferTransit`, the pending-pair matcher, the "On its way between accounts" line under net worth and the in-transit clause in Ask's accounts answer. `Recompute.version` is 10.

## Manual assets have dated values
A manual asset (cash on hand, a car) is a list of values, each with the day it applies from, such as $2,000 as of Jan 10 and $3,000 as of Mar 4. They are stored as `BalanceSnapshot` rows (`manual:<id>`, one per day), and past net worth carries each value forward until the next one and counts nothing before the first. The asset's own value is always its latest-dated value. Values are added, edited (amount or date) and deleted from the asset's page in Accounts; the last remaining value can't be deleted. Renaming or toggling include-in-net-worth writes no value (`StoreActor.updateManualAsset`). Adding an asset asks for an "As of" date, and no date can be in the future.

## Account history in Settings, and resetting one account
Settings → Sync → Account history lists every account by bank with how many transactions the app holds and how far back its balance goes, plus imported and manual ones. An account's page shows its transactions (count, first and last day, pending), investment transactions and holdings, balances saved by syncs, statement balances, how far back its history goes and whether it matches the balances it's been checked against (`AccountCoverage`, MoneyCore).
- **Reset this account.** Plaid sends a bank login's transactions as a whole, so `SyncEngine.resetAccount` re-downloads the item from a nil cursor (like Resync all history), but only this account's stored rows are replaced (`replaceTransactionHistory(onlyAccounts:)`); the bank's other accounts just get what's new or changed. Its card statement is fetched again, and an investment account reads the full two-year investment window (a bank account keeps the usual 14-day one). Categories, notes and rules are kept, and nothing is replaced unless Plaid says the history is complete.
- **What was pulled.** After a reset the page shows how many transactions the account has now against before, and how far back it goes. It's kept until the app quits. Imported statement accounts can't be reset; demo data doesn't sync.

## Review fixes: rules the code now follows
A full review of the existing features (no new ones) turned up these rules. Each was a bug or a guess before.
- **Budget pace.** A paid card statement isn't a bill still due (`Liability.statementPaid`) and shows "Paid". A bill past its due day is still owed until it's more than half a cadence late (`isMissed`), then it's treated as skipped. Only bills that actually charged this month count as paid; a yearly bill is never assumed paid. "Days left" counts today, on Home and Budget alike.
- **Side income** is averaged over the months since its first deposit, not over a fixed 12. A pending paycheck counts toward the payroll schedule.
- **Search periods** in the future ("next month") match nothing instead of the whole history (`QueryPeriod.range` returns nil).
- **Statement import** numbers same-day, same-amount rows by occurrence, so importing the same file twice adds nothing and two real coffees on one day both stay.
- **Sync.** Balances are saved right after transactions, before optional products (investments, liabilities, statements), and a failed optional product doesn't fail the sync. A light sync whose page was thrown away doesn't move `lastSyncAt`. Only one sync runs per bank at a time. An investment window that comes back empty never deletes stored trades. Retries wait 2, 4 then 8 seconds, and errors that can't succeed aren't retried.
- **App state.** Recomputes are coalesced, and a reload that finishes after a newer one is dropped (generation counter). Demo turns on only once its data is ready, and rolls back on failure. Delete all data disconnects every bank first and deletes nothing if any disconnect fails. If the store can't open, the screen says which step failed; if the Keychain isn't usable, linking is blocked. The app reloads when the day changes, and the sync-due check uses the bank synced longest ago.
- **Edits.** Changing only a transaction's note doesn't pin its category.
- **Ask** sends the model totals and counts, never transaction rows or account masks, and restarts its session when the data changes.
- **Lists** (latest transactions, merchants, search) use only counted accounts, like the totals beside them. Reports cover the last 12 complete months.
