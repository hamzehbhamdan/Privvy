# Brief u3: close pairs, written to make the difference clear

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). This brief describes one author of training templates (written Dec 16, evening,
after a new dev set showed which kinds of question the classifier misses; no dev question is quoted, only the
patterns in general terms). Templates are `kind<TAB>sentence` lines; the slots are those in `templates/README.md`
(`{store}`, `{category}`, `{bill}`, `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`,
`{window}`, with a `2` suffix for a second value). The type list is `kinds.txt` (this folder). No phrase file.

## Style and patterns

Normal full sentences and short questions, each one leaning on the word that decides its type. 12 templates for each
of these 11 types, grouped as the pairs they are confused with:

- cardDebt (what is owed on cards) and cardPayment (what is due and when; the statement balance is a payment).
- subscriptions (each subscription, with monthly and yearly totals) and billsTotal (bills per month, apart from
  subscriptions; "excluding subscriptions").
- budgetOver (which categories are over budget or over pace), budgetProjection ("if this pace holds, will I be
  over", where the month will end) and budgetLeft (the whole month's budget, left to spend; "am I over budget"
  overall).
- investments ("how are X and Y doing overall", performance, holdings) and balanceCompare ("what's in X and Y", two
  balances and the gap).
- spendOn (one store or category) and spendCompare (two stores or two categories in one question).

Plus 30 "none": the same pairs, but asking for a judgment, a reason, advice, a forecast past this month, or an
action.
