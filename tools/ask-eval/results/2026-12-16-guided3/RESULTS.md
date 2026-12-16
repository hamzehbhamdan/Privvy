# guided3 blind run (Dec 16, 11:44-11:57, on the owner's okay)

The one run of the frozen blind set, after his label review (fe8fc37). Code and models as committed: v6 maxent +
contextual head averaged, cutoff 0.75 (fixed on dev), both patches (55bf24d). Apple's model was checked as answering
first (three old afford questions) and answered throughout: version 1 shows 80.6% of supported questions.
Graded on the type and the figures (`right` = figures right, no honesty flag, and the type is the label or a
fair one). Full numbers: `summary.txt`; per question: `guided3a-versions.jsonl`, `guided3b-versions.jsonl`.

| Version | All 384: shown | right of shown (95% range) | wrong | Supported 325: shown | right of shown (range) |
|---|---|---|---|---|---|
| 1 Apple alone | 69.3% | 91.7% (87.8-94.5) | 22 | 80.6% | 93.1% (89.4-95.6) |
| 2 classifier, no cutoff | 78.9% | 95.0% (92.0-97.0) | 15 | 92.3% | 96.0% (93.1-97.7) |
| **3 classifier, cutoff 0.75** | **69.0%** | **97.4% (94.6-98.7)** | **7** | **81.2%** | **97.7% (95.1-99.0)** |
| 4 Apple and classifier agree | 63.5% | 97.1% (94.2-98.6) | 7 | 74.5% | 97.9% (95.3-99.1) |

Classifier's top type right on supported questions: 94.8% (Apple's pick: 80.6%). It said "none" on 47 of 50 outside
questions that reached it (9 more got a fixed reply first).

## Version 3's seven wrong answers

| Question | What happened | Kind of miss |
|---|---|---|
| c1-monthCompare-04 "compare sept w/ aug" | read as August vs July | code: "sept" not read as September |
| c1-upcoming-03 "anything due before christmas" | listed the next 30 days, not through Dec 25 | code: "before christmas" window (his note: "not too bad"; label unchanged) |
| c1-payFrom-03 "if i spend 400 from checking what do i have left" | afford answer, with the right checking figures | type only; figures right |
| c1-outside-17 "how much did i spend on gas last week" | answered with Auto & transport | label "none" is debatable |
| c2-monthRank-03 "rank my months by spending" | highest and lowest month only | his review asks for every month (feature) |
| c2-payFrom-02 "checking after I pay Harbor Rewards" | subtracted the card's balance, not the $1,351.30 due | his review asks for the payment due (feature) |
| c2-budgetOver-04 "where did I overspend my budget last month" | total over plan, not by category | his review asks for each category over (feature) |

The two runway questions, tightened in the review, came out right: the app already divides cash by the 6-month
average. guided3 is now spent: nothing may be tuned on it, and the next measurement needs a new blind set (guided4).
