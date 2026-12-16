# Brief: write "none" training templates for a question-type classifier

A personal finance app has a typed Ask box. A small classifier reads what the person types and picks which of 36
question types it is, or "none" when no type gives what's asked. You are writing only the "none" side: questions
that sound like they belong but ask for something none of the 36 types gives.

Rules:

- Read ONLY this brief and `kinds.txt` (same folder). Do NOT open, list, grep or search any other file or folder:
  not any repository, git history, question sets, fixtures, templates, results, reports or other scratch folders,
  and not the web.

## What counts as "none"

Read every type in `kinds.txt` first, so you know exactly what each gives. Then write questions a real person
might type that look answerable from the same data, with the same words as a supported type, but aren't: no type
gives exactly that. Lean to these, at least 30 each, spread over every group of types:

- something about a tracked thing that the data doesn't record: how it was used, whether it was worth it, what
  exactly was bought, where or when it happened;
- money or holdings the app doesn't track at all (think of every kind of asset or debt a person might have that a
  bank and card feed wouldn't show);
- a slice or a scope of a supported figure that no type gives, or a comparison no type gives (against other people,
  against a goal the person never set in the app);
- details of one bill or charge beyond its cost and date.

Write them in these five styles, about 30 templates each: long rambling questions with context first and the ask at
the end; polite formal everyday English ("Could you please tell me…"); 1-to-5-word keyword fragments with no verb;
texting with abbreviations and slang ("hw much", "rn", "u"); and dictated speech with no punctuation and filler words
("um so like"). Spread each style over every bullet above.

Don't write advice, "why", "should I" or requests to do something: other code already catches those.

## Output: `/Users/someone/scratch/tpl6/out/n5.tsv`

One line per template: `none<TAB>template` (a real tab character). Write **150 templates**, at least 30 per bullet above, spread over every group of types in `kinds.txt`. Make them sound as natural and close to the supported types
as you can: the same vocabulary, slots and length.

Slots you may use (exactly like this): `{store}`, `{store2}`, `{category}`, `{category2}`, `{bill}`, `{bill2}`,
`{account}`, `{account2}`, `{month}`, `{month2}`, `{amount}`, `{days}`, `{n}`, `{period}`, `{span}`, `{window}`.
Don't add typos; a tool does.

When done, check every line has exactly one tab and starts with `none`, then reply with only the count and anything
you were unsure about. Don't paste the templates into your reply.
