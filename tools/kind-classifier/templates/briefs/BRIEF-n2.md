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
want something else. This set leans to these, at least 20 each:

- general money knowledge, not the person's own figures ("what's a good savings rate", "how does APR work", "is a
  401k better than an IRA");
- the app or the accounts themselves: link a bank, export, rename, recategorize a purchase, change a setting, turn
  on alerts;
- a time the data can't cover: several years back, before the accounts were linked, decades ahead;
- someone else's money or a comparison with other people (a roommate, "people my age", the average American);
- two different asks in one message, where no single type gives both;
- a figure about one purchase or transaction no type gives (when a refund lands, whether a charge went through,
  which card a purchase was on, a receipt);
- feelings and judgments about money ("am I bad with money", "is that normal").

## Output: `/Users/someone/scratch/templates-brief3/out/n2.tsv`

One line per template: `none<TAB>template` (a real tab character). Write **150 templates**, at least 20 per bullet above, spread over every group of types in `kinds.txt`. Make them sound as natural and close to the supported types
as you can: the same vocabulary, slots and length. Vary wording: short fragments, phone typing, full sentences,
chatty asks.

Slots you may use (exactly like this): `{store}`, `{store2}`, `{category}`, `{category2}`, `{bill}`, `{bill2}`,
`{account}`, `{account2}`, `{month}`, `{month2}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`, `{window}`.
Don't add typos; a tool does.

When done, check every line has exactly one tab and starts with `none`, then reply with only the count and anything
you were unsure about. Don't paste the templates into your reply.
