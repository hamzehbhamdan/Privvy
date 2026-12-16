# Type definitions that overlap: findings from the overnight run (Dec 15-16)

These are design findings, not changes. Nothing here was forced into the training data: every template keeps the type
its author gave it. Evidence comes from three places:

- **Template dev**: pooled five-fold confusions on held-out template families (v3 data, placeholders for names; 10,479
  misses of 107,343 questions). Counts are questions, 24 per template, so 24 is one template.
- **Natural dev**: misses on dev-natural d1-d3 (369 questions), only to describe what goes wrong, never fed back into
  templates.
- **The app's own code**: `Questions.fitted` (`MoneyCore/Sources/MoneyCore/Ask/Questions/Questions.swift`), which
  moves a picked type to a neighbour from what code reads in the question.

## 1. `netWorthHigh` is also the lowest

The description says "the highest and lowest net worth over a span", but the id and the authors' templates lean to
"highest". Questions about the lowest go to `netWorthChange` (template dev: netWorthHigh -> netWorthChange 80;
natural dev: "What's the lowest my total wealth has dipped to in the past 12 months?" -> netWorthChange, both the
classifier and the ensemble).

**Suggest**: say "highest or lowest" in the type's suggestion and description, and ask the next template authors for
"lowest" forms. A rename (`netWorthRange`) would help readers of the code but not the classifier.

## 2. The budget status trio is told apart by code, not wording

`budgetLeft`, `budgetCategory` and `budgetPastMonth` give the same kind of answer (plan against spending); what
differs is whether a category or a past month is named, which `fitted` already reads (budgetLeft -> budgetCategory
when a category is named, -> budgetPastMonth when a past month is). Template dev confuses them both ways:
budgetCategory -> budgetPastMonth 165, budgetPastMonth -> budgetCategory 114, budgetCategory -> budgetLeft 102,
budgetLeft -> budgetCategory 97.

Training the three as one label (`--merge budgetCategory=budgetLeft,budgetPastMonth=budgetLeft`) and letting `fitted`
split them was neutral to slightly better on the app path (same 17 wrong at no cutoff; 74.0% vs 72.1% shown at 98%
right).

**Suggest**: one classifier label for "how is my budget doing", code picks the type. `budgetPastMonth` has no case in
`fitted`, so the merged label must be `budgetLeft`.

## 3. `accountsIn` reads everyday words as accounts, and `fitted` then leaves the right type

`accountsIn` treats "owe", "debt", "card(s)", "credit", "invest", "retirement" as naming accounts. `fitted` moves
`netWorth` and `allBalances` to `balance` when any account is read. On natural dev the classifier was right, at 0.98
to 1.00, on four questions the app then answered as `balance`:

- "everything I own minus everything I owe, what's that come to" (netWorth)
- "so if I added up everything I own and subtracted what I owe, where do I stand" (netWorth)
- "how much do I own after debts, broken down" (netWorth)
- "can you give me a quick rundown of all my accounts, cards and retirement included, with what each one has?"
  (allBalances)

That's 4 of the best model's 14 wrong answers on the app path, and no classifier change can fix them. Training the
balance types as one label made things worse (22 wrong vs 17), because code can't split them reliably.

**Suggest** (a code change for the owner to decide; not applied): `experiments/fitted-networth.patch`. In `fitted`,
`netWorth` and `allBalances` move to `balance` only for an account by name, or checking, savings or cash; the cards
and investments read from "owe", "debt", "cards", "retirement" or "invest" are part of what these two add up.

Measured in a scratch build only (00:20): on dev-natural it changes exactly these 4 questions, in all four versions,
and nothing else. Apple alone (version 1) shows them too, instead of "did you mean". The 262 Ask tests pass with it.
With it, the best setup's app path at cutoff 0.6 goes from 5 wrong (98.3% right of shown) to 1 (99.7%).

## 4. `none` is two different things

Template dev's biggest confusions are all at the edge of none: none -> spendOn 252, none -> balance 230,
none -> recurringOne 193, payFrom -> none 180, afford -> none 162, none -> cardDebt 139, none -> incomeIn 131.

The "none" templates mix:

- (a) questions code already declines after the type is picked: advice, "why", "should I", actions
  (`Questions.k.unknowable` runs after the type and declines them);
- (b) questions for another figure: per visit, per day, a forecast past this month, a percent, interest charged.

Only (b) needs the classifier. On the app path, many (a) misses cost nothing, because they're declined either way.

**Suggest**: keep both in training (n1 and n2 lifted none-right from 76% to 89-91% and helped coverage at a cutoff),
but grade the classifier on the app path, where (a) is caught.

## 5. Subscriptions, bills, recurring: the totals overlap

- `subscriptions` gives every subscription with the monthly and yearly total.
- `billsTotal` gives bills and subscriptions per month, apart.

"How much do my subscriptions cost a month" is fully answered by both. `recurringCompare` with one bill named becomes
`recurringOne` in `fitted` (template dev: recurringCompare -> recurringOne 152, which code fixes).

**Suggest**: accept `billsTotal` for a subscriptions-total question (a `kindAlso` in grading), or have `billsTotal`
answer bills only and point to subscriptions.

## 6. `upcoming` includes `cardPayment`

Card payments are part of what `upcoming` lists. "When's my card due" is `cardPayment`; "what's due" is `upcoming`.
Both answers show the card payment.

**Suggest**: accept `upcoming` for card-due questions in grading, or keep them apart only when a card is named.

## 7. "Biggest" with no axis

"biggest spending bucket this year?", "who's getting all my $$" and "where does most of my money go" can be read as
categories (`spendByCategory`), stores (`topStores`) or months (`monthRank`). The axis is in one word ("bucket",
"who", "month"), so these are honest coin flips for a person too.

**Suggest**: nothing in the definitions; the classifier's confidence on these is low (0.4-0.9), so a cutoff holds
most of them back.

## 8. Two investment accounts at once

"what's in my IRA and 401k altogether" was labelled `investments` by its writer. With only two investment accounts,
that's the same as both balances (`balanceCompare`) or the investments total. `fitted` moves investments to balance
for one named account, not two.

**Suggest**: `investments` when every investment account is named; a `kindAlso` of balanceCompare otherwise.

## 9. Income against spending

`cashFlow` covers "how much did I save", "what did I net" and "income less spending". Template dev sends cashFlow to
incomeIn 106 times, and spendTotal to incomeIn 81 times. The descriptions are clear; the confusions are vocabulary
("save", "net", "keep"), which more templates helped.

**Suggest**: no definition change.

## 10. `fitted` was built to fix Apple's picks; in classifier mode it mostly moves right ones

`Questions.fitted` moves a picked type to a neighbour from what code reads (an account, a category, a month, a bill).
It was written for Apple, whose type picks are right on 82% of supported dev questions. The classifier is right on
97%, and it learned the same distinctions from the authors' labels. On d1-d3, `fitted` changed 6 of the classifier's
answers: 5 for the worse, 1 for the better (under the cutoff). On d4, 3 of the 5 wrong answers at the cutoff were
`fitted` moves of a right type (see the ledger).

**Suggest** (a code change for the owner to decide; not applied): `experiments/classifier-type-stands.patch`. In the
classifier modes, use the classifier's type as is; keep `fitted` for Apple's picks and for version 4's comparison. A
detail code can't read still ends in "did you mean", so this can't add a figure for a missing detail. Measured on
d1-d3 it equals finding 3's fix; it was noticed on d4, so d4 doesn't count. On d5, a fresh writer added afterwards
as a clean check, it equals finding 3's fix at the cutoff too (2 wrong either way); it helps only below the cutoff.
