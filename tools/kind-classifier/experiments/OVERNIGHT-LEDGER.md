# Overnight classifier experiments (Dec 15 to 16)

The aim: make the classifier as good as it can get overnight, trying many strategies. Rules: tune only on dev sets
(never guided3 or any seen set); Apple frameworks only, no downloads; no guided3 run until the results are reviewed.

## Dev sets

- **dev-natural (tuning):** `tools/kind-classifier/Fixtures/dev-natural/d1.json`, `d2.json`, `d3.json`, 369 questions (3 per
  type and 15 "none" from each writer). Three fresh Claude helpers (d1 phone typing, d2 full chatty sentences, d3
  everyday words), told to read only their brief, `kinds.txt` and `world-facts.txt`. Not the blind-set writers; never
  shown the blind set, older sets, round 4's misses or any template. Labels taken as written.
  sha256: d1 5a8d91c8…, d2 080c8d5b…, d3 fe3a9907…. Items for the tools: `dev-natural.items.json`.
- **dev-natural-check (held back):** writer d4 (`d4.json`, sha256 555e7437…), same brief, all styles mixed, 123
  questions. Scored only once, at the end, on the finalists, so the choice isn't tuned to it.
- **Template dev:** templates held out whole (`kind-classifier cv`, five folds, or one 20% split for slow models).

Metrics (`analyze.py`): top1 = right type on supported questions; none-right = "none" questions the model calls
none; ros@0 = right of shown with no cutoff; cov@95 / cov@98 = most coverage any cutoff gives while right of shown
stays at or above 95% / 98% (in-sample, for comparing only). Coverage counts all questions, "none" ones included.
369 questions: one question is 0.27 points, so gaps under about 2 points are noise.

## Rulings

1. **dev-natural is split by writer**: d1 to d3 tune, d4 checks once at the end. A check set nobody tuned on keeps the
   final numbers honest without spending guided3.
2. **Dev sets live under `tools/kind-classifier/Fixtures/`.** The repo ignores every `*.json` outside `Fixtures/` to
   keep real financial data out; these are synthetic, so they go where that rule already allows them rather than
   loosening it.
