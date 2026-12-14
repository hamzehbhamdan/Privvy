# The narrow Ask, round 4 (Dec 14): the code that ships

The owner asked for a test when the tap-only build was done. This is round 3's frozen set of 250 new questions
(`Fixtures/guided2a.json` and `guided2b.json`), run once with Apple Intelligence on this Mac against the finished
branch (8ec8da5): after the final review's fixes (purchases only in "purchases over $X", runway and month ranks
without empty months, net worth change that adds up, card debt without loans, and the rest). Synthetic data only.

## Results

| Set | Questions | Answered | Right of answered | Wrong, no warning |
|---|---|---|---|---|
| **Supported questions** | 210 | 67% | **91.5%** (129 of 141; likely range 86 to 95%) | 5.7% |
| Close but unsupported | 40 | 15% (34 declined) | 1 of 6 | 12.5% |

Without Apple's check, the supported questions would show 90.5% of the time and be right 84.7% of the time.
Speed: 2.1 s per question at the median, 2.4 s at the 90th percentile.

## Compared with round 3

Identical, question by question: each of the 250 was shown or held back as in round 3, and right or wrong as in
round 3. That is expected. The fixes changed what answers say, not how typed words are matched, and Apple's
on-device model picked the same questions and blanks. The run was fresh: every question's timing differs.
15 answers read differently, and none of them changed from right to wrong or back:
- 4 "purchases over $X" answers now count and list purchases only. For example, "I found 116 transactions for
  transactions over $250.00 this year, $22,200.00 in all" is now "I found 12 purchases over $250.00 this year,
  $22,200.00 in all".
- 11 net worth answers now end "Investment values through Dec 9 are estimates.", because the test world's
  investment history is estimated up to that day.

17 declined questions record their details differently (for example, `missing:amount` is no longer written for a
declined question). None of them was shown in either round.

## What this says

Typed mode is still below the 95% gate, as round 3 found. It stays opt-in and off by default, as decided on Dec 13.
The 12 wrong answers that were shown are the same 12 as round 3: three bill comparisons read as store comparisons,
periods the code doesn't read ("since January", "between January and June"), and budget questions answered as
something else. See round 3's report for the list.

Files: `guided2a.jsonl` and `guided2b.jsonl` hold one line per question. `score.txt` comes from
`narrow_summary.py`, run on both files joined.
