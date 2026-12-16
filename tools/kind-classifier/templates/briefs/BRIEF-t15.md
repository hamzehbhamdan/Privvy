# Brief: write training templates for a question-type classifier

A personal finance app has a typed Ask box. A small classifier will read what the person types and pick which of 36
question types it is (or "none"). You are writing the sentence templates its training questions are made from. A
tool fills the slots with real names and adds typos, so you only write the wording.

Rules:

- Read ONLY this brief and `kinds.txt` (same folder). Do NOT open, list, grep or search any other file or folder:
  not any repository, git history, question sets, fixtures, results, reports or other scratch folders, and not the
  web.
- Don't copy or lightly reword the examples in `kinds.txt`. Write from each type's description.

## Output 1: templates, `/Users/someone/scratch/templates-brief5/out/t15.tsv`

One line per template: `kind<TAB>template` (a real tab character). `kind` is a type id from `kinds.txt`, or `none`.

- **Per type: 15 templates**, each a genuinely different way to ask: different verbs and structure, questions
  and commands, terse and long, direct and indirect ("am I ok on…", "remind me…"), with and without details. Don't
  make two that differ by one word.
- For each type, at least 2 templates should make clear how it differs from its nearest neighbours in the list.
  Find the neighbours yourself (for example, types that both compare two things, or both look at one month).
- **none: 30 templates** that sound like they belong but ask for something no type gives: advice or a judgment,
  a forecast beyond this month, a reason why, something done for them (move money, cancel), money the app can't
  know, or a figure none of the types gives.
- Lean toward time and comparison wording: relative dates ("since payday", "the month before last", "this time last year", "over the past few weeks", "so far", "to date", "year to date", "the last stretch"), and comparisons ("vs", "compared with", "against", "more or less than", "which one", "how does X stack up"). Only where the type allows it: a type that looks at one period shouldn't get two. Write extra `period`, `span` and `window` phrases in this style.
- Don't add typos; the tool does.

Slots (write them exactly like this; a `2` gives a second, different value of the same slot):

| Slot | Filled with |
|---|---|
| `{store}`, `{store2}` | a shop or merchant name (a supermarket, a coffee shop, a delivery app, the landlord) |
| `{category}`, `{category2}` | a spending category word (groceries, dining, restaurants, shopping, rides, health…) |
| `{bill}`, `{bill2}` | a recurring bill or subscription name (a streaming service, the phone company, the electric company) |
| `{account}`, `{account2}` | an account name or kind (Everyday Checking, savings, a credit card's name, the 401k) |
| `{month}`, `{month2}` | a month name or short form (march, nov) |
| `{amount}` | an amount like `$300` or `300` |
| `{days}` | a number of days (7, 14, 30) |
| `{n}` | a small number (2 to 12) |
| `{period}` | a time phrase from the phrases files ("last month", "this year", "in {month}") |
| `{span}` | a net worth time span ("this year", "the past 6 months") |
| `{window}` | an upcoming window ("the next 2 weeks", "before the end of the month") |

## Output 2: phrases, `/Users/someone/scratch/templates-brief5/out/phrases-t15.tsv`

One line per phrase: `slot<TAB>phrase`. Write at least 20 `period`, 10 `span`, 10 `window`, 12 `prefix` (openers
people type first: "hey", "quick question,") and 8 `suffix` (things typed after: "thanks", "pls"). A phrase may
use only `{month}`, `{month2}`, `{days}` or `{n}` inside it ("since {month}", "the last {days} days",
"between {month} and {month2}"). Use many ways people say time: names, relative words, "so far", abbreviations.

When done, check every line has exactly one tab and a known kind or slot, then reply with only the count per type
and anything you were unsure about. Don't paste the templates into your reply.