3. **Hard templates come from fresh helpers** (h1, h2) who read only a brief naming the neighbour groups (from the
   type descriptions and template-dev confusions, never dev-natural's). 328 each: 8 per type, 40 "none".
4. **The generator fills bill and account slots with the app's own words too** (`richPools`): the kinds of bill
   `QuestionWords.streamsNamed` reads (rent, phone, internet, wifi, electric, power, gym, water, insurance) and account
   short names ("granite", "the granite card", "checking", "retirement"). dev-natural's misses showed people say
   "rent" and "the Harbor card", and the pools only had full names. `--plain-pools` turns it off.
5. **24 fills per template** from here on: better than 6 or 12 on both dev sets, and 40 adds nothing.
6. **Placeholders (`Delex`) are built only from what the app can read at run time**: the synthetic world's store,
   bill and account names, the app's category and bill words, months and amounts. Words that say which type it is
   ("bills", "subscriptions", "rent", "salary") stay words. Shipping it means the same step in the app before the
   classifier (MoneyCore already finds these things; see `QuestionWords`).
7. **New authors' leans come from general styles**, never from dev-natural's misses: shorthand (t8), requests (t9),
   formal phrasing (t10), and none for general knowledge, the app itself, other people, two asks in one (n2).
8. **v5 is the final data** (00:12): no worse than v4 on natural dev, and broader (16 authors). Template dev dips
   0.5 because n3's close "none" templates are harder to hold out, not because the model got worse.
9. **The final setup, frozen at 01:12 before d4 was opened**: the v5 maxent with placeholders (#35) and the contextual
   head on all of v5 (#39), averaged half and half, cutoff 0.75 (from template dev, row 38). The v4 head (#36) does as
   well on natural dev, a question either way; the v5 head was picked because the cutoff was measured with a head
   trained the v5 way. Files: `models/kind-maxent-v5.mlmodel`, `models/kind-head-v5.json`.

10. **The wide dev set replaces d1-d3 for decisions** (03:02). The owner asked for more varied questions to tune
    against; the coordinating session built it (`Fixtures/dev-wide/`, w1-w7 tune, 951 leak-free of 1,148; c1-c3
    check, 276 of 369, scored once at the end). Decisions use the leak-free tuning items; full-set numbers are given
    too. The Dec 16 01:12 setup stays the baseline every new design is compared against.
11. **v6 replaces v5 as the candidate** (04:30, frozen before the check set c1-c3 was opened): the average of the v6
    maxent and the v6 head, the same recipe on 21 authors. On the wide tuning set it is level or better everywhere
    (raw top-1 94.6 against 93.7, leak-free 93.6 against 92.4; app path at 0.75, 70.0% shown against 68.5% at the
    same accuracy for each code variant), and on d1-d3 too (97.2 against 96.9). Files: `models/kind-maxent-v6.mlmodel`,
    `models/kind-head-v6.json`. v5 stays in `models/`.
12. **The cutoff stays 0.75 for v6.** The design note's rule on v6's fold 1 gives 0.62 (98.0% right at 77.9% shown);
    at 0.75 it's 98.8% at 71.3%. One fold places the crossing only roughly (v5's five folds ranged 0.64-0.74). Near
    the 95% line, accuracy matters more than the 5-6 points of coverage, and keeping 0.75 keeps the blind run's
    cutoff the one decided before tonight's later work. The blind run's `--cutoffs` lines will show 0.62 too.

## Experiments

| # | Time | Data | Model | template dev top1 | natural top1 | none-right | ros@0 | cov@95 | cov@98 | Notes |
|---|---|---|---|---|---|---|---|---|---|---|
| 0a | 22:40 | t1-t4 all, per 12 | BERT (Create ML) | 89.8 (one split) | 89.8 | 73 | 87.7 | 77.5 | 57.5 | committed 23b7daf |
| 0b | 22:40 | t1-t4 all, per 12 | maxent | 87.0 (5-fold) | 91.7 | 76 | 88.9 | 79.4 | 72.4 | committed; at 0.95: 55.0% shown, 100% right |
| 0c | 22:40 | | 0a and 0b must agree | | 85.8 | 89 | 96.5 | 78.0 | 71.5 | 78% shown at 96.5% |
| 1 | ~22:25 | t1-t4 all, per 12 | contextual embedding + softmax head | | 91.7 | 71 | 89.2 | 73.4 | 57.2 | embedding 24k questions: 4 min |
| 2 | ~22:30 | + h1 h2 (2,720 templates), per 12 | maxent | 88.3 (5-fold) | 92.6 | 76 | 90.4 | 82.1 | 68.8 | hard templates: small gain |
| 3 | ~22:35 | same + richPools | maxent | 87.9 | 93.5 | 73 | 91.0 | 83.5 | 68.8 | the app's bill and account words |
| 4 | ~22:38 | same, per 6 | maxent | 87.0 | 92.0 | 76 | 89.5 | 79.1 | 66.7 | |
| 5 | ~22:38 | same, per 24 | maxent | 88.8 | **95.1** | 78 | 92.8 | 84.0 | 69.6 | at 0.95: 65.0% shown, 98.8% right |
| 6 | ~22:39 | same, per 40 | maxent | 88.8 | 95.4 | 76 | 93.1 | 83.5 | 65.6 | no better than 24 |
| 7 | ~22:42 | | avg(5, 1) | | 95.4 | 78 | 92.8 | 86.2 | 78.9 | averaging improves the cutoff |
| 8 | ~22:42 | | avg(5, 0a BERT, 1) | | 93.8 | 78 | 91.0 | 86.7 | 81.3 | |
| 9 | ~22:42 | | 5 and 0a agree | | 87.3 | 89 | 97.6 | 78.6 | 77.8 | 78.6% shown at 97.6% with no cutoff |
| 10 | ~22:33 | hard + richPools, per 24 | contextual + softmax head | | 93.2 | 76 | 91.0 | 79.9 | 65.9 | below maxent on the same data |
| 11 | ~22:33 | same | contextual + k-NN (k 15) | | 81.8 | 60 | 77.5 | 60.7 | 48.2 | dropped |
| 12 | ~22:33 | same | contextual + nearest centroid | | 63.9 | 9 | 58.0 | 2.4 | 2.4 | dropped |
| 13 | ~22:28 | + t6 t7 (3,860 templates) | maxent | 91.7 | 93.8 | 76 | 91.0 | 83.5 | 75.9 | |
| 14 | ~22:28 | + t6 t7 + n1 | maxent | 90.5 | 92.9 | **91** | 93.5 | 85.1 | 79.1 | n1 lifts none-right a lot |
| 15 | ~22:31 | v3: t1-t7, h1 h2, n1 (4,580), per 24 | maxent | 89.8 | **95.7** | 89 | 94.2 | 86.7 | 81.3 | at 0.80: 78.3% shown, 99.3% right |
| 16 | ~22:31 | v3 without n1 | maxent | 91.6 | 96.0 | 78 | 93.4 | 84.3 | 78.6 | |
| 17 | ~22:32 | | avg(15, 10) | | 96.6 | 87 | 95.1 | **89.2** | **84.3** | |
| 18 | ~22:32 | | avg(15, 0a BERT) | | 95.7 | 78 | 93.1 | 86.7 | 79.1 | BERT adds nothing |
| 19 | ~22:32 | | 15 and 10 agree | | 90.7 | 100 | 98.7 | 80.8 | 80.8 | |
| 20 | 22:44 | v3, placeholders for names (`--delex names`) | maxent | 90.2 | **96.6** | 91 | 95.7 | 88.6 | 81.3 | at 0.85: 76.4% shown, 99.6% right |
| 21 | 22:44 | v3, `--delex all` (also categories, bill and account words) | maxent | 90.3 | 96.3 | 89 | 94.8 | 88.9 | 83.5 | |
| 22 | 22:46 | | avg(15, 20, 21) | | 96.3 | 91 | 95.4 | 88.6 | 82.1 | three maxents agree too much to help |
| 23 | 22:46 | | avg(20, 10) | | **97.5** | 89 | 96.0 | 89.2 | 84.8 | |
| 24 | 22:46 | | avg(20, 21, 10) | | 96.6 | 91 | 95.4 | 88.9 | **85.4** | |
| 25 | 22:52 | v3 | contextual + softmax head | | 93.5 | 89 | 94.1 | 84.6 | 75.6 | 20 min (embedding 107k under memory pressure) |
| 26 | 22:53 | | avg(20, 25) | | 96.6 | 91 | 96.3 | 88.1 | **85.9** | |
| 27 | 23:05 | v4: + t8 t9 t10 n2 (6,440 templates), `--delex names` | maxent | **91.5** | **97.2** | 91 | 96.0 | **88.9** | **86.4** | best single model; at 0.80: 81.8% shown, 99.0% right |
| 28 | 23:10 | | avg(27, 25) | | 96.9 | 93 | 96.3 | 88.3 | 86.4 | |
| 29 | 22:52 | v3 | sentence embedding (`NLEmbedding.sentenceEmbedding`) + softmax head | | 90.7 | 80 | 89.4 | 78.3 | 66.9 | below the contextual head |
| 30 | 23:57 | v3 | Create ML transfer learning, static embedding | | 92.0 | 89 | 92.3 | 84.3 | 63.7 | 56 min to train; avg with #27: 95.1%, no help. Dropped |
| 31 | 23:57 | v3 | Create ML transfer learning, dynamic embedding | | | | | | | skipped: the contextual head is the same idea, in minutes |
| 32 | 23:40 | v4, `--delex all` | maxent | | 97.2 | 91 | 96.0 | 88.9 | 85.6 | same as names only; kept names |
| 33 | 23:25 | v4 dxnames, seeds 2 and 3 | maxent | | 97.2 / 97.5 | 89 / 91 | | | 85.6 / 86.4 | one question apart |
| 34 | 23:58 | v4 dxnames leaving one author out | maxent | | see below | | | | | only t5 (everyday words) matters alone |
| 35 | 00:12 | v5: + t11 (no money terms) + n3 (none: another figure) (7,160 templates), `--delex names` | maxent | 91.0 | 97.2 | 91 | **96.6** | 88.3 | 86.2 | flat: natural dev has saturated; kept for breadth |
| 36 | 00:21 | v4 plain (151k) | contextual + softmax head | | 95.1 | 87 | 94.8 | 87.8 | 78.3 | 22 min; better than the v3 head (#25: 93.5) |
| 37 | 00:24 | | avg(35, 36) | | 97.2 | 93 | 96.9 | 88.1 | **87.0** | weights 0.4/0.6 and 0.6/0.4 are a question either way; kept 0.5 |
| 38 | 00:45 | v5, fold 1 of 5 held out whole (33,675 template-dev questions) | contextual head / maxent (placeholders) / their average | **88.0 / 91.8 / 93.8** | | 77 / 80 / 83 | 87.6 / 90.9 / 92.8 | 71.0 / 81.1 / 84.6 | 50.2 / 59.3 / **70.3** | the same questions and ids for all three |
| 39 | 01:09 | v5 plain (168k) | contextual + softmax head | | 92.6 | **96** | 94.0 | 85.1 | 77.0 | lower than the v4 head alone (#36), but n3 lifts none-right |
| 40 | 01:09 | | avg(35, 39) | | 96.9 | **98** | **97.5** | 87.3 | 86.4 | the final setup (ruling 9) |


## App path (type level)

`ask-eval pipeline` runs each dev-natural question through `TypedAsk` in classifier mode (version 2) with the model's
saved predictions replayed, so code's own steps (small talk, out of scope, `fitted`, can't-know, past-tense checks)
run as in the app. `pipeline.py` grades the type shown, not the figures. Shown = answered; with a cutoff, also the
classifier's confidence at or above it.

| Model | no cutoff: shown / right of shown / wrong | at 0.50 | at 0.60 | at 0.80 | Notes |
|---|---|---|---|---|---|
| #14 maxent v2n | 81.8 / 93.4 / 20 | 79.7 / 94.9 / 15 | 78.0 / 95.1 / 14 | 73.4 / 98.2 / 5 | 4 wrong from `fitted` |
| #20 maxent v3 dxnames | 84.0 / 94.5 / 17 | | 80.8 / 95.6 / 13 | 75.6 / 96.8 / 9 | |
| #23 avg(20, ctx h24) | 83.7 / 95.5 / 14 | | 77.5 / 97.9 / 6 | 69.4 / 97.7 / 6 | |
| v3 dxnames, budget trio as one (`--merge`, mgA) | 84.0 / 94.5 / 17 | | 81.6 / 95.7 / 13 | 77.5 / 96.2 / 11 | neutral to slightly better |
| + balance types as one (mgB) | 84.0 / 92.9 / 22 | | 82.1 / 94.1 / 18 | 77.8 / 94.8 / 15 | worse: code can't split them |
| + recurring as one (mgC) | 84.0 / 92.9 / 22 | | 82.1 / 94.1 / 18 | 78.0 / 95.1 / 14 | |
| #27 maxent v4 dxnames | 84.0 / 95.2 / 15 | 83.7 / 95.1 / 15 | 82.7 / 96.1 / 12 | 77.5 / 97.6 / 7 | |
| #28 avg(27, 25) | 83.2 / 95.8 / 13 | **79.9 / 98.0 / 6** | 79.1 / 98.3 / 5 | 72.9 / 98.5 / 4 | 4 of the last wrong are `fitted` |
| Version 1: Apple picks the type, fills, checks (23:20) | 69.9 / 91.1 / 23 | | | | Apple's check is in versions 1 and 4 only |
| Version 4: Apple and #28 agree, Apple checks | **62.6 / 100.0 / 0** | 61.5 / 100.0 / 0 | | 58.0 / 100.0 / 0 | cutoff here = #28's confidence too |
| Version 4 with #27 alone (00:05) | 62.9 / 99.6 / 1 | 62.6 / 99.6 / 1 | | 59.3 / 100.0 / 0 | the same as with #28 |
| #35 maxent v5 dxnames (00:14) | 83.5 / 95.5 / 14 | 82.7 / 95.7 / 13 | 82.4 / 96.1 / 12 | 78.6 / 97.2 / 8 | |
| avg(35, 25) (00:14) | 82.7 / 96.4 / 11 | 80.5 / 97.6 / 7 | 78.6 / 98.3 / 5 | 72.9 / 98.5 / 4 | 4 of the 5 at 0.60 are `fitted` |
| avg(35, 25) with the `fitted` fix below (00:20) | 82.7 / 97.7 / 7 | 80.5 / 99.0 / 3 | **78.6 / 99.7 / 1** | 72.9 / 100.0 / 0 | at 0.70: 75.6 / 100.0 / 0 |
| Version 1 with the `fitted` fix | 71.0 / 91.2 / 23 | | | | 4 more right, none lost |
| Version 4 (avg(35, 25)) with the `fitted` fix | 64.0 / 99.6 / 1 | 62.9 / 100.0 / 0 | | 59.1 / 100.0 / 0 | |
| avg(35, 36) (00:25) | 82.9 / 96.1 / 12 | 80.5 / 97.6 / 7 | 78.9 / 98.3 / 5 | 72.9 / 98.5 / 4 | at 0.70: 76.7 / 98.6 / 4 |
| avg(35, 36) with the `fitted` fix | 82.9 / 97.4 / 8 | 80.5 / 99.0 / 3 | **78.9 / 99.7 / 1** | 72.9 / 100.0 / 0 | at 0.70: **76.7 / 100.0 / 0** |
| avg(35, 39), the final setup (01:12) | 82.4 / 96.4 / 11 | 79.9 / 97.6 / 7 | 78.6 / 98.6 / 4 | 72.6 / 98.5 / 4 | **at 0.75: 74.5 / 98.5 / 4** |
| the final setup with the `fitted` fix | 82.4 / 97.7 / 7 | 79.9 / 99.0 / 3 | **78.6 / 100.0 / 0** | 72.6 / 100.0 / 0 | **at 0.75: 74.5 / 100.0 / 0**; version 4: 63.7 / 99.6 / 1 |

Notes.

- Misses of #2 by writer: d1 (phone typing) 6 of 123, d2 (chatty) 8, d3 (everyday words) 21.
- The app's real path (`ask-eval pipeline`, then `pipeline.py`) differs from the classifier's raw scores, because
  code steps run after the type is picked. For #14, 4 of the 20 wrong answers came from `Questions.fitted`, not the
  classifier, which was right at 0.99-1.00. Three were netWorth questions without the words "net worth" ("everything
  I own minus everything I owe"). `accountsIn` reads "owe" and "debt" as the cards, so fitted moves them to balance.
  The fourth was "all my accounts, cards and retirement included" (allBalances), moved the same way. That's a
  design finding for the report; the classifier can't fix it.
- 22:55: free disk checked before each big run.
- Times before 22:46 in the table are approximate (written from memory and fixed against the clock).
- App path (#23 through `ask-eval pipeline`, no cutoff): 83.7% shown at 95.5% right, 14 wrong. At 0.60: 77.5% at
  97.9%. 4 of the 14 are `fitted` moves (above); the rest are the classifier, several on labels a person could argue
  ("what's in my IRA and 401k altogether" as investments, "the lowest my total wealth has dipped" as netWorthHigh).
- Apple on dev-natural (versions 1 and 4, 23:10-23:20): 369 questions in about 10 minutes, on this Mac, local.
  Apple's answers are kept in the scratchpad (`exp/pipe/apple-cache.json`), so other classifiers' version 4 reuse
  them. Dev sets only; the blind set was not touched.
- Typo reading in front of the classifier (`--typofix`, the app's `TypoFixer`): v4 dxnames 97.2% either way
  (none-right 89% vs 91%). Dropped.
- 23:25 Seeds: v4 dxnames on generator seeds 1, 2, 3: 97.2, 97.2, 97.5% top-1 (one question apart); averaging the
  three: 97.2%. Bagging adds nothing.
- 23:35 Cutoff on the top-two margin instead of the top probability: same cov@98 (85.6-86.4%). Kept the probability.
- 23:35 The placeholder step is now in MoneyCore (`KindPlaceholders`, with `PlaceholderClassifier` and
  `AveragedClassifier`), and the head has an app-side reader (`Money/AI/ContextualKindHead.swift`, unused by the app).
  `kind-classifier delex --app` gives the same text as `--delex names` on all 369 dev questions and 12,771 generated
  ones. `ask-eval pipeline --classifier M --placeholders [--head H]` (live) gives exactly the replayed numbers for #27
  and #28. MoneyCore tests: KindPlaceholdersTests and TypedModeTests pass (9).
- Leave one author out (v4 dxnames maxent, natural top-1 / none-right / cov@98; all 14: 97.2 / 91 / 86.4):
  t1 97.2/91/85.6, t2 96.6/91/85.4, t3 97.2/89/86.2, t4 97.2/91/85.4, **t5 95.7/91/83.5**, t6 97.5/89/85.6,
  t7 96.9/91/85.9, t8 96.6/89/84.0, t9 96.6/89/85.1, t10 97.2/93/86.2, h1 97.2/89/85.1, h2 97.5/89/84.6,
  **n1 97.5/80/82.7**, n2 97.2/87/83.5. Most authors overlap each other; t5 (everyday words) and n1 (close "none")
  are the ones the rest can't stand in for. Each removal is one to six questions, mostly within noise.
- Disclosure: t5's lean (everyday words), t6 and t8 (short, shorthand) and t7 (situations) mirror the dev writers'
  leans d3, d1 and d2, which I also wrote. I picked t5 after seeing d3 had the most misses. The style axes are
  generic, but natural dev may flatter templates written along the same axes; d4 (every style mixed, held back) and
  the blind set are the checks.
- Class balance: v4 per 24 gives 3,616 to 3,840 questions per type and 15,934 "none" (10.5%). No reweighting.
- 00:05 Apple's own type pick (before `fitted`) is right on 81.8% of supported dev-natural questions; #27's on 97.2%.
  Apple's 21 wrong shown types are mostly neighbours: `upcoming` for card payments and one bill's due date (5),
  `monthCompare` for a past month against its plan (2), `topStores` or `spendCompare` for two bills side by side (2).
  Its check holds back most of its other misses (version 1: 258 answered, 49 "did you mean", 51 can't answer; version
  2: 310, 12, 36).

- 00:20 The `fitted` fix (DEFINITIONS finding 3), measured in a scratch build only (the app's code is unchanged):
  `netWorth` and `allBalances` move to `balance` only for an account by name or checking, savings or cash, not for
  the cards and investments read from "owe", "debt", "cards", "retirement" or "invest". On dev-natural it changes
  exactly the 4 questions in finding 3, in every version, and nothing else. Apple was asked 5 new times, since its
  fill and check then saw another type (a copy of the cache, local).
- 00:22 MoneyCore's tests on a scratch copy with the `fitted` fix: of the 262 tests the Ask filter picks (56 suites),
  all pass but one PDF fixture test the scratch copy can't find (a file path, not the change).
- 00:46 The cutoff, by the design note's rule (template dev, the lowest cutoff where the type is right on 98% of shown;
  "none" counts as not shown, as in the app): the average crosses 98% at 0.74 (70.1% shown, 98.01% right); 0.75
  gives 69.6% at 98.07%. The maxent alone needs 0.98 (55.2% shown, 98.2% right). One fold of five, so the crossing is
  good to about a hundredth; rounded up to **0.75**. The head trained on all of v5 (queue 4) replaces the fold's head
  in the final average; its calibration is checked on natural dev below before freezing.
- 01:12 `ask-eval versions --classifier models/kind-maxent-v5.mlmodel --placeholders --head models/kind-head-v5.json
  --cutoff 0.75 --no-apple` runs on three questions from an old set (a smoke test of the command, not a score):
  confidence 0.749 gives "did you mean", 0.93 and 0.94 give answers.
- 01:05 iOS: `NLKindClassifier.swift` and `ContextualKindHead.swift` typecheck for iOS 26 (Swift 6) against MoneyCore
  built for iOS. Not a full app build.

- 01:49 MoneyCore's full suite in this worktree: 1,858 tests; 3 failed, all timing checks in the CLI transport and
  Nearby sync suites while the Mac was busy training (swap nearly full). Rerun alone, those two suites pass (74 tests).
  Tonight's only MoneyCore source change is the new `KindPlaceholders.swift`.

- 03:00 The cutoff across all five template folds (information only; the frozen 0.75 stays), `experiments/foldcut.py`:

  | Fold | questions | top-1 | 98% first at | at 0.75: shown / right of shown |
  |---|---|---|---|---|
  | 1 | 33,675 | 92.5% | 0.74 | 69.6% / 98.07% |
  | 2 | 33,712 | 91.9% | 0.72 | 68.8% / 98.28% |
  | 3 | 33,726 | 92.7% | 0.71 | 69.8% / 98.26% |
  | 4 | 33,663 | 93.6% | 0.67 | 69.7% / 98.61% |
  | 5 | 33,720 | 92.8% | 0.64 | 69.5% / 98.98% |
  | pooled | 168,496 | | 0.69 | 69.5% / 98.44% |

  0.75 is at or above 98% on every fold; fold 1, the one it was set on, was the strictest. (Top-1 here comes from the
  saved top-five lists, so it reads about a point under `analyze.py`'s 93.8% for fold 1; the cutoff numbers match.)

## d4, the held-back writer (123 questions, scored once after the freeze)

The frozen setup (ruling 9) through the app path, type level. Shown / right of shown / wrong.

| Code | no cutoff | at 0.60 | **at 0.75** | at 0.90 | Version 1 (Apple) | Version 4 (agree) |
|---|---|---|---|---|---|---|
| today's code | 80.5 / 92.9 / 7 | 71.5 / 94.3 / 5 | **66.7 / 93.9 / 5** | 54.5 / 94.0 / 4 | 68.3 / 89.3 / 9 | 60.2 / 97.3 / 2 |
| with the `fitted` net-worth fix | 80.5 / 93.9 / 6 | 71.5 / 95.5 / 4 | **66.7 / 95.1 / 4** | 54.5 / 95.5 / 3 | 69.1 / 89.4 / 9 | 61.0 / 97.3 / 2 |
| with the fix and the classifier's type standing (B) | 80.5 / 97.0 / 3 | 71.5 / 98.9 / 1 | **66.7 / 98.8 / 1** | 54.5 / 98.5 / 1 | 69.1 / 89.4 / 9 | 61.0 / 97.3 / 2 |

- Raw, the maxent alone: d4 top-1 95.4%, none-right 80% (d1-d3: 97.2%, 91%). d4 is harder than d1-d3: every style
  mixed in one writer, and longer questions.
- 01:13 The first d4 run got no answers from Apple (120 of 123 "can't answer", Apple's kind empty): the on-device
  model was briefly unavailable, and the harness caches a failure like an answer. Apple answered normally a minute
  later (checked with a one-line prompt). The rerun used a copy of the cache without those 120 failed entries
  (`apple-cache-d4.json`); the first run's files are kept but not used. 5 older failed entries from the d1-d3 runs
  are left as they were, so the d1-d3 numbers above are unchanged.
- At 0.75 with today's code, d4's 5 wrong: 3 are `fitted` moving the classifier's right type (topStores -> spendOn
  for "who have I handed the most money… shops and restaurants", allBalances -> balance for "every account I have
  (checking, savings, the cards, retirement stuff)", netWorth -> balance for "everything I own… what I owe"), 1 is
  afford -> payFrom for a question that asks both ("would that wreck my budget… and what would it leave in
  checking"), and 1 is the classifier: investments for "how much have they gone up… not counting what I put in"
  (labelled none).
- **Variant B** (`experiments/classifier-type-stands.patch`, not applied): in the classifier modes the classifier's
  type stands and `fitted` moves only Apple's picks. Order, for honesty: I noticed the pattern in d4's misses first,
  then counted it on d1-d3: there, with today's code, `fitted` changed 6 of the classifier's answers, 5 for the worse
  and 1 for the better (budgetLeft from budgetCategory at 0.41, under the cutoff anyway). On d1-d3, B gives the same
  numbers as the net-worth fix (at 0.75: 74.5 / 100.0 / 0). So d4 is no longer a clean check of B; the blind set
  would be. MoneyCore's Ask tests pass with B (262, the same one PDF path failing as before).

## Figures too: the round-4 set (guided2a + guided2b, 250 questions, seen), information only

The blind set grades figures, not just the type. To see how far figures are from 95%, the frozen setup ran through
`ask-eval versions` (cutoff 0.75) on round 4's set, 01:24-01:34. This set has been seen (round 4's misses were read by
hand and some code was written with it in view), so its numbers are optimistic for code's detail reading; the
classifier never trained on it. Nothing was changed after this run, and nothing will be.

| Supported (210): shown / right of shown, figures graded | Version 1 Apple | Version 2 | **Version 3 at 0.75** | Version 4 agree |
|---|---|---|---|---|
| today's code | 67.1% / 91.5% | 87.6% / 88.6% | **65.7% / 95.7%** (6 wrong; 90.8-98.0%) | 56.2% / 95.8% |
| with the net-worth fix | (not run) | 87.6% / 90.2% | **65.7% / 97.1%** (4 wrong; 92.8-98.9%) | (not run) |
| with both patches | (not run) | 87.1% / 90.2% | 65.7% / 97.1% | (not run) |

- Version 1 gives 91.5% here, the same as round 4 did, so the harness and Apple behave as then.
- Version 3's wrong answers with the fix: 3 details code misread ("was aug cheaper then may" read as August against
  July; "since March" and "since last december" not read as the start of the period) and 1 yearly figure ("recurring
  bills across a full year" answered per month). The type was right on all 4. Outside the suggestions, 1 shown: "my
  net worth in euros". All 250 questions: version 3 95.0% today, 96.4% with the fix (5 wrong of 140 shown).
- Version 2 (no cutoff) is at 88.6-90.2%: without the cutoff, it shows the low-confidence picks too.

## d5, a fresh writer with d4's brief (123 questions, frozen in 852515a, scored once at 01:45)

Added because d4 had been seen by then: a clean check of the frozen setup and of both patches. App path, type level,
shown / right of shown / wrong:

| Code | no cutoff | at 0.60 | **at 0.75** | at 0.90 | Version 1 (Apple) | Version 4 (agree) |
|---|---|---|---|---|---|---|
| today's code | 81.3 / 92.0 / 8 | 71.5 / 94.3 / 5 | **61.8 / 94.7 / 4** | 50.4 / 95.2 / 3 | 64.2 / 97.5 / 2 | 59.3 / 100.0 / 0 |
| with the net-worth fix | 81.3 / 94.0 / 6 | 71.5 / 96.6 / 3 | **61.8 / 97.4 / 2** | 50.4 / 98.4 / 1 | 65.9 / 97.5 / 2 | 61.0 / 100.0 / 0 |
| with both patches | 81.3 / 95.0 / 5 | 71.5 / 96.6 / 3 | **61.8 / 97.4 / 2** | 50.4 / 98.4 / 1 | 65.9 / 97.5 / 2 | 61.0 / 100.0 / 0 |

- Raw: the classifier is right on 93.5% of d5's supported questions (Apple's own pick: 78.7%), and 13 of 15 "none".
  Every supported miss is under 0.75 (0.35-0.74), so the cutoff holds all of them back.
- The net-worth fix, checked cleanly: d5's two `fitted` misses ("a quick rundown of what's in each of my accounts…
  cards included", "everything i own minus what i owe") are the ones it fixes. Patch B adds nothing at the cutoff
  here (it helps only below it).
- The 2 left at 0.75 are "none" questions shown: "how much of that was just the market and not the money I put in"
  (investments, 1.00; d4 had the same ask) and "Is Harbor Rewards or the Granite Card the better card to keep?"
  (balanceCompare, 0.83; advice that code's can't-know check didn't catch). Not fed back into templates (ruling 7).
- Version 1 did unusually well on d5 (97.5% of 64.2%) against d1-d3 (91.1%) and d4 (89.3%).


## The wide dev set (built by the coordinating session, 02:20-02:31; logged here at 03:02)

Written by the coordinating session, not by me: ten fresh writers, the leak check and the first scores below are
theirs (`Fixtures/dev-wide/RESULTS.md`). I regraded their output files with `pipeline.py` and got the same numbers.
The frozen 01:12 setup, app path, type level, version 3, shown / right of shown / wrong:

| Code | tuning, all 1,148 | tuning, leak-free 951 | check, all 369 | check, leak-free 276 |
|---|---|---|---|---|
| today's code, no cutoff | 82.0 / 94.5 / 52 | 80.8 / 93.4 / 51 | 83.7 / 95.5 / 14 | 83.7 / 94.4 / 13 |
| today's code, at 0.75 | 68.5 / 98.1 / 15 | 65.4 / 97.6 / 15 | 74.0 / 97.4 / 7 | 71.0 / 96.9 / 6 |
| net-worth fix, at 0.75 | 68.5 / 98.7 / 10 | | 74.0 / 97.8 / 6 | |
| both patches, at 0.75 | 68.3 / 99.6 / 3 | 65.2 / 99.5 / 3 | 74.0 / 98.9 / 3 | 71.0 / 99.0 / 2 |

- This is the first clean, large test of `classifier-type-stands.patch` (B was written before these questions
  existed). It matters here, unlike on d5: at 0.75 it takes the wrong answers from 10 to 3 on tuning and 6 to 3 on
  check, on top of the net-worth fix. The moves it stops: allBalances, investments (IRA and 401k) and netWorth to
  balance; afford to payFrom when "checking" is named; budgetOver with "last month" to budgetPastMonth; topStores to
  spendOn. Below the cutoff it costs 5 right answers (the budget trio, spendCompare/spendOn, where code's move was
  right); at no cutoff it's still a gain (52 wrong to 40).
- Left at 0.75 with both patches: 3 "none" questions shown (gas x2, a daily average; partly debatable labels) and 3
  of the classifier's own picks ("checking minus harbor" as balanceCompare, "so far this month vs all of last month"
  as spendTotal, "total I need to pay back on my credit cards" as cardPayment).
- Raw, supported, the classifier's top-1: tuning 93.7%, check 96.3%. "None" declined on the app path: 130/140 and
  43/45.

## On the wide tuning set (from 03:02): older finalists, two-classifier designs, v6

Raw classifier output (before code), all 1,148 tuning questions, leak-free 951 in brackets where it differs in a way
that matters. "At 0.75" is shown / right of shown / wrong; "none" means its "none" questions it declined.

**The older finalists, re-scored first** (the owner asked whether the earlier gains hold up):

| # | Model | top-1 (leak-free) | none | no cutoff | at 0.75 | cov@98 (in-sample) |
|---|---|---|---|---|---|---|
| 15 | v3 maxent | 91.8 (90.3) | 82.1 | 89.0 / 90.5 / 97 | 77.5 / 96.2 / 34 | 61.6 |
| 17 | avg(15, 10) | 93.3 (92.1) | 84.3 | 88.5 / 92.5 / 76 | 70.3 / 98.0 / 16 | 70.3 |
| 19 | 15 and 10 agree | 82.5 (80.6) | 94.3 | 74.8 / 96.9 / 27 | 69.7 / 98.1 / 15 | 69.7 |
| 27 | v4 maxent, placeholders | 92.7 (91.2) | 81.4 | 88.2 / 92.3 / 78 | 79.3 / 96.7 / 30 | 68.6 |
| 28 | avg(27, 25) | **94.4 (93.4)** | 88.6 | 87.4 / 94.9 / 51 | 71.3 / 98.8 / 10 | **78.9** |
| 35 | v5 maxent (frozen) | 93.0 (91.6) | 86.4 | 87.5 / 93.3 / 67 | 79.6 / 96.7 / 30 | 72.3 |
| 39 | v5 head (frozen) | 89.4 (87.6) | 82.9 | 85.7 / 91.6 / 83 | 70.2 / 97.5 / 20 | 65.7 |
| final | avg(35, 39), frozen 01:12 | 93.7 (92.4) | **90.0** | 86.9 / 94.6 / 54 | **72.2 / 98.9 / 9** | 78.0 |

- The order holds: averages beat single models, and agreement buys "none" at a large cost in coverage. #28 and the
  frozen pair are level (a question either way); the frozen pair declines more "none".
- By writer, the frozen pair's supported top-1: w5 formal 89.6%, w3 rambling 91.0%, w1 fragments 92.4%, w4
  non-native 94.4%, w2 texting 95.8%, w7 indirect 95.8%, w6 comparisons and dates 96.5%.

**Design A, an answerable gate before the type** (supported vs none; maxent with placeholders, a contextual head,
and both; plain and with "none" repeated 4 times). The gate cutoff g and the type cutoff c were picked together on
template CV (fold 1 held out, the same 33,675 questions for every piece) for the most shown at 98% right:

| Design | template CV shown | wide: none declined | wide at its cutoffs |
|---|---|---|---|
| frozen pair alone (c 0.75) | 69.6 | 90.0 | 72.2 / 98.9 / 9 |
| + gate, any kind, best on CV | 69.6 (g 0: the gate never fires) | same | same |
| + gate forced, type renormalised (best: maxent gate, g 0.85, c 0.86) | 61.6 | 85.7 | 63.0 / 98.8 / 9 |
| + both gates forced (g 0.75, c 0.80) | 67.2 | 89.3 | 67.2 / 98.6 / 11 |

- **No gain.** On template CV the best gate is one that never fires: at the 0.75 cutoff the 37-way model's own
  "none" already does the gate's job. Forced gates show less at the same or more wrong on the wide set.

**Design B, group then type** (7 groups plus none, `two/prep.py`; p(type) = p(group) x p(type | group)):

| Model | template CV top-1 | cov@98 (cutoff) | wide top-1 | within-group misses | wide at its cutoff |
|---|---|---|---|---|---|
| flat maxent | 90.5 | 55.6 (0.98) | 93.0 | 28 | 55.3 / 99.2 / 5 |
| two-stage maxent | 89.4 | 60.8 (0.95) | 91.5 | 35 | 60.5 / 98.7 / 9 |
| flat head | 86.7 | 48.3 (0.92) | 89.4 | 32 | 54.1 / 99.0 / 6 |
| two-stage head | 83.4 | 33.5 (0.96) | 85.5 | 39 | 40.5 / 98.9 / 5 |
| flat pair (frozen) | 92.5 | 69.6 (0.75) | 93.7 | 25 | 72.2 / 98.9 / 9 |
| two-stage pair | 91.5 | 64.9 (0.77) | 92.8 | 28 | 66.9 / 98.8 / 9 |
| flat pair + two-stage pair | 92.9 | 71.6 (0.70) | 94.1 | 26 | 73.5 / 98.8 / 10 |

- **Two stages alone are worse**, also on the confused pairs they were meant to help (more within-group misses).
  Averaged with the flat pair it adds 2 points of coverage on template CV and 1.3 on the wide set, for 1 more wrong
  and 18 model files instead of 2. Not worth it.

**Design C, a classifier check in place of Apple's.** One yes/no maxent per type (36), "is this question type T?":
yes is T's questions, no is the rest of T's group, the 4 types template CV confuses with T most (both directions),
and "none", at most 4 no per yes (`two/prepver.py`, `two/neighbours.json`). The check runs on the frozen pair's pick.

| Design | template CV shown / right | wide (raw) |
|---|---|---|
| cutoff 0.75 only (frozen version 3) | 69.6 / 98.0 | 72.2 / 98.9 / 9 |
| cutoff + check, best on CV (c 0.73, check 0.25) | 70.1 / 98.0 | 72.2 / 98.9 / 9 |
| check only, no cutoff, check 0.50 | 82.7 / 94.6 | 81.6 / 96.8 / 30 |
| check only, check 0.95 | 66.7 / 96.9 | 69.9 / 98.1 / 15 |
| check only, check 0.98 | 57.8 / 97.3 | 61.3 / 98.4 / 11 |

- **No gain.** With the cutoff, the check changes nothing on the wide set. Without one (version 4's shape), no check
  setting reaches 98% on template CV, and at any coverage it lets through more wrong answers than the cutoff does.
  The check learned from the same templates as the pick, so it misses the same things. Apple's check is useful
  because it's independent; a classifier trained on the same data isn't. (Version 4 on the wide set: below, when the
  Apple run is in.)

**v6: five more template authors** (03:08-03:12; briefs in `templates-brief5`, fresh Sonnet helpers, `kinds.txt` only):
t12 a bookkeeper's register, t13 English as a second language, t14 indirect asks that still want the type's figure,
t15 relative dates and comparisons (15 per type, 30 "none" each), and n4 (150 "none" that look answerable). Their
leans come from the styles the owner listed, not from any dev question. One honest note: I wrote n4's brief after reading
the wide set's "none" misses. Its first draft named some of them (a subscription's usage, crypto, per day, a city); I
cut those to general bullets before any helper saw it, but its themes still overlap them, so n4's effect on the
wide tuning set's "none" is partly in-sample. The check set (c1-c3) is the clean measure. v6: 9,590 templates, 235
per type and 1,130 "none" (11.8%, about v5's share).

| Model | wide top-1 (leak-free) | none | at 0.75 | cov@98 (in-sample) | d1-d3 top-1 |
|---|---|---|---|---|---|
| v5 maxent | 93.0 (91.6) | 86.4 | 79.6 / 96.7 / 30 | 72.3 | 97.2 |
| v6 maxent | 93.5 (92.2) | 85.7 | 80.1 / 97.3 / 25 | 78.5 | 97.2 |
| avg(v5 maxent, v5 head), frozen | 93.7 (92.4) | 90.0 | 72.2 / 98.9 / 9 | 78.0 | 96.9 |
| avg(v6 maxent, v5 head) | 94.4 (93.4) | 91.4 | 72.5 / 99.3 / 6 | 80.4 | 96.9 |

- By writer, avg(v6 maxent, v5 head) against the frozen pair: non-native 94 -> 96%, formal 90 -> 93%, the rest
  within a point. Those are the two styles t13 and t12 were written for.

**Through the app path, wide tuning set** (`ask-eval pipeline`, type level; versions 2/3 without Apple; at 0.75 unless
it says otherwise). Today's code / both patches, shown / right of shown / wrong:

| Model | today's code | both patches | both patches, leak-free |
|---|---|---|---|
| #15 v3 maxent | 73.1 / 96.1 / 33 | 72.9 / 97.4 / 22 | |
| #17 avg(15, 10) | 66.2 / 97.8 / 17 | 66.1 / 98.9 / 8 | |
| #27 v4 maxent | 74.9 / 96.4 / 31 | 74.6 / 97.8 / 19 | |
| #28 avg(27, 25) | 67.6 / 97.9 / 16 | 67.6 / 99.2 / 6 | |
| frozen v5 pair | 68.5 / 98.1 / 15 | 68.3 / 99.6 / 3 | 65.2 / 99.5 / 3 |
| frozen pair + the classifier check (design C) | | 68.4 / 99.5 / 4 | |
| v6 pair (avg of v6 maxent and v6 head) | 70.0 / 98.3 / 14 | 70.0 / 99.5 / 4 | 67.2 / 99.4 / 4 |
| Version 4: Apple and the frozen pair agree, Apple checks | | 62.7 / 98.8 / 9 | 58.5 / 98.4 / 9 |
| Version 1: Apple alone | | 70.4 / 91.5 / 69 | 67.2 / 89.8 / 65 |

(#19, two models must agree, has no app-path mode; raw only, above.) With the net-worth fix alone, the v6 pair is at
70.0 / 98.9 / 9. Apple answered all 1,148 (1,964 calls, 03:04-03:39; the 29 without an Apple type are small talk code
replies to).

- **Version 3 beats version 4 on the wide set**: more shown (68-70% against 63%) and fewer wrong (3-4 against 9).
  Apple's own picks are right far less often here than the classifier's (version 1: 91.5%).
- **On-device cost** (this Mac, per question; a phone will be slower): the head about 12 ms (the contextual embedding
  is most of it), the maxent about 0.3 ms. Files: maxent 316 KB (v6: 360 KB), head 238 KB. A gate would add about
  170 KB; group-then-type about 1 MB more; the 36 checks 2.1 MB.

**v6's cutoff check, template CV** (04:29, fold 1 of 5 of the v6 templates, 45,075 held-out questions): maxent 92.3%
top-1, head 87.6%, average 93.5%; the average first reaches 98% at 0.62 (77.9% shown) and is at 98.8% at 0.75
(71.3% shown). Cutoff kept at 0.75 (ruling 12). v6 frozen at 04:30 (ruling 11).

## The check set c1-c3 (369 questions; 276 leak-free), scored once at 04:30-04:43, after v6 was frozen

Raw, the pairs: v5 type right 96.3% (95.1% leak-free), "none" declined 43/45, at 0.75 76.4 / 98.9 / 3; v6 96.9%
(95.9%), 43/45, at 0.75 78.3 / 99.3 / 2. By writer, v6: c1 99.1%, c2 95.4%, c3 96.3%.

App path, version 3 at 0.75, shown / right of shown / wrong (leak-free in brackets):

| Code | v5 | v6 |
|---|---|---|
| today's code | 74.0 / 97.4 / 7 (71.0 / 96.9 / 6) | 75.3 / 97.8 / 6 (72.5 / 97.5 / 5) |
| net-worth fix | 74.0 / 97.8 / 6 (71.0 / 97.4 / 5) | 75.3 / 98.2 / 5 (72.5 / 98.0 / 4) |
| both patches | 74.0 / 98.9 / 3 (71.0 / 99.0 / 2) | 75.3 / 99.3 / 2 (72.5 / 99.5 / 1) |
| version 2 (no cutoff), both patches | 83.7 / 97.4 / 8 | 84.6 / 97.1 / 9 |

With Apple (both patches; Apple answered all 356 non-small-talk questions, 04:32-04:43): version 1 74.8 / 90.2 / 27
(73.2 / 89.1 / 22); version 4 with v5 66.9 / 98.0 / 5, with v6 67.8 / 98.0 / 5 (65.2 / 97.8 / 4). Apple's own pick is
right on 83.6% of the supported questions.

- Tuning to check: no drop for version 3 (v6, both patches: 99.5 -> 99.3; today's code 98.3 -> 97.8).
- v6's 6 wrong with today's code: 4 `fitted` moves (afford -> payFrom twice, "…left in checking and in my budget";
  netWorth -> balance, "what I'm worth… take away what I owe"; budgetOver -> budgetPastMonth, "over plan in
  november"), 1 classifier ("so far this month to all of last month" as spendTotal, 0.76), 1 "none" ("how much did I
  spend on gas last month", spendOn 0.81; the data has transport, not gas). Both patches leave the last two.

## Figures on round 4's set again, with v6 (04:45, seen, information only)

guided2a + guided2b, version 3 at 0.75 with both patches, no Apple, graded on figures by `versions_summary.py`:
supported, v6 95.9% of 69.5% shown (140/146, range 91.3-98.1), v5 97.1% of 65.7% (134/138, 92.8-98.9). All 250: v6
95.9% of 58.8%, v5 96.4% of 56.0%. v6's 6 wrong: "since january" read as "in January" (purchaseCount), "was aug
cheaper then may" (May not read), "since March… typical monthly income", "net worth… since last december", "recurring
bills… across a full year" (per month), and one type: "how far below my best net worth am I now" as netWorth. Not
used for any decision (ruling 11 was made on the tuning set at 04:30); reported so the verdict doesn't rest on
type-level numbers alone.


**v6 template CV, folds 2-5** (04:46-04:58, information only): started to check that 0.75 is above 98% on every
fold, and stopped during fold 2's head. Each fold needs about 170,000 new embeddings (about 40 minutes), too slow to
finish that night. Only fold 1's cutoff check exists for v6 (ruling 12); v5's five folds ranged 0.64-0.74.


## Coverage work (session B, Dec 16 afternoon)

The owner liked guided3's accuracy (version 3: 97.4% right of shown, figures graded) but wants 80-85% shown, and asked
to "explore and find the best solution". This session owns the classifier and routing (how typed Ask picks a type and
decides to show, ask back or decline); session A owns answer code and Ask UI; session C researches new types. Goal,
on dev only: show at least 85% of **supported** questions at 97.5% or better right (type level), and decline "none"
questions at least as well as now. guided3 is spent and was never opened for ideas; guided4 and heldout4 are another
session's and were never opened.

Rules as before (dev only; Apple frameworks only; no downloads; nothing pushed, merged or deleted). Dev sets: the wide
tuning set w1-w7 (1,148) and natural d1-d5 (615, all seen by now) for decisions; c1-c3 (369) is seen and reported
for information. A new check set, f1-f4 (492, `Fixtures/dev-fresh`), was written by four fresh helpers from the c1-c3
brief and frozen unread (34750fe) before any experiment; it's scored once, after the winner is frozen.

**Measures** (all type level, through the app's path with both patches): cov_sup = shown supported questions /
supported; cov_all = shown / all; ros = right of shown; none_ok = "none" questions not shown; tap1 / tap2 = supported
questions held back (offered as "did you mean") whose type is the classifier's top one / in its top two, i.e.
answered after one tap. "Frontier @99" = the most cov_sup any single cutoff gives with ros >= 99% (in-sample, for
comparing setups).

**Tooling** (scratchpad `exp/`, copied to `experiments/coverage/` at the end): every dev question was run through
`TypedAsk` once per possible type (37 runs per set), so any classifier's app-path outcome is a lookup; the lookup
matches `ask-eval pipeline` on all 2,132 dev questions (0 differences). `ask-eval pipeline --apple-cache-only` reads
Apple's cached picks and never calls Apple.

### B0. Baseline: v6 pair (arithmetic mean), app path

| Set | @0.62 (template rule) | @0.75 (today) | frontier @99 |
|---|---|---|---|
| tuning | cov_sup 85.3 / ros 99.0 / 9 wrong / none_ok 97.9 | 79.5 / 99.5 / 4 / 97.9 | 83.8 (cutoff 0.67) |
| natural | 85.4 / 99.1 / 4 / 96.0 | 80.2 / 99.3 / 3 / 96.0 | 86.1 (0.58) |
| c1-c3 (seen) | 89.5 / 99.3 / 2 / 97.8 | 85.5 / 99.3 / 2 / 97.8 | 89.5 (0.61) |

- **v6 already meets the dev goal at its template-CV cutoff (0.62).** The work below is for headroom: guided3 showed
  that figures cost a further 1-2 points that dev's type-level grading doesn't see.
- By writer at 0.75 (tuning): formal (w5) and rambling (w3) show least, 73.6% of supported each; fragments (w1)
  77.1%. Formal's held-back questions have the right top type 20.8% of the time: right but unsure.
- One tap: offering the top two types instead of one when held back adds 1-1.4 points of supported answered after a
  tap (tuning @0.75: tap1 10.4 -> tap2 11.8). Small.

### B1. Calibration of the pair: geometric beats arithmetic; temperatures, weights, margins don't help

On the raw top lists (no app path), v6's two models combined four ways, scored by cov_sup at 99% right (in-sample):

- **Geometric mean** (average the logs, then renormalize; a product of experts) beats the arithmetic mean: tuning top-1
  95.4% vs 94.6%, cov_sup@99 89.0 vs 87.4; natural 94.4 vs 90.6. Disagreeing models pull the geometric mean down
  harder, which is what a cutoff wants.
- Per-model temperatures and weights on top of that move cov_sup by under half a point either way: not kept.
- A margin rule (top minus second) or an agreement rule (show only when both models' top picks match), alone or added
  to the cutoff, gave no consistent gain over the combined confidence alone. Dead end.

### B2. A third model: char n-gram maxent

A third model from another family, still Create ML maxent but over letter pieces instead of words: each word becomes
its 3- and 4-letter pieces with an edge mark ("spent" -> `g9sp gspe gpen gent gnt9 g9spe gspen gpent gent9`), after
the placeholders, which stay whole (MoneyCore `KindCharGrams`; `kind-classifier train/score/delex --chars`). It reads
typos, run-together words and unseen word forms that the word model treats as unknown.

- Alone, on v6's templates (raw top-1): tuning 94.3%, natural 95.9%; the word maxent is 93.5% / 94.8%.
- Swift's `KindCharGrams` and the Python used in the experiments give the same pieces on all 2,132 dev questions.

### B3. The triple, geometric, through the app path

v6's word maxent, contextual head and the char maxent, equal weights, geometric mean:

| Set | frontier @99 | @0.80 |
|---|---|---|
| tuning | cov_sup 89.0 (cutoff 0.758) | 87.3 / ros 99.2 / 7 wrong / none_ok 97.1 |
| natural | 89.3 (0.711) | 87.0 / 99.2 / 4 / 96.0 |
| c1-c3 (seen) | 91.0 (0.824) | 91.7 / 99.0 / 3 / 97.8 |

Against B0's pair at its own frontier: +5 points of supported on tuning, +3 on natural, at the same 99%. "None"
declining at 0.80 is one question lower on tuning (97.1 vs 97.9 of 140) and equal elsewhere.

### B4. Apple as a rescue vote below the cutoff

New mode `TypedMode.classifierRescue(cutoff, floor)`: at or above the cutoff the classifier's type shows; below it,
and at or above the floor, Apple is asked for its own pick, and the answer shows only when Apple's pick is the
classifier's. From Apple's cached picks (no new Apple calls):

- v6 pair, cutoff 0.75, floor 0.5: tuning 86.2 / 99.4 / 5 wrong / none_ok 97.1.
- Triple, cutoff 0.80, floor 0: tuning 90.7 / 98.8 / 11 / 95.7; natural 90.6 / 99.2 / 4; c1-c3 93.2 / 99.0 / 3.
- Triple, cutoff 0.80, floor 0.6: tuning 89.8 / 99.0 / 9.

About 2-3 points more shown, paid for with a few more wrong and weaker "none" declining (Apple agrees with a
confident-looking wrong type on "none" questions). It also needs Apple Intelligence and a second model call.

### B5. Templates aimed where confidence is low (v7: six new authors)

Six fresh Sonnet authors wrote templates in the styles B0 found weakest, from the style alone (no dev question was
shown to them): t16 rambling, t17 polite and formal, t18 keyword fragments, t19 texting, t20 dictation (each 15 per
type and 30 "none", plus phrases), and n5, 150 "none" questions across those five styles. 3,000 templates, all checked
for one tab per line and known types and slots. v7 = v6's 9,590 templates plus these (296,723 questions at 24 each).
All three models were trained again on v7.

Leak check (a dev question equal to a training question after normalising, or sharing 70% of its word triples with
one): v6 training text catches 215 tuning / 120 natural / 97 c1-c3 questions; v7 254 / 132 / 103. The comparison below
is also run without the union of both (leak-free: 877 tuning, 473 natural).

| tuning + natural (1,763) | @0.80 | leak-free @0.80 | frontier @98.5 | leak-free @98.5 | frontier @99 | leak-free @99 |
|---|---|---|---|---|---|---|
| v6 triple | 87.2 / 99.2 / 11 | 83.7 / 98.9 / 11 | 90.3 | 86.2 | 88.7 | 80.2 |
| v7 triple | 89.2 / 99.0 / 14 | 86.3 / 98.6 / 14 | 90.8 | 87.1 | 87.6 | 79.4 |

c1-c3 (seen, never tuned on) @0.80: v6 triple 91.7 / 99.0 / 3, v7 triple 93.5 / 98.7 / 4; leak-free frontier @98.5
88.9 vs 89.8, @99 84.0 vs 86.2.

By writer at 0.80 (cov_sup / ros / wrong), today's pair at 0.75 first:

| | w1 | w2 | w3 | w4 | w5 | w6 | w7 | d1 | d2 | d3 | d4 | d5 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| today | 77.1/98.2/2 | 81.9/99.2/1 | 73.6/100/0 | 79.9/99.1/1 | 73.6/100/0 | 86.1/100/0 | 84.0/100/0 | 87.0/100/0 | 91.7/100/0 | 75.0/100/0 | 75.9/98.8/1 | 71.3/97.5/2 |
| v6 triple | 81.9/98.3/2 | 86.8/99.2/1 | 80.6/99.1/1 | 86.1/99.2/1 | 91.0/100/0 | 93.8/98.5/2 | 91.0/100/0 | 91.7/100/0 | 93.5/100/0 | 85.2/98.9/1 | 83.3/98.9/1 | 81.5/97.8/2 |
| v7 triple | 87.5/96.9/4 | 88.2/99.2/1 | 83.3/99.2/1 | 88.9/98.4/2 | 89.6/100/0 | 93.8/99.3/1 | 91.7/100/0 | 91.7/100/0 | 93.5/100/0 | 89.8/97.9/2 | 86.1/98.9/1 | 87.0/97.9/2 |

- v7 shows about 2 points more at a fixed cutoff, for 0.2-0.3 points of accuracy; at a strict 99% the two are within
  one question. The gain lands where it was aimed: the low-coverage natural writers d3 and d5 (+4.6 and +5.5) and
  tuning's fragments and rambling writers.
- The weak spot that remains is fragments (w1): 4 wrong of 128 shown.

### B6. The pick: v7 triple, geometric, cutoff 0.80, no Apple

- **Setup:** v7's word maxent (placeholders), contextual head (plain text) and char maxent (placeholders, then
  pieces), equal weights, geometric mean; shown at 0.80 or more, "did you mean" below. Apple is never asked.
- **Why v7 over v6:** equal at 99% within a question; ahead at the 98.5% end and at the fixed cutoff, on c1-c3, and
  on the writers that showed least. More authors, more styles: the safer bet for new writers.
- **Why 0.80:** pooled tuning + natural, it's at 99.0% right of shown (type level). guided3 lost 1.5-2 points between
  dev's type-level grading and its own (figures graded), so 99% on dev is where 97.5% on a blind set is likely.
- **Why no Apple rescue:** it adds 1.7-2.6 points shown but declines "none" worse (tuning 95.0 vs 96.4), needs Apple
  Intelligence and a second model call. Kept as `TypedMode.classifierRescue` and the manifest's `appleRescueFloor`
  (version 5 in `ask-eval versions`), off.
- **"None" declining:** 252 of 260 dev "none" questions declined vs 253 today (96.9 vs 97.3%). The new ones shown:
  "which subs to cut" (subscriptions) and "How much did I spend in 2025 in total?" (spendTotal); one natural one
  today's pair shows ("d5-outside-14", balanceCompare) is now declined.
- **When the head can't load** (no embedding assets on the device): word + char at 0.80 is 98.6-98.8% on dev, so the
  manifest's `cutoffWithMissingPart` is 0.92 (tuning 84.2 / 98.8, natural 86.3 / 99.1, c1-c3 91.4 / 98.7).

| v7 triple @0.80 (app path, type level) | cov_sup | cov_all | ros | wrong | none_ok | answered after one tap (top 1 / top 2) |
|---|---|---|---|---|---|---|
| tuning (1,148) | 89.0 | 78.6 | 99.0 | 9 | 96.4 | 3.4 / 4.4 |
| natural (615) | 89.6 | 79.0 | 99.0 | 5 | 97.3 | 2.6 / 3.3 |
| c1-c3, seen (369) | 93.5 | 82.4 | 98.7 | 4 | 97.8 | 2.5 / 2.8 |
| today's pair @0.75, tuning | 79.5 | 70.0 | 99.5 | 4 | 97.9 | 10.4 / 11.8 |
| today's pair @0.75, natural | 80.2 | 70.9 | 99.3 | 3 | 96.0 | |

### B7. The fresh check set f1-f4, scored once (after the freeze, 5521282)

492 questions from four fresh writers (`Fixtures/dev-fresh`, frozen unread in 34750fe), through the real app path
(`ask-eval pipeline --model-dir`, Apple never called), scored once for the three finalists. 137 share 70% of their word
triples with a v7 training question; "leak-free" leaves them out.

| Setup | cov_sup | cov_all | ros | wrong | none_ok | leak-free cov_sup / ros | answered after one tap |
|---|---|---|---|---|---|---|---|
| **v7 triple @0.80 (frozen)** | **90.7** | 79.7 | **100.0** | 0 | 100.0 (60/60) | 87.7 / 100.0 | 2.8 |
| v6 triple @0.80 | 90.3 | 79.3 | 100.0 | 0 | 100.0 | 86.7 / 100.0 | 2.8 |
| today's v6 pair @0.75 | 84.0 | 73.8 | 100.0 | 0 | 100.0 | 79.6 / 100.0 | 7.2 |

By writer, v7: f1 93.5, f2 89.8, f3 91.7, f4 88.0 (all 100% right). Raw top-1 on supported is 97.7% (422 of 432); of
the ten wrong picks nine are under 0.80 and the tenth (0.91) ended in a reply other than an answer. 392 shown, none
wrong, is a small sample: at dev's rate (about 1 in 100 wrong) four would be expected; this set's writers were easier.

