# Brief: write questions people would type into a money app's Ask box

You are writing part of a labelled practice set. It will be used to check how well an app matches what people type
to the kind of question it can answer.

- Read ONLY these files: this brief, `kinds.txt` and `world-facts.txt` (same folder as this brief).
- Do NOT open, list, grep or search anything else: not any repository, git history, other folders or scratch files,
  and not the web. Don't look for other question sets, templates, code, results or reports, even to check the format.
- Write the questions in your own words. Don't copy or lightly reword the examples in `kinds.txt`.

## The app

A personal finance app on someone's phone. It answers questions about the person's own money from their bank data.
The person's data is in `world-facts.txt`. **Today is 2026-12-10.** Questions should name stores, categories,
accounts, bills and months that exist there, the way a real person would ("Streamflix", "groceries", "my checking",
"the Granite card", "rent").

`kinds.txt` lists the 36 types of question the app answers, with what each gives and one example. The "Sentences"
section of `world-facts.txt` shows what some of them return.

## What to write

1. **Supported questions.** For EACH of the 36 types, write 4 questions that ask for exactly what that type
   gives. Make each one a genuinely different way to ask: different verbs, structure and length (from 2 words to a
   long sentence), questions and commands, direct and indirect, with and without details (periods, stores,
   categories, accounts, bills).
   Your voice: comparisons and dates. Wherever the type allows, use comparisons ("vs", "compared to", "more or less than", "which was higher") and relative dates ("since payday", "the month before last", "this time last year", "over the summer", "so far this month"). Where a type doesn't take a comparison or a date, ask it plainly.
2. **Close but unsupported questions.** Write 20 that sound like they belong but ask for something no type gives:
   advice or a judgment, a forecast beyond this month, a reason why, money the data doesn't have, something done for
   them (move money, cancel a bill), or a figure none of the 36 types gives. Make them sound close to the supported
   ones, not obviously off-topic.

## Labels

Write a JSON array to `/Users/someone/scratch/devwide/out/w6.json`. Each item:

```json
{"id": "w6-spendOn-01", "question": "exactly as the person would type it", "kind": "spendOn", "kindAlso": [], "style": "plain"}
```

- `id`: `w6-<kind>-NN` for supported questions, `w6-outside-NN` for unsupported ones.
- `kind`: the one type from `kinds.txt` whose answer gives what's asked; `"none"` for unsupported ones.
- `kindAlso`: other types whose answer would ALSO fully give what's asked, if any (usually empty).
- `style`: one of plain, rephrase, slang, typo, vague, compare, chatty, short, formal, nonnative, indirect, dates.
- For unsupported ones also add `"note": "OUTSIDE: <why, in a few words>"`.

When done, check the file is valid JSON with 4 questions per type and 20 unsupported. Reply with only the
count per type and anything you were unsure about. Don't paste the questions into your reply.
