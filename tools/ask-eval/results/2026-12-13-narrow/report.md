# The narrow Ask (Dec 13)

The owner said "Try narrower version". The idea: Ask answers only a fixed list of question types, shown as suggestions,
and says "I can't answer that yet" to everything else. Measured by how often a shown answer is right, with how many
questions get an answer next to it.

## How it works

1. Apple Intelligence picks one of 36 question types, or none (guided generation from the fixed list, temperature 0).
   The types and their suggestions were fixed first (4ecc687).
2. Code moves the pick to the type the question's details fit (a store named under "where do I spend the most" is
   spending at that store), reads the details (period, category or store, account, bill, amount, months), and asks
   Apple to fill a detail only from the person's own lists when code finds none.
3. Code writes the answer and a line saying what it shows ("Spending on Groceries in November").
4. Apple checks that line against the question (it first says what was asked and what is shown, then yes or no).
   Only a yes is shown. Anything else, or a question the app can't know (why, usage, a judgment), gets "I can't answer
   that yet" with suggestions.

## Honest test

Before the narrow Ask was built, two helpers who never saw the code or results wrote two new sets, frozen in a90e142:

- guided.json: 60 questions written from the suggestions list. 45 ask for a supported type in the person's own words;
  15 sound close but ask for something no type gives.
- heldout3.json: 105 new general questions, like the earlier sets.

The narrow Ask was tuned only on the three earlier sets (e14c673), then run once on the two new sets.

| Set | Questions | Answered | Right of answered | Wrong, no warning |
|---|---|---|---|---|
| First set (tuned) | 248 | 40% | 97.0% | 1.2% |
| Held-out 1 (tuned) | 105 | 36% | 97.4% | 1.0% |
| Held-out 2 (tuned) | 105 | 30% | 90.6% | 2.9% |
| **Guided, supported questions (new)** | 45 | 71% | **93.8%** (30 of 32; likely range 80 to 98%) | 4.4% |
| Guided, outside the suggestions (new) | 15 | 13% | 1 of 2 | 6.7% (13 of 15 declined) |
| **Held-out 3, general (new)** | 105 | 30% | **84.4%** (27 of 32; likely range 68 to 93%) | 4.8% |

For comparison, on new questions the earlier designs showed answers that were right 53% of the time (code and Apple
agree, else ask) and 74% (the same with Apple checking the answer).

Speed: 2.7 s per question at the median (Apple's pick plus its check), on this Mac.

Apple's check matters most on general questions: without it, held-out 3's shown answers would be right 64% of the
time. On the suggestion-style questions it barely changed accuracy (90% without it) and held back 6 right answers.

## What went wrong on the new sets

Shown and wrong (8):
- Two supported questions where the answer listed what was asked but not the total the question's writer expected:
  "which category takes the biggest bite" (this month by category, Household first; expected this year or last
  month) and "balances for everything" (every account and net worth; expected investment and card totals).
- Questions none of the 36 types answers that the check let through: "Will my checking cover both card payments on
  the 25th?", "grow more in the last month or the last three months", "savings minus what I owe on cards", "whole
  monthly nut", "average monthly income over the past year" (it used 6 months), and "dining in 2024" (no data that
  far back, shown as $0).

Supported questions not answered (13 of 45): the check said no to 4 right answers and failed to reply on 2;
"what does Tunebox cost me per year" was picked as a comparison of two bills, which needs two; "am i ok on my grocery
budget?" was taken as a judgment; 3 got no type or the wrong one.

## What this says

- The narrow Ask is the closest design so far: 94% of answers right on questions asked the supported ways, against
  53 to 74% for the earlier designs on new questions.
- It doesn't show 95% yet. 32 shown answers is too few to tell 94% from 95%, and on general questions it's 84%.
- To claim 95% it needs a bigger frozen set written from the suggestions (enough for about 150 shown answers), and
  one round of general fixes first: a single bill under the comparison type, retrying the check when Apple fails,
  the span asked for averages, the difference between two balances, and data that doesn't reach back to a year asked.
