# Brief: write "hard" training templates for a question-type classifier

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). Others have already written plain templates. Your job is the hard ones: templates
that sit right next to a neighbouring type, where one word or idea decides which type it is.

Rules:

- Read ONLY this brief and `kinds.txt` (same folder). Do NOT open, list, grep or search any other file or folder:
  not any repository, git history, question sets, fixtures, templates, results, reports or other scratch folders,
  and not the web.
- Don't copy or lightly reword the examples in `kinds.txt`.

## The neighbour groups

Each group lists types that are easy to mix up, with what tells them apart (from their descriptions in `kinds.txt`).

1. **Net worth:** `netWorth` (the figure now, and what it's made of) · `netWorthChange` (up or down over a span,
   from what to what) · `netWorthHigh` (the highest or lowest point over a span) · `investments` (only the investment
   accounts: their total, last month's change, biggest holdings) · `allBalances` (every account listed).
2. **Budget:** `budgetLeft` (this month as a whole: plan, spent, what's left) · `budgetCategory` (one category's
   budget, this month or a past month) · `budgetOver` (which categories are over budget or over pace) ·
   `budgetProjection` (where this month will end at the current pace) · `budgetPastMonth` (a past month as a whole
   against its plan) · `afford` (whether a purchase of some amount fits).
3. **Money in vs money out:** `incomeIn` (what came in during a period) · `incomeAverage` (typical monthly income)
   · `cashFlow` (in minus out: what was left) · `spendTotal` (all spending in a period) · `spendAverage` (typical
   monthly spending) · `nextPaycheck` (the next pay date and amount) · `runway` (how long savings would last).
4. **Bills:** `subscriptions` (the list of subscriptions and their total) · `recurringOne` (one named bill or
   subscription) · `recurringCompare` (two named bills side by side) · `billsTotal` (what all bills and
   subscriptions cost per month) · `upcoming` (what's due in the coming days) · `cardPayment` (a credit card payment
   due) · `cardDebt` (what's owed on cards).
5. **Spending breakdowns:** `spendTotal` (one total, all categories) · `spendOn` (one category or one store) ·
   `spendByCategory` (split by category, or the biggest category) · `topStores` (which stores or merchants) ·
   `monthRank` (which month was highest or lowest) · `monthCompare` (one month against another) · `purchaseCount`
   (how many times or purchases) · `spendCompare` (two categories or stores in the same period) · `bigPurchases`
   (single purchases over an amount) · `spendAverage` (typical month).
6. **Accounts:** `balance` (one account or kind of account) · `allBalances` (every account) · `balanceCompare` (two
   balances and the difference) · `payFrom` (an account's balance after paying something) · `cardDebt`.
7. **Not supported:** `none` for asks that sound like one of the above but want something no type gives: doing
   something (cancel, move, pay, set a budget), advice or a judgment ("should I", "is that bad"), a forecast beyond
   this month, a reason why, other people's money, or a figure no type gives.

## Output: `/Users/someone/scratch/templates-hard/out/h2.tsv`

One line per template: `kind<TAB>template` (a real tab character). `kind` is a type id or `none`.

- For **every type in groups 1 to 6, write 8 templates** (a type in two groups still gets 8 in all). Each
  should be close to a neighbour in wording but clearly belong to its own type: use the neighbour's vocabulary where
  natural, and let the deciding word or idea carry the meaning ("highest", "change", "only my investments", "left",
  "by month end", "how many times", "which month", "which stores", "each month on average", "after paying").
- Also write **contrast pairs**: two templates, one for each of two neighbours, that differ by only a few words.
  Include at least 2 such pairs for every group. Put them as two ordinary lines.
- For **none, write 40 templates** that sound like a supported type from the groups above but ask for something
  else (at least 5 per group).
- Lean toward full sentences and indirect asks, with some context before the question. Still include some short ones.
- Don't add typos; a tool does.

Slots (write them exactly like this; a `2` gives a second, different value of the same slot):

| Slot | Filled with |
|---|---|
| `{store}`, `{store2}` | a shop or merchant name |
| `{category}`, `{category2}` | a spending category word (groceries, dining, shopping, rides, health…) |
| `{bill}`, `{bill2}` | a recurring bill or subscription name |
| `{account}`, `{account2}` | an account name or kind (checking, savings, a credit card's name, the 401k) |
| `{month}`, `{month2}` | a month name or short form |
| `{amount}` | an amount like `$300` or `300` |
| `{days}` | a number of days |
| `{n}` | a small number (2 to 12) |
| `{period}` | a time phrase ("last month", "this year", "in {month}") |
| `{span}` | a net worth time span ("this year", "the past 6 months") |
| `{window}` | an upcoming window ("the next 2 weeks", "before the end of the month") |

When done, check every line has exactly one tab and a known kind or `none`, then reply with only the count per type
and anything you were unsure about. Don't paste the templates into your reply.
