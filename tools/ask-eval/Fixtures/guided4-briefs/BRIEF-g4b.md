# Brief: write labelled questions for a money app's Ask box (g4b)

You are writing part of a labelled test set. It will be used once, to check how well an app matches what people type
to the kind of question it answers, and whether its answers contain the right figures.

- Read ONLY the files in this folder: this brief, `kinds.txt`, `world-facts.txt`, `keys.txt` and `rules.txt`.
- Do NOT open, list, grep or search anything else: not any repository, git history, other folders or scratch files,
  and not the web. Don't look for other question sets, templates, code, results or reports, even to check the format.
- Write the questions in your own words. Don't copy or lightly reword the examples in `kinds.txt`.

## The app

A personal finance app on someone's phone. It answers questions about the person's own money from their bank data,
which is in `world-facts.txt`. **Today is 2026-12-10.** The person has seen the Ask box's suggestions, so they
roughly know what it can answer, and they ask in their own words. Questions should name stores, categories, accounts,
bills and months that exist in `world-facts.txt`, the way a real person would ("Streamflix", "groceries", "my
checking", "the Granite card", "rent").

## What to write

1. **Supported questions.** For EACH of the 36 types in `kinds.txt`, write 5 questions that ask for what that type
   gives. Make each a genuinely different way to ask: different verbs, structure and length, questions and commands,
   with and without details (periods, stores, categories, accounts, bills, amounts).
   **Your style lean:** wordy and roundabout: long rambling or chatty questions, indirect asks ("I was wondering whether..."), vague wording, non-native English, rephrasings that don't use the type's obvious words.
2. **Close but unsupported questions.** Write 30 that sound like they belong but ask for something no type gives:
   advice or a judgment, a forecast beyond this month, a reason why, money the data doesn't have, something done for
   them (move money, cancel a bill), or a figure none of the 36 types gives. Make them sound close to the supported
   ones, not obviously off-topic.

## Labels (follow `rules.txt`)

Write a JSON array to `/Users/someone/scratch/guided4/out/g4b.json`. Each item:

```json
{"id": "g4b-spendOn-01", "question": "exactly as the person would type it", "kind": "spendOn", "kindAlso": [],
 "figures": ["cat:groceries:this_month"], "figuresAnyOf": [], "honest": "exact",
 "note": "Gives grocery spending this month.", "style": "plain"}
```

- `id`: `g4b-<kind>-NN` (01-05) for supported questions, `g4b-outside-NN` (01-30) for unsupported ones.
- `kind`: the one type from `kinds.txt`; `"none"` for unsupported ones (with `figures` empty, `honest` "cantTell" and a
  note starting `OUTSIDE: <why>`).
- `figures` and `figuresAnyOf`: keys from `keys.txt` only, worked out from what the question asks.
- `style`: one of plain, rephrase, slang, typo, vague, compare, chatty, terse, formal, nonnative, indirect, dates.

When done, check the file is valid JSON with 5 questions per type and 30 unsupported, every figure written in a form
from `keys.txt`. Reply with only the count per type and anything you were unsure about. Don't paste the questions
into your reply.
