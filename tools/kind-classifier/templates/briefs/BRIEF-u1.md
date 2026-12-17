# Brief u1: supported questions that sound like a check, a yes/no or a judgment

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is (or "none"). This brief describes one author of training templates (written Dec 16, evening,
after a new dev set showed which kinds of question the classifier misses; no dev question is quoted, only the
patterns in general terms). Templates are `kind<TAB>sentence` lines; the slots are those in `templates/README.md`
(`{store}`, `{category}`, `{bill}`, `{account}`, `{month}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`,
`{window}`, with a `2` suffix for a second value). The type list is `kinds.txt` (this folder). No phrase file.

## Style and patterns

Plain, everyday sentences, mostly short, many ending in a question mark or with the verb dropped. Each is a question
that a type answers even though it is phrased as a check:

- recurringOne: "do we still pay for X", "is X still active", "am I still being charged", "what's my X bill usually".
- budgetCategory: "is {category} bad this month", "{category} out of control", "how's {category} looking".
- upcoming: bills or payments "before a date" or "through the end of the month", "how much will I owe in bills before ...".
- investments: "up or down lately", "how are my investments doing since {month}", two named accounts asked together.
- balance: the value of an investment account ("what's the X account value", "X worth right now").
- cardDebt: what is owed on two named cards together.
- cardPayment: a credit card payment schedule, statement balance, due dates.

About 15 templates for each of those 7 types, each a different wording. Plus 60 "none": the same shapes, but a
check or judgment no type answers (is it worth it, should I cancel, why is it high, APR or interest, minimum
payment, credit limit, a forecast for a future month, one transaction's details, doing something for them,
investment advice).
