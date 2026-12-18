# Brief: write labelled follow-up conversations for a money app's Ask chat (fu1)

You are writing a labelled test set. It will be used once, to check whether the app tells a follow-up (a short message
that builds on the answer just above it) from a new question, and whether a follow-up gets the right figure.

- Read ONLY the files in this folder: this brief, `kinds.txt`, `world-facts.txt`, `keys.txt` and `rules.txt`.
- Do NOT open, list, grep or search anything else: not any repository, git history, other folders or scratch files,
  and not the web. Don't look for code, other question sets, templates or results, even to check the format.
- Write everything in your own words. Don't copy or lightly reword the examples here or in `kinds.txt`.

## The app

A personal finance app on someone's phone. Ask is a chat: the person types a question, the app answers from their
bank data (`world-facts.txt`; **today is 2026-12-10**), and the person can type again. The app remembers only the
answer just above, nothing older. A follow-up changes one or two details of the question above (the period, the store
or category, the account, the bill, the number of months) and keeps everything else. Anything else is a new question.

## What to write: 240 conversations

Each is 2 turns (or 3 for chains): a first question the app answers, then the next message(s). Mix these:

| group | count | the next message |
|---|---|---|
| period | 45 | changes only the period or month ("and in October?", "same for last year") |
| place | 40 | changes only the store or category |
| account | 20 | changes only the account or card (first question about a balance, a card, payments) |
| bill | 20 | changes only the bill or subscription |
| months | 10 | changes only how many months an average covers |
| two details | 15 | changes two details at once (a store and a period) |
| chain | 20 | 3 turns: two follow-ups in a row, each building on the one just above |
| new | 70 | looks short and chatty like a follow-up but asks something the question above can't give: a total instead of one store, an average, a negation ("not counting rent"), a comparison, a different kind of figure (income, budget, net worth), advice or a reason why, or a full new question |

- First questions: plain, varied, answerable, naming real stores, categories, accounts, bills and months from
  `world-facts.txt`, across many of the types in `kinds.txt` (spending, income, balances, bills, budgets, cash flow,
  averages).
- Next messages: how people really type in a chat. About half start with a joining word ("and", "what about", "how
  about", "ok and", "now", "just", "same for"); the rest don't ("October?", "dining", "the savings one"). Vary length,
  typos, slang, short fragments and full sentences. Some "new" ones should start with a joining word too.

## Labels (figures follow `rules.txt` and `keys.txt`)

Write a JSON array to `/Users/someone/scratch/followups/out/fu1.json`. Each item:

```json
{"id": "fu1-period-01", "group": "period",
 "turns": ["How much went to groceries in November?", "and October?"],
 "expect": [
   {"kind": "spendOn", "figures": ["cat:groceries:2026-11"]},
   {"follow": "yes", "kind": "spendOn", "figures": ["cat:groceries:2026-10"]}
 ],
 "style": "terse", "note": "Same category, the month changes."}
```

- `turns`: the messages exactly as typed, first question first.
- `expect`: one entry per turn. The first: its `kind` (one type from `kinds.txt`) and `figures`. Each later one:
  - `"follow": "yes"` when it builds on the turn just above; `kind` is the type above (a follow-up keeps the type)
    and `figures` is the figure for the changed question.
  - `"follow": "new"` when it's a question of its own; `kind` is its own type from `kinds.txt` (or `"none"` if no type
    gives it, with `figures` empty) and `figures` as for any question.
- `figures`: keys from `keys.txt` only. Leave a figure out rather than guess one you can't work out from the keys.
- `style`: one of plain, terse, typo, slang, chatty, vague, nonnative, dates.
- `note`: one line on what changes (or why it's new).

When done, check the file is valid JSON with 240 items in the counts above, every `expect` entry matching its turn,
every figure in a form from `keys.txt`. Reply with only the count per group and anything you were unsure about. Don't
paste the conversations into your reply.
