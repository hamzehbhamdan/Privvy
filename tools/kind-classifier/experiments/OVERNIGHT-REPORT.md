# Typed Ask's type classifier: the overnight run (Dec 15-16)

The aim: get the classifier as good as it can be overnight, scored only on dev sets, with the blind set
(guided3) untouched. This is the morning report. The full record is `OVERNIGHT-LEDGER.md` (every experiment, every ruling and
why). Type definitions that overlap are in `DEFINITIONS.md`.

Nothing was pushed or merged, and nothing was deleted. guided3 was never opened or scored. Everything ran on this Mac
with Apple frameworks only; no packages and no downloads.

## In short

Updated from 03:00 for the owner's later asks: a wider, more varied dev set to tune against, more representative
training data, and whether two classifiers would help.

- **A wider dev set** (built by the coordinating session, `Fixtures/dev-wide/`): seven fresh writers in seven styles
  for tuning (1,148 questions; 951 after dropping near-copies of training questions), and three more for a check set
  scored once at the end (369; 276). Every decision since 03:02 used it.
- **Five more template authors (v6, 21 in all)**, from the styles the owner listed: a bookkeeper's register, English as
  a second language, indirect asks, relative dates and comparisons, and "none" questions that look answerable. The
  classifier now picks the right type on **94.6%** of the wide tuning set's supported questions (93.6% without
  near-copies) and **96.9%** of the check set's (95.9%). Apple's own pick: 80.7%.
