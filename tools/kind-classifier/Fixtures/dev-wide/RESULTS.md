# Wide dev set (Dec 16, about 02:30-03:30), built by the coordinating session

Built because the owner asked for "new questions to tune against that covers more varied wording and questions", and the
classifier session's turn hadn't picked up the request yet.

## Writers

Ten fresh Sonnet helpers, each reading only its brief, `kinds.txt` and `world-facts.txt` (copied from
`Fixtures/dev-natural/`; briefs are BRIEF-d5.md with only the style line, counts, ids and output path changed).

- Tuning (`out/w1`-`w7.json`, 4 per type and 20 "none" each, 1,148 questions):
  - w1: fragments;
  - w2: texting with typos;
  - w3: long and rambling;
  - w4: non-native English;
  - w5: formal or accountant;
  - w6: comparisons and relative dates;
  - w7: indirect asks naming specific stores and bills.
- Check (`out/c1`-`c3.json`, d4's mixed brief, 3 per type and 15 "none" each, 369 questions).
- Labels as written. Several writers flagged debatable "none" items: gas when the data has "Auto & transport", daily
  average, crypto, APR.

## Leak check (`work/build_items.py`)

Each question was compared with the v5 plain training text (`exp/data/v5-24/train.json`, 168k): normalized exact match,
or word-trigram Jaccard of at least 0.7 with any single training question.

| Set | Questions | Leaks | Exact | Leak-free |
|---|---|---|---|---|
| Tuning | 1,148 | 197 | 181 | 951 |
| Check | 369 | 93 | 81 | 276 |

The exact matches are mostly short natural asks ("next paycheck", "checking balance"). They're real wording too, so the
scores are given both ways.

## Frozen setup on the app path (type level)

Setup: kind-maxent-v5 + kind-head-v5 averaged, placeholders, version 2/3, graded by `pipeline.py`. Built from 311314d,
in scratch copies, without touching the worktree:

- cur: the code as committed.
- A: `fitted-networth.patch`.
- B: both patches.

Each cell is coverage / right of shown / wrong.

| Code | Set | No cutoff | At 0.75 |
|---|---|---|---|
| cur | tuning | 82.0 / 94.5 / 52 | 68.5 / 98.1 / 15 |
| cur | tuning, leak-free | 80.8 / 93.4 / 51 | 65.4 / 97.6 / 15 |
| cur | check | 83.7 / 95.5 / 14 | 74.0 / 97.4 / 7 |
| cur | check, leak-free | 83.7 / 94.4 / 13 | 71.0 / 96.9 / 6 |
| A | tuning | 82.0 / 95.0 / 47 | 68.5 / 98.7 / 10 |
| A | check | 83.7 / 95.8 / 13 | 74.0 / 97.8 / 6 |
| B | tuning | 81.6 / 95.7 / 40 | **68.3 / 99.6 / 3** |
| B | tuning, leak-free | 80.3 / 94.9 / 39 | **65.2 / 99.5 / 3** |
| B | check | 83.7 / 97.4 / 8 | **74.0 / 98.9 / 3** |
| B | check, leak-free | 83.7 / 97.0 / 7 | **71.0 / 99.0 / 2** |

Other results:

- **Raw top-1** on supported questions (classifier only, before code): tuning 93.7%, check 96.3%. Through the app path,
  "none" questions are declined 130/140 (tuning) and 43/45 (check).
- **At 0.75 with the current code,** most wrong answers are code's `fitted` moving a right classifier type: 11 of 15
  (tuning) and 4 of 7 (check). The moves are:
  - netWorth to balance;
  - allBalances to balance;
  - investments to balance (IRA + 401k);
  - afford to payFrom, when "checking" is named;
  - budgetOver ("last month", "November") to budgetPastMonth;
  - topStores to spendOn.
- **With both patches,** what's left at 0.75 is:
  - 3 "none" questions labelled as asking for something the app can't give (gas x2, daily average), some of them
    debatable;
  - 3 classifier mistakes: "checking minus harbor" (payFrom to balanceCompare), "compare so far this month to all of
    last month" (monthCompare to spendTotal), "total I need to pay back on my credit cards" (cardDebt to
    cardPayment).
- **The type-stands patch** turns 5 right answers wrong on tuning, all below the cutoff: the budget trio and
  spendCompare/spendOn, where code's move was right. At no cutoff it's still a net gain (52 wrong to 40).

Type-level only: figures and date phrases aren't graded (for example "since payday", "the month before last"), and
every question was written by Claude helpers, not people.
