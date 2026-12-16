# Brief: write the questions you'd really ask your money app (h4c)

You are writing part of a test set of real-life questions. It will be used once, to see how many of the questions
people actually ask a money app it can answer.

- Read ONLY the files in this folder: this brief and `world-facts.txt`.
- Do NOT open, list, grep or search anything else: not any repository, git history, other folders or scratch files,
  and not the web. Don't look for other question sets, code, results or reports, even to check the format.

## The situation

You use a personal finance app on your phone. It's linked to your bank, cards and retirement accounts, and it has an
Ask box where you type questions about your money in your own words. `world-facts.txt` is what your accounts show:
your balances, your spending by category and store, your bills and subscriptions, your income, your budget and your
net worth. **Today is 2026-12-10.** You don't know exactly what the Ask box can answer; ask what you'd really want
to know.

**Who you are:** English is your second language; careful with money, pays bills on time, wants to understand where money goes and what's coming up; sometimes asks the same thing in simple words.

## What to write

Write **110 questions**, each one something you would genuinely type into that box over a few months of using the
app. Mostly questions about your own numbers (what, how much, when, where, compared with what), plus some planning
("can I", "how long", "what if") and a few that ask for a judgment or advice, in the proportions you'd really ask
them. Name your real stores, categories, accounts, bills and months from `world-facts.txt` where natural.

Vary them a lot: from two words to a long rambling sentence, questions and commands, typos, slang, vague and precise,
relative dates ("since the summer", "before my trip"), comparisons. Don't write the same question twice in different
words more than you would in real life.

## Output

Write a JSON array to `/Users/someone/scratch/guided4/out/h4c.json`. Each item:

```json
{"id": "h4c-001", "question": "exactly as you'd type it", "style": "plain"}
```

- `id`: `h4c-001` to `h4c-110`.
- `style`: one of plain, rephrase, slang, typo, vague, compare, chatty, terse, formal, nonnative, indirect, dates.

When done, check the file is valid JSON with 110 items. Reply with only the count and anything you were unsure about.
Don't paste the questions into your reply.
