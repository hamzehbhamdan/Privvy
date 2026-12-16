# Answer features from the guided3 review (session A, Dec 16)

These are the answers the owner asked for in his guided3 label review, plus two date fixes and asking back. No new
question types: the 36 stay the same. Code still works out every figure. The examples below come from the demo
world, where today is Thursday Dec 10, 2026.

## What answers say now

| Question | Before | Now |
|---|---|---|
| Rank my months | The highest and lowest months only | Every full month this year, highest first. December is left out because it's only partly over: "December so far (10 days): $2,671.29, not ranked." |
| Rank: other ranges | This year only | The last N months ("last 6 months"), since a month ("since June"), between two months ("January to June"), or a past year |
| Top places | Always 5, across all spending | A count from the words ("top 3", "ten biggest"; 5 when none is said) and a category ("on groceries" counts only grocery purchases at each place) |
| Pay a card from checking | Took off the card's whole balance | Takes off the statement payment that's due (Harbor $1,351.30, not $1,904.95). "Pay off ... in full" still takes off the balance. If nothing is due, it takes off the balance and says so |
| Pay an amount from savings | "if I pay 2000 from savings" got no answer (33 of 170 dev pay-from questions) | Reads amounts written without "$": "2,000", "500 dollars", "a 3k payment" |
| Budget left after a purchase | Budget left only | "... Spending $85.00 would leave $702.72." |
| Budget, past month | The month's total against the plan | Also each category that went over: "Over budget: Drinks & dining ($613.86 spent of $475.00), ..." |
| Next paycheck | The date | The date and how far off it is: "Dec 15, in 5 days". With no paycheck found: "I don't know when your next paycheck is: I haven't found a regular paycheck in your accounts yet." |
| Average income | One average | Says when interest is part of it, and splits it out: "Salary $X a month and Interest $Y a month" |
| Subscriptions | One monthly total, with yearly ones folded in | Each one by name. Yearly and quarterly ones are listed apart at their real price ("Stonebridge Cloud $120.00 a year (next Jun 20)") and kept out of the monthly total |
| Bills total | Bills only | Bills and subscriptions, each by name. Ones paid less often than monthly are listed apart |
| What's due | "the next 21 days" ran through Dec 30 | Each answer gives its last day. "Rest of the month" and "end of the year" now run through Dec 31. A window that ends on a holiday is named by it: "before Christmas (through Dec 24)" |
| "Why was my spending so high in September?" | Declined | The September breakdown, opening with: "I can't tell why; here's where the money went." |

These were already in place and were left as they were: spending by category lists every category, net worth gives
both its high and its low, and budget-over lists each category with what was spent and what was budgeted.

## Dates

- Short month names: "sept", "sept.", "sep" and "dec" read as months.
- Holidays and named days end a period: "before christmas" runs through Dec 24, and "by christmas" through Dec 25.
  Also read: Thanksgiving and other US holidays, weekdays ("by friday", "next thursday"), "the 20th", "dec 20",
  "12/20", and "the end of the month/year". The code is in `Calculators/Search/NamedDays.swift`; dates are worked
  out by code, with no lookup table.
- "Since X" starts a period that runs to today: "since june", "since thanksgiving", "since last month",
  "since the start of the year", "since nov 20", "since 2025". It is said back as "since Nov 26".

## Asking back

When the words leave open something that changes the figures, typed Ask asks a short question and offers 2–3
choices to tap. For now there is one such case: a ranking that names the current month ("was december my most
expensive month?").

> December has only 10 days of spending so far. Rank it with the full months?
> **Leave December out** · **Include December so far**

- The app (iPhone and Mac share one view) shows the question with a button for each choice. Each choice opens its
  own answer.
- The CLI has nothing to tap. It prints the first choice's answer, then: "Or ask: “Rank my months by spending this
  year, with December so far.”"
- The eval grades the first choice, since that is what shows when nobody taps.
- Words that already settle it ("including december", "this year") get no question back.

## Checks

- **MoneyCore tests:** the full suite has 1,878 tests, including 18 new feature tests in
  `Ask/Questions/AnswerFeaturesTests.swift`. All Ask, CLI and golden tests pass (662). The only failures in the full
  run were 4 timing-sensitive Nearby and CLI transport tests. They also failed before these changes when the machine
  was busy, and they pass when run alone (74 of 74).
- **Golden answers updated on purpose:** 38 of 228 typed and 14 of 214 tap. The changes are only in the kinds
  above: monthRank, incomeAverage, nextPaycheck, budgetPastMonth, billsTotal, upcoming, payFrom and one
  purchaseCount ("since january" now reads as this year). I read each diff before writing it.
- **Eval refill:** `ask-eval expect` on copies of guided2a/b and guided3a/b gives the same expected figures. guided3
  is byte-identical; guided2 differs only in the JSON encoder's spacing. No figure key changed meaning.
- **New eval keys:**
  - `amt:<dollars>`: an amount the question names, so `diff:budget.free:this_month|amt:85` gives $702.72.
  - `storeCat:<merchant>:<category>:P`: one place's spending in one category.
  - `avgIncomeType:<category>:<months>`: one kind of income averaged on its own, such as interest.
- **Dev-set read check:** `ASK_READ_DUMP` (in `GoldenDumpTests`) read all 1,348 dev questions for the changed kinds
  (`tools/kind-classifier/Fixtures/dev-*`). It found three misreads, all now fixed:
  - Pay-from with an amount written without "$".
  - "Shops and restaurants" read as the dining category.
  - "Through the end of the month" called a New Year's window.

  guided4 and heldout4 were not opened.
- **App builds:** iOS (Money) and Mac (MoneyMac) both build.

## Left for later

- "Balance in checking if I pay 500 toward the Granite card" pays the Granite statement ($704.33), not the $500
  asked. Before this change it paid the whole balance, so this isn't a regression. Fixing it means the sentence's
  paying blank would have to show "$500 toward Granite".
- "What's due tomorrow" looks at today only (`upcoming(days: 1)`). This was already the case before this change.
- Subscriptions in one category ("my streaming subscriptions") aren't filtered yet.
- Asking back covers only the partial month in rankings. Other places where it could apply are open.
