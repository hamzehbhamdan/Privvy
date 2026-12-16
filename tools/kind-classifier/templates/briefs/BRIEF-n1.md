# Brief: write "none" training templates for a question-type classifier

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is, or "none" when no type gives what's asked. You are writing only the "none" side: questions
that sound like they belong but ask for something none of the 36 types gives.

Rules:

- Read ONLY this brief and `kinds.txt` (same folder). Do NOT open, list, grep or search any other file or folder:
  not any repository, git history, question sets, fixtures, templates, results, reports or other scratch folders,
  and not the web.

## What counts as "none"

Read every type in `kinds.txt` first, so you know exactly what each gives. Then write questions close to them that
want something else, for example:

- a different unit or slice of a figure a type gives: per visit, per purchase, per week, per day, by day of the
  week, by time of day, as a percent of income, per person;
- a forecast beyond this month (next month, next year, a named future month), or "when will X be paid off";
- a reason why ("why did…", "what made…");
- advice or a judgment ("should I…", "is that too much", "am I doing well compared to others");
- doing something (cancel, pause, move, transfer, pay, set or change a budget, remind me);
- money the data doesn't have: cash in a wallet, other people's spending, a friend's share, a store the person never
  shopped at, taxes, credit score, interest or fees charged, APR, rewards points, a side business;
- a figure none of the types gives (interest earned on one account, fees, refunds, returns).

## Output: `/Users/someone/scratch/templates-brief2/out/n1.tsv`

One line per template: `none<TAB>template` (a real tab character). Write **150 templates**, at least 15 per bullet
above, spread over every group of types in `kinds.txt`. Make them sound as natural and close to the supported types
as you can: the same vocabulary, slots and length. Vary wording: short fragments, phone typing, full sentences,
chatty asks.

Slots you may use (exactly like this): `{store}`, `{store2}`, `{category}`, `{category2}`, `{bill}`, `{bill2}`,
`{account}`, `{account2}`, `{month}`, `{month2}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`, `{window}`.
Don't add typos; a tool does.

When done, check every line has exactly one tab and starts with `none`, then reply with only the count and anything
you were unsure about. Don't paste the templates into your reply.
