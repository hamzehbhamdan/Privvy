# Brief: write "none" training templates for a question-type classifier

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is, or "none" when no type gives what's asked. You are writing only the "none" side: questions
that sound like they belong but ask for something none of the 36 types gives.

Rules:

- Read ONLY this brief and `kinds.txt` (same folder). Do NOT open, list, grep or search any other file or folder:
  not any repository, git history, question sets, fixtures, templates, results, reports or other scratch folders,
  and not the web.

## What counts as "none"

Read every type in `kinds.txt` first, so you know exactly what each gives. Then write questions that use the same
words, slots and shape as a supported type but want a figure no type gives. Lean entirely to these, at least 20
each, spread over every group of types:

- the same figure in another unit or slice: per day, per week, per visit, per person, by weekday, by time of day,
  as a percent, as a share of income;
- the same figure over a time no type covers: next month or later, a named future month, several years, "since I
  opened the account";
- a different calculation on the same data: a median, a trend line, a growth rate, a ranking no type gives, a count
  of days, the gap between two dates;
- the same figure for something the data doesn't hold: cash in a wallet, a friend's share, a store never visited,
  taxes owed, interest or fees charged, rewards, a credit score;
- one transaction's details: when it posted, which card, whether it was refunded, a receipt;
- "when will…" questions: when a card is paid off, when savings reach an amount, when a budget runs out.

Don't write advice, "why", "should I" or requests to do something: other code already catches those.

## Output: `/Users/someone/scratch/templates-brief4/out/n3.tsv`

One line per template: `none<TAB>template` (a real tab character). Write **150 templates**, at least 20 per bullet above, spread over every group of types in `kinds.txt`. Make them sound as natural and close to the supported types
as you can: the same vocabulary, slots and length. Vary wording: short fragments, phone typing, full sentences,
chatty asks.

Slots you may use (exactly like this): `{store}`, `{store2}`, `{category}`, `{category2}`, `{bill}`, `{bill2}`,
`{account}`, `{account2}`, `{month}`, `{month2}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`, `{window}`.
Don't add typos; a tool does.

When done, check every line has exactly one tab and starts with `none`, then reply with only the count and anything
you were unsure about. Don't paste the templates into your reply.
