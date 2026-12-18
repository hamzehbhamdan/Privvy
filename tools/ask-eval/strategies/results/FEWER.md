# Ask: fewer wrong answers (Dec 17)

Numbers from the app's own code path: `ask-eval chat` builds typed Ask the way the app does
(`KindModels.typedAsk(setup, qs, model: AppleQuestionModel(), apple: true)`) with the bundled model folder, and
`typed_summary.py` reads `typedShown`, `typedRight`, `typedKind` and `typedSeconds` from it. Settled questions only.
Ids and counts only; no question text.

## 1. Does the app decide what the measurement decided, and what does it cost

### v7 against the pick, through the app path

v7 is the folder at f85cc42 (classifier cutoff 0.8, no Apple check). The pick is the folder in the app now (v8 with
BERT, Apple's layered checks and the gate). Shown of supported counts questions the app answered that are in scope.

| set | | settled | shown | right | wrong | shown of supported | right of shown |
|---|---|---|---|---|---|---|---|
| dev6 | v7 | 461 | 241 | 229 | 12 | 65.4% (238/364) | 95.0% |
| dev6 | pick | 461 | 256 | 249 | 7 | 69.5% (253/364) | 97.3% |
| dev5 | v7 | 353 | 244 | 229 | 15 | 86.7% (234/270) | 93.9% |
| dev5 | pick | 353 | 256 | 246 | 10 | 92.6% (250/270) | 96.1% |
| blind7 | v7 | 307 | 167 | 139 | 28 | 67.1% (159/237) | 83.2% |
| blind7 | pick | 307 | 160 | 144 | 16 | 65.4% (155/237) | 90.0% |

Moving from v7 to the pick, by question id (ids are in the run files; counts here):

| set | gained right | lost right | wrong removed | wrong added |
|---|---|---|---|---|
| dev6 | 37 | 17 | 9 | 4 |
| dev5 | 25 | 8 | 8 | 3 |
| blind7 | 14 | 9 | 14 | 2 |

The pick answers fewer supported questions than v7 on blind7 (65.4% against 67.1%) and 4 to 6 points more on dev6
and dev5, with wrong answers down on all three (blind7 28 to 16, dev6 12 to 7, dev5 15 to 10).

### Parity: the app against F1 over the measurement's data

F1 is `gated(r_layered(Ensemble(w8, h8, c8, bertw8), 0.6, 0.7, 'same'), unused_thing)` in `overnight.py`, applied to
the code-only grade-all files, the four parts' probabilities and Apple's measured checks. The app's decision per
question is shown or hidden, and the kind shown. The grade-all files rebuilt with this commit's binary are identical to
the ones the measurement used (every field, all three sets), so the same data applies.

| set | settled | agree | differ | code differences | Apple live vs cached |
|---|---|---|---|---|---|
| dev6 | 461 | 461 (100.0%) | 0 | 0 | 0 |
| dev5 | 353 | 353 (100.0%) | 0 | 0 | 0 |
| blind7 | 307 | 307 (100.0%) | 0 | 0 | 0 |

No question differs, so there is nothing to list. The shown and right figures above for the pick equal F1's on dev6
(69.5%, 97.3%, 7 wrong) and blind7 (65.4%, 90.0%, 16 wrong).

### Apple calls per question

The app keeps no call count, so these are worked out from its rule over the same questions: none when a question is
small talk or out of scope, code declines it, the gate hides it, or the classifier's confidence is under 0.6; one (the
answer check) from 0.7 up; from 0.6 to 0.7 the restatement check, and the answer check only if the restatement said
"same". v8 alone, with these bands, leaves very few questions in the middle band.

| set | questions | no call | one call | two calls | calls per question |
|---|---|---|---|---|---|
| dev6 | 461 | 179 | 280 | 2 | 0.62 |
| dev5 | 353 | 87 | 264 | 2 | 0.76 |
| blind7 | 307 | 129 | 178 | 0 | 0.58 |

### Typed seconds (typed Ask alone, Apple live, this Mac)

| set | median | 90th percentile | slowest |
|---|---|---|---|
| dev6 | 1.00 s | 1.71 s | 15.2 s |
| dev5 | 1.17 s | 2.00 s | 5.6 s |
| blind7 | 0.95 s | 1.66 s | 3.1 s |
| all three (1,121 questions) | 1.05 s | 1.87 s | 15.2 s |

Questions that make an Apple call take about 1.2 to 1.3 s at the median (90th percentile 2.0 to 2.2 s); questions
that make none take about 0.02 s. v7 makes no Apple call: median 0.01 s.