- **Two classifiers:** averaging two different models (words and Apple's sentence embedding) is the one form that
  helps, and it's already the setup. A gate before the type, group-then-type, and a classifier check in place of
  Apple's were each tried and add nothing (section below).
- **Version 3 (classifier, cutoff 0.75, no Apple), through the app's path, with both code patches:** 70.0% shown at
  99.5% right on the tuning set, 75.3% shown at 99.3% right on the check set (type level). With today's code: 98.3% and
  97.8%. Version 4 (Apple checks) shows less and is no more accurate on the tuning set: 62.7% at 98.8%.
- **Both code patches matter now.** On the wide set, the second one (the classifier's type stands) is no longer
  optional: at the cutoff, the wrong answers go from 14 to 9 to 4 on tuning and from 6 to 5 to 2 on the check set
  (today's code, the net-worth fix, both). Both are now applied (the owner's word, Dec 16 morning).
- **Likeliest to reach 95%: version 3 with v6 and both patches.** It's at 99.3-99.5% of shown at the type level on
  the new sets. That's type only: the wide sets aren't graded on figures. On round 4's old set, which is graded on
  figures (seen, so information only), it's at 95.9% of 69.5% shown (v5: 97.1% of 65.7%; the ranges overlap), and 5
  of its 6 wrong answers have the right type with a detail code misread ("since January", "since March", "since
  last december", "may" as a month, a yearly total). My guess for guided3: about 95-97%. At the line, not safely
  over it; reading "since X" as the start of a period would be the next gain, and that's code outside the
  classifier.

The rest of this report: the wider dev set and what it showed (next sections), then the earlier record from d1-d5
(from "The dev sets" on), which still stands.

## The wide dev set and what it showed (03:00-05:00)

The coordinating session built the set while this session's turn was busy; its own write-up is
`Fixtures/dev-wide/RESULTS.md`, and I regraded its files and got the same numbers. Ten fresh writers, each given only
the 36 types, the synthetic world's facts and one style:

- **Tuning, w1-w7** (1,148 questions, 140 of them "none"): fragments, texting with typos, long and rambling,
  non-native English, formal, comparisons and relative dates, indirect asks naming stores and bills.
- **Check, c1-c3** (369, 45 "none"): every style mixed, as d4 was. Scored once, after v6 was frozen.
- **Leak check:** a question that matches a training question after normalising, or shares 70% of its word triples
  with one, is a near-copy. 197 tuning and 93 check questions are, mostly short natural asks ("next paycheck"). Every
  number is given with and without them; the ranking doesn't change.

### The earlier finalists, re-scored (the owner asked whether the gains hold)

Raw classifier, all 1,148 tuning questions, and the app's path with both patches. At 0.75: shown / right / wrong.

| Model | Type right | "None" declined | Raw, at 0.75 | App path, both patches, at 0.75 |
|---|---|---|---|---|
| #15 v3 maxent | 91.8% | 82.1% | 77.5 / 96.2 / 34 | 72.9 / 97.4 / 22 |
| #17 avg(15, an earlier head, #10) | 93.3% | 84.3% | 70.3 / 98.0 / 16 | 66.1 / 98.9 / 8 |
| #19 the two must agree | 82.5% | 94.3% | 69.7 / 98.1 / 15 | (no app mode) |
| #27 v4 maxent with placeholders | 92.7% | 81.4% | 79.3 / 96.7 / 30 | 74.6 / 97.8 / 19 |
| #28 avg(27, v3 head) | 94.4% | 88.6% | 71.3 / 98.8 / 10 | 67.6 / 99.2 / 6 |
| v5 pair (frozen at 01:12) | 93.7% | 90.0% | 72.2 / 98.9 / 9 | 68.3 / 99.6 / 3 |
| **v6 pair (frozen at 04:30)** | **94.6%** | **90.0%** | **73.7 / 99.3 / 6** | **70.0 / 99.5 / 4** |

The order from d1-d3 holds on the wider set: averages beat single models, and requiring agreement buys "none" at a
large cost in what's shown. By writer, the v5 pair was weakest on formal (90%), rambling (91%) and fragments (92%).

### Would two classifiers help? (the owner's question)

**Yes, in one form, and it's already the setup: two different models, averaged.** A maxent that reads words (with
placeholders) and a small head on Apple's contextual sentence embedding make different mistakes. Averaged, on held-out
templates they reach 98% right at 70% shown, where the maxent alone needs 0.98 confidence and shows 56%. Every other
way of using two classifiers was tried tonight, scored on the wide tuning set and on held-out templates, and none adds
anything:

| Two-classifier design | Template CV: shown at 98% right | Wide set, raw: shown / right / wrong | Phone cost |
|---|---|---|---|
| **Two models averaged (today's setup)** | **69.6%** | **72.2 / 98.9 / 9** | 554 KB, ~12 ms |
| Both must agree (#19, older models) | | 69.7 / 98.1 / 15 at 0.75 | same |
| A gate first ("can the app answer this?"), then the type | 69.6% (the best gate never fires) | the same; forced: 63.0-67.2 / 98.6-98.8 / 9-11 | +170 KB |
| Group first, then the type within it | 64.9% alone; 71.6% averaged in | 66.9 / 98.8 / 9 alone; 73.5 / 98.8 / 10 averaged in | +1 MB, 18 files |
| A classifier check in place of Apple's | 70.1% | 72.2 / 98.9 / 9 (no change) | +2.1 MB, 36 files |

Why the extra classifiers don't help: they learned from the same templates as the type classifier, so they miss the
same things. The 37-way model's own "none" already acts as a gate once the 0.75 cutoff is applied. Apple's check
helps version 4 only because Apple is independent. Even so, on the wide set version 4 is behind version 3: 62.7%
shown at 98.8% right, against 68.3% at 99.6% (both patches, app path).

### More representative training data: v6

Five fresh template authors, briefed only with the type list and one style each, from the styles the owner listed (not
from any dev question): t12 a bookkeeper's register, t13 English as a second language, t14 indirect asks that still
want the type's figure, t15 relative dates and comparisons, and n4, 150 "none" questions that look answerable (what the
data doesn't record, holdings the app doesn't track, a slice no type gives). v6 is 9,590 templates: 235 per type and
1,130 "none" (12%), balanced as before. One caveat: I wrote n4's brief after seeing the tuning set's "none" misses;
its themes overlap them, so the check set is the clean measure of n4.

| | Tuning (leak-free) | d1-d3 | Template CV (its own fold 1), at 0.75 |
|---|---|---|---|
| v5 pair: type right | 93.7% (92.4%) | 96.9% | 98.1% right, 69.6% shown |
| v6 pair: type right | 94.6% (93.6%) | 97.2% | 98.8% right, 71.3% shown |

The gains are where the new authors aimed: non-native writing 94 -> 96%, formal 90 -> 95%. v6 was frozen at 04:30
(`models/kind-maxent-v6.mlmodel`, `models/kind-head-v6.json`) before the check set was opened. The cutoff stays 0.75:
the rule gives 0.62 on v6's held-out templates, but one fold places it only roughly, and near the 95% line accuracy
matters more than the extra 5 points shown (LEDGER rulings 11-12).

### The check set, scored once

Version 3 at 0.75, type level, app path. Shown / right of shown / wrong; leak-free in brackets.

| Code | v6, tuning | v6, check | v5, tuning | v5, check |
|---|---|---|---|---|
| today's code | 70.0 / 98.3 / 14 | 75.3 / 97.8 / 6 | 68.5 / 98.1 / 15 | 74.0 / 97.4 / 7 |
| net-worth fix | 70.0 / 98.9 / 9 | 75.3 / 98.2 / 5 | 68.5 / 98.7 / 10 | 74.0 / 97.8 / 6 |
| **both patches** | **70.0 / 99.5 / 4** (67.2 / 99.4 / 4) | **75.3 / 99.3 / 2** (72.5 / 99.5 / 1) | 68.3 / 99.6 / 3 (65.2 / 99.5 / 3) | 74.0 / 98.9 / 3 (71.0 / 99.0 / 2) |

Apple's versions, both patches:

| | tuning | check |
|---|---|---|
| Version 1, Apple alone | 70.4 / 91.5 / 69 | 74.8 / 90.2 / 27 |
| Version 4, Apple and v5 agree, Apple checks | 62.7 / 98.8 / 9 | 66.9 / 98.0 / 5 |
| Version 4 with v6 | | 67.8 / 98.0 / 5 |

- **From tuning to check, nothing drops** (99.5 -> 99.3 with both patches; 98.3 -> 97.8 with today's code). The
  check writers mixed every style, which is easier than the tuning set's one-style-each extremes. Raw type right:
  94.6% tuning, 96.9% check.
- **v6 beats v5 on the check set too**, by 1.3 points shown and 1 fewer wrong in every code variant.
- **What's still wrong on the check set with today's code** (6): four are `fitted` moving the classifier's right
  type (afford to payFrom twice, when the question names checking; netWorth to balance; budgetOver "in november" to
  budgetPastMonth), one is the classifier ("so far this month vs all of last month" as spendTotal), and one is a
  "none" ("how much did I spend on gas", where the data only has transport; a debatable label). Both patches fix
  the four.

## The dev sets (earlier tonight)

- **Natural dev** (`Fixtures/dev-natural/`, 615 questions): five fresh writers, each told only the 36 types and one
  style lean, with no templates in sight. d1 phone typing, d2 chatty, d3 everyday words: 369 questions, used for every
  decision. d4 mixes every style and was held back: scored once, after the setup was frozen. Because I then read d4's
  misses, d5 (a new writer, d4's exact brief) was written afterwards as a clean check, frozen before scoring.
- **Template dev**: whole template families held out, so the model never saw that wording. The cutoff is fixed on
  this set, as the design note says.

All of them were written by Claude helpers, like the blind set, so none of them measures real people's typing.

## What was tried

Natural dev d1-d3 unless it says otherwise. "Top-1" is the classifier's own pick, before any code runs. Rows are
condensed; `OVERNIGHT-LEDGER.md` has all 40.

| Strategy | Result | Kept? |
|---|---|---|
| **Data** | | |
| More template authors: 4 → 16 (2,064 → 7,160 templates), each from a brief with one general style lean | maxent 91.7 → 97.2% top-1 | yes, the biggest gain |
| Hard templates for confused neighbours (h1, h2) | +0.9 | yes |
| Close "none" templates (n1-n3) | none-right 76 → 91-98% | yes |
| The app's own bill and account words in the slots | +0.9 | yes |
| Questions per template: 6, 12, 24, 40 | 24 best; 40 adds nothing | 24 |
| Placeholders for store, bill and account names, months, amounts | +0.9 (95.7 → 96.6), and better cutoffs | yes, now `KindPlaceholders` in MoneyCore |
| Placeholders for categories and bill words too | the same | no, simpler without |
| The app's typo fixer before the classifier | the same | no |
| One label for the budget trio (code splits it) | neutral | no |
| One label for the balance types | worse (22 wrong vs 17) | no |
| Class balance | already even (3,616-3,840 per type, "none" 10.5%) | no change |
| Leave one author out | only t5 (everyday words) and n1 (close "none") matter on their own | all kept |
| **Models** (all Apple frameworks) | | |
| Create ML maxent | best single model: 97.2% (v5 data), trains in seconds, 310 KB | yes |
| Create ML BERT | 89.8%, overconfident; adds nothing to an average | no |
| Create ML static-embedding transfer learning | 92.0%, 56 minutes to train; no help averaged | no |
| Create ML dynamic-embedding transfer learning | skipped: the contextual head is the same idea, in minutes | no |
| `NLContextualEmbedding` (mean of token vectors) + softmax head, trained in Swift | 92.6-95.1% alone | yes, averaged |
| `NLEmbedding` sentence embedding + head | 90.7% | no |
| k-nearest neighbours, nearest centroid on the embedding | 81.8%, 63.9% | no |
| Three seeds averaged (bagging) | the same as one | no |
| **Calibration** | | |
| Maxent + contextual head, averaged half and half | top-1 the same; on template dev, 98% right of shown at 70% shown instead of 55% | **yes** |
| Weights 0.4/0.6, 0.6/0.4 | a question either way | 0.5 |
| Cutoff on the top-two margin instead of the top probability | the same | no |
| Shown only when the two models agree | the same as the average with a cutoff | no |
| Apple and the classifier agree (version 4) | 99.6-100% of shown at about 63% shown | reported below |

## The best setup before 03:00 (v5; now superseded by v6, same recipe)

**v5 maxent with placeholders + the contextual head, averaged half and half, cutoff 0.75.** Frozen at 01:12, before d4
was opened (ruling 9). Files: `models/kind-maxent-v5.mlmodel` (310 KB) and `models/kind-head-v5.json` (240 KB); the
recipe and sha256 are in `models/README.md`. The app-side pieces are built and tested: `KindPlaceholders`,
`PlaceholderClassifier` and `AveragedClassifier` in MoneyCore, and `Money/AI/ContextualKindHead.swift`. That file and
`NLKindClassifier.swift` typecheck for iOS 26, but the app doesn't use them yet and no full iOS build was run.

**The cutoff** comes from template dev, by the design note's rule: one fold of the v5 templates held out whole (33,675
questions), both models trained on the rest. The average first reaches 98% right of shown at 0.74; rounded up to
0.75. The maxent alone would need 0.98 for the same 98%, and would show far less. Afterwards, for information, the
other four folds: they reach 98% at 0.64-0.72, and at 0.75 every fold is at 98.1-99.0% right with about 69.5% shown
(pooled 98.4%). So 0.75 holds on every fold, with a little room.

### Coverage against accuracy, type level

Template dev (raw classifier; "none" counts as not shown):

| Cutoff | 0.50 | 0.60 | 0.70 | **0.75** | 0.80 | 0.90 | 0.95 |
|---|---|---|---|---|---|---|---|
| shown | 83.1% | 77.5% | 72.4% | **69.6%** | 66.0% | 55.2% | 44.5% |
| right of shown | 95.5% | 96.9% | 97.7% | **98.1%** | 98.4% | 98.9% | 99.3% |

Natural dev d1-d3, through the app's real path (`TypedAsk` in classifier mode, so small talk, out of scope,
`fitted`, can't-know and the other code steps run). Shown / right of shown / wrong:

| Cutoff | none | 0.50 | 0.60 | **0.75** | 0.90 | 0.95 |
|---|---|---|---|---|---|---|
| today's code | 82.4 / 96.4 / 11 | 79.9 / 97.6 / 7 | 78.6 / 98.6 / 4 | **74.5 / 98.5 / 4** | 64.2 / 98.3 / 4 | 55.6 / 98.5 / 3 |
| with the net-worth fix | 82.4 / 97.7 / 7 | 79.9 / 99.0 / 3 | 78.6 / 100 / 0 | **74.5 / 100 / 0** | 64.2 / 100 / 0 | 55.6 / 100 / 0 |
| with both patches | 82.1 / 98.0 / 6 | 79.9 / 99.0 / 3 | 78.6 / 100 / 0 | **74.5 / 100 / 0** | 64.2 / 100 / 0 | 55.6 / 100 / 0 |

d4, the held-back writer (123 questions), the same path, scored once:

| Cutoff | none | 0.50 | 0.60 | **0.75** | 0.90 | 0.95 |
|---|---|---|---|---|---|---|
| today's code | 80.5 / 92.9 / 7 | 77.2 / 93.7 / 6 | 71.5 / 94.3 / 5 | **66.7 / 93.9 / 5** | 54.5 / 94.0 / 4 | 38.2 / 97.9 / 1 |
| with the net-worth fix | 80.5 / 93.9 / 6 | 77.2 / 94.7 / 5 | 71.5 / 95.5 / 4 | **66.7 / 95.1 / 4** | 54.5 / 95.5 / 3 | 38.2 / 97.9 / 1 |
| with both patches | 80.5 / 97.0 / 3 | 77.2 / 97.9 / 2 | 71.5 / 98.9 / 1 | **66.7 / 98.8 / 1** | 54.5 / 98.5 / 1 | 38.2 / 100 / 0 |

The second patch was noticed in d4's misses, so its d4 row is not a clean check (on d1-d3 it equals the first fix).

d5, the clean check (123 questions, written after d4 was read, frozen before scoring):

| Cutoff | none | 0.50 | 0.60 | **0.75** | 0.90 | 0.95 |
|---|---|---|---|---|---|---|
| today's code | 81.3 / 92.0 / 8 | 78.0 / 92.7 / 7 | 71.5 / 94.3 / 5 | **61.8 / 94.7 / 4** | 50.4 / 95.2 / 3 | 41.5 / 94.1 / 3 |
| with the net-worth fix | 81.3 / 94.0 / 6 | 78.0 / 94.8 / 5 | 71.5 / 96.6 / 3 | **61.8 / 97.4 / 2** | 50.4 / 98.4 / 1 | 41.5 / 98.0 / 1 |
| with both patches | 81.3 / 95.0 / 5 | 78.0 / 95.8 / 4 | 71.5 / 96.6 / 3 | **61.8 / 97.4 / 2** | 50.4 / 98.4 / 1 | 41.5 / 98.0 / 1 |

On d5 every one of the classifier's own misses on a supported question was under 0.75; the 2 wrong left are "none"
questions it was sure of ("how much was just the market and not the money I put in", "which card is better to
keep").

The other versions, type level:

| | d1-d3: shown / right / wrong | d4 | d5 |
|---|---|---|---|
| Version 1, Apple alone | 69.9 / 91.1 / 23 | 68.3 / 89.3 / 9 | 64.2 / 97.5 / 2 |
| Version 4, Apple and the classifier agree | 62.6 / 99.6 / 1 | 60.2 / 97.3 / 2 | 59.3 / 100.0 / 0 |

## Which version looks likeliest to reach 95%

**Version 3 with v6 (classifier, 0.75 cutoff, no Apple), with both patches applied.** Version 4 is the runner-up.

| Type level, app path, at 0.75 | wide tuning | wide check (clean) | d1-d3 (v5) |
|---|---|---|---|
| **Version 3, v6, both patches** | **99.5% of 70.0% shown** | **99.3% of 75.3%** | 100% of 74.5% |
| Version 3, v6, net-worth fix only | 98.9% of 70.0% | 98.2% of 75.3% | 100% of 74.5% |
| Version 3, v6, today's code | 98.3% of 70.0% | 97.8% of 75.3% | 98.5% of 74.5% |
| Version 4, Apple checks, both patches | 98.8% of 62.7% | 98.0% of 67.8% | 99.6% of 62.6% |
| Version 1, Apple alone | 91.5% of 70.4% | 90.2% of 74.8% | 91.1% of 69.9% |

(d1-d3 was run with v5 and the patch noted; d1-d3, d4 and d5 details are in the table below.)

These are type-level numbers: a shown answer counts as right when its type is right. The blind run grades figures.
On round 4's set, graded on figures (seen, information only), version 3 with both patches is at 95.9% of 69.5% shown
with v6 and 97.1% of 65.7% with v5 (ranges 91.3-98.1% and 92.8-98.9%); 5 of v6's 6 wrong there have the right type
and a detail code misread, and 1 is a type ("how far below my best net worth am I now" as netWorth). So my guess for
guided3 is about 95-97%, near the line, not safely over it. Fixing "since X" would help every version.

### On the earlier dev sets (v5, before 03:00)

**Version 3 (classifier with the 0.75 cutoff, no Apple), with `fitted-networth.patch` applied.** Version 4 is the
runner-up.

| | d1-d3, type | d4, type | d5, type (clean) | Round 4's set, figures (seen) |
|---|---|---|---|---|
| Version 3, today's code | 98.5% of 74.5% shown | 93.9% of 66.7% | 94.7% of 61.8% | 95.7% of 65.7% |
| **Version 3, with the net-worth fix** | **100% of 74.5%** | **95.1% of 66.7%** | **97.4% of 61.8%** | **97.1% of 65.7%** |
| Version 4 (agree), today's code | 99.6% of 62.6% | 97.3% of 60.2% | 100% of 59.3% | 95.8% of 56.2% |
| Version 1 (Apple alone) | 91.1% of 69.9% | 89.3% of 68.3% | 97.5% of 64.2% | 91.5% of 67.1% |
| Version 2 (no cutoff), today's code | 96.4% of 82.4% | 92.9% of 80.5% | 92.0% of 81.3% | 88.6% of 87.6% |

Why version 3:

- With the fix, it's at or above 95% on every set, and it shows more than version 4 (62-75% against 56-63%).
- It needs no Apple, so it works on iPhones without Apple Intelligence and doesn't move when Apple updates its model.
- Version 4 is steadier at the type level (97.3-100%), but on the figure-graded set it's no better than version 3
  and shows less. 3 of its 5 wrong supported answers there are details code misread ("since january", "since
  March", "getting around" not read as transport), which Apple's check let through; 1 more is the net-worth move.

What could still sink it on the blind set:

- **Details code misreads.** On round 4's set, with the fix, all 4 of version 3's wrong supported answers had the
  right type and a misread detail: "since March" and "since last december" not read as the start of a period, "may"
  not read as a month ("was aug cheaper then may"), and a yearly figure answered per month. These were known from
  round 4 and are still open. Fixing "since X" before the blind run would help every version, but it's code work
  outside the classifier, so that's the owner's call.
- **d4 and d5 are harder than d1-d3** (95.1% and 97.4% against 100%, with the fix), and show less (62-67%). The
  blind set's writers may be closer to them.
- **"None" questions that sound answerable** are the classifier's own remaining errors above the cutoff: on d5 both
  wrong answers left were of this kind ("how much was just the market, not what I put in"; "which card is better to
  keep").
- **Small numbers.** The figure-graded interval on round 4's set is 92.8-98.9%. guided3 has 324 supported questions,
  so its interval will be narrower, but the result could land on either side of 95%.
- **Apple can fail mid-run.** Once tonight Apple's model was unavailable for a minute, and 120 questions in a row got
  "can't answer". Versions 2 and 3 don't use Apple, but 1 and 4 would be spoiled. The blind command below checks
  Apple first.

My guess, for what it's worth: version 3 with the fix lands at about 95-97% on guided3. That's at the line, not
safely over it.

## Type definitions that should change

From `DEFINITIONS.md`, most useful first:

1. **`fitted` moves the classifier's right types** (findings 3 and 10). Two patches, measured overnight, both applied the next morning:
   - `fitted-networth.patch`: "owe", "debt", "cards", "retirement" and "invest" no longer move `netWorth` or
     `allBalances` to one balance. It changes exactly the 4 d1-d3 questions that were wrong, in every version, and
     nothing else. **I suggest applying it before the blind run.**
   - `classifier-type-stands.patch`: in the classifier modes, the classifier's type stands; `fitted` only moves
     Apple's picks. At the cutoff it equals the first on d1-d3, d5 and round 4's set, but on the wide set (written
     after the patch, so a clean test) it matters: with v6 at 0.75 it takes the wrong answers from 9 to 4 on tuning
     and 5 to 2 on the check set. The moves it stops: afford to payFrom when checking is named, budgetOver with a
     past month to budgetPastMonth, investments and allBalances to balance, topStores to spendOn. Below the cutoff
     it costs a few right answers where code's move was right (the budget trio). **Now applied, with the first.**
   - Both pass the 262 Ask tests (a scratch copy; one PDF fixture test can't find its file there).
2. **`netWorthHigh` is also the lowest** (finding 1): say "highest or lowest" in its description and suggestion.
3. **The budget trio** (finding 2): `budgetLeft`, `budgetCategory` and `budgetPastMonth` differ by what's named, not
   by wording. One label for all three was neutral, so no change is needed for the classifier.
4. **"none" is two things** (finding 4): advice, "why" and actions, which code declines anyway, and "another figure"
   (per visit, a forecast, a percent). Only the second needs the classifier, so grade it on the app path.
5. **Totals that overlap** (findings 5 and 6): a subscriptions total also fits `billsTotal`, and card payments due also
   fit `upcoming`. Accepting both in grading (`kindAlso`) would stop counting right answers as wrong.
6. **Two investment accounts at once** (finding 8): "what's in my IRA and 401k altogether" goes to `balance` today.
   Suggest `investments` when every investment account is named.

## The blind run (needs the owner's okay)

**Both patches are applied** (the owner's word, Dec 16 morning, decided before he read any guided3 question), so the
run's code is on record in the commit that applied them. The patched build gives the same answers, question for
question, as the measured ones on the wide tuning and check sets. Still first: **the owner's label review of guided3**
(about an hour; the list of things worth a look is in the design note). The models are v6 (frozen at 04:30); v5 stays
in `models/` and is superseded.

```
# 0. Build (both patches are already in the code)
tools/ask-eval/build.sh

# 1. Apple is answering: three old questions; each line should show apple=<a type>, not apple=-
tools/ask-eval/.build/ask-eval versions --questions tools/ask-eval/Fixtures/heldout.json \
  --classifier tools/kind-classifier/models/kind-maxent-v6.mlmodel --placeholders \
  --head tools/kind-classifier/models/kind-head-v6.json --cutoff 0.75 --only h-afford-01,h-afford-02,h-afford-03

# 2. The one run: about 15 minutes, all four versions, on this Mac
for f in guided3a guided3b; do
  tools/ask-eval/.build/ask-eval versions --questions tools/ask-eval/Fixtures/$f.json \
    --classifier tools/kind-classifier/models/kind-maxent-v6.mlmodel --placeholders \
    --head tools/kind-classifier/models/kind-head-v6.json --cutoff 0.75 --out $f-versions.jsonl
done
python3 tools/ask-eval/versions_summary.py guided3a-versions.jsonl guided3b-versions.jsonl --cutoffs
```

Afterwards, check that version 1 isn't mostly "can't answer" (that would mean Apple failed during the run, not a
real result). The `--cutoffs` lines are for information only; 0.75 is the cutoff, fixed before the run. The command
was smoke-tested with v6 on three old questions without Apple (it loads both files; afford at 0.85-0.93).
