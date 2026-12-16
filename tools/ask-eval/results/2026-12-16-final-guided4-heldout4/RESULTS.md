# Final run: guided4 and heldout4 (Dec 16, 16:28-16:59, on the owner's okay)

The one run of both sealed sets, after his label review (labels final at e2c0b49), on the combined branch
(claude/ask-final-run at 672a8ce: A's answer features and B's v7 classifier, cutoff 0.80). Apple's model answered
throughout. Graded on the type and the figures (`right` = figures right, no honesty flag, and the type is the label
or a fair one). Full numbers: `summary.txt` (both), `summary-guided4.txt`, `summary-heldout4.txt`; per question:
`*-versions.jsonl`. Median time per question, all four versions together: 2.1 s.

- **guided4** (630): written by Claude helpers who were given the 36 types, 5 per type in three styles plus 90 close-but-unsupported.
- **heldout4** (330): general questions from three Claude helpers, each playing a person, who never saw the type list; 104 are unsupported.

| Version | guided4 all 630: shown | right of shown (95% range) | wrong | heldout4 all 330: shown | right of shown (range) | wrong |
|---|---|---|---|---|---|---|
| 1 Apple alone | 64.4% | 89.4% (86.0-92.0) | 43 | 49.4% | 81.0% (74.3-86.3) | 31 |
| 2 classifier, no cutoff | 79.7% | 93.4% (90.9-95.3) | 33 | 62.7% | 76.3% (70.1-81.6) | 49 |
| **3 classifier, cutoff 0.80** | **72.4%** | **95.8% (93.6-97.3)** | **19** | **49.1%** | **82.7% (76.2-87.8)** | **28** |
| 4 Apple and classifier agree | 56.8% | 97.2% (94.9-98.5) | 10 | 41.8% | 89.1% (82.8-93.3) | 15 |

Supported questions only:

| Version | guided4 540: shown | right of shown | heldout4 226: shown | right of shown | both 766: shown | right of shown |
|---|---|---|---|---|---|---|
| 1 Apple alone | 74.4% | 90.3% | 66.4% | 88.0% | 72.1% | 89.7% |
| 2 classifier, no cutoff | 92.2% | 94.2% | 80.1% | 87.3% | 88.6% | 92.3% |
| **3 classifier, cutoff 0.80** | **84.1%** | **96.3%** | **64.6%** | **91.8%** | **78.3%** | **95.2%** |
| 4 agree | 66.3% | 97.2% | 58.4% | 93.2% | 64.0% | 96.1% |

All 960 together, version 3: shown 64.4%, right of shown 92.4% (90.0-94.2), 47 wrong.

Classifier's top type right on supported questions: guided4 94.4%, heldout4 78.3% (Apple's pick: 77.2%, 60.6%). It
said "none" on 93.7% of guided4's unsupported questions that reached it, and 73.1% of heldout4's.

## Against the goal (95%+ right of what's shown, 80-85% coverage)

- **guided4** meets it: 95.8% right of shown, 84.1% of supported questions shown.
- **heldout4** doesn't: 82.7% right of shown (91.8% on supported ones), 64.6% of supported shown. Askers who don't know
  the types ask more things the app can't do, in words close to ones it can, and name details in more ways.

## Version 3's wrong answers

**guided4 (19).** 12 are details read wrong, mostly periods and windows code's words don't cover: "this yr",
"past yr", "per year", "past thirty days", "last 30 days" (net worth high/low read as the year), "ten days", "four
months", "how many days" (runway in months). 7 are the wrong type: income average as spending average, cash flow as
spending average, budget over as projection, bills total as all balances, all balances as compare, compare as
balance, and one unsupported question answered as upcoming.

**heldout4 (28).**
- 16 are unsupported questions answered by a type that's close but not what was asked: "how long until I have 40k in
  savings" (runway), "Do I really need both Streamflix and TuneBox?" (bill compare), "show all transactions at
  Greenleaf Market" and "What is Parcel Hub, I see many charges" (purchase count), "Will I be okay till next
  paycheck?" (next paycheck), "Which category grew the most in the last 3 months?" (by category), "If I put $500 more
  every month in my 401k, what happens?" (afford), "Which restaurants do I go to the most?" (top stores by spending).
- 8 are details read wrong: "over the last year" read as 2025, "rent over the past twelve months" as the Household
  category, "this December vs last December" as December and November, "elec bill avg" as all spending, "bills for
  next month" as the next 30 days, "Fieldstone vs Greenleaf" with groceries added as a third, "Northwind Outfitters
  in total" as this month and this year, an average grocery bill over the wrong months.
- 4 are the wrong type for a supported question: credit card balance as a plain balance (figures right), "food" as
  one category instead of groceries and dining compared, "each of the last 3 months" as one 90-day total, "this
  December vs last December" as this month alone.

In nearly every one, the app's own restatement of the question ("How much did I spend on Household over the last 12
months?") visibly differs from what was asked. That's the case for a check of the restatement against the question,
which the next round tests (`tools/ask-eval/strategies/PLAN.md`).

guided4 and heldout4 are now spent: nothing may be tuned on them.
