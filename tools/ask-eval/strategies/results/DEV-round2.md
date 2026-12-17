# Round 2 on dev5 (written before blind5's round-2 run is scored)

The goal: of the questions the app can answer, show 90-95%, with more than 95% of what's shown right. Changes are
in PLAN.md, "Round 2". Grading is strict, as in round 1; "settled" leaves out the 63 questions whose labels the
adjudicators split.

## The steps one at a time (settled dev, 353 questions, 270 supported; classifier cutoff 0.80, no Apple)

| | Supported shown | Right of shown | Wrong |
|---|---|---|---|
| Round 1 (v7, round-1 reading) | 83.3% | 90.8% | 22 |
| + reading fixes (v7) | 86.7% | 92.3% | 19 |
| + classifier v8 and the card-terms rule | 88.9% | 95.2% | 12 |

On the first 132 settled questions the reading fixes alone took the cutoff from 87.5% to 94.6% shown at the same 98%:
spelled numbers ("a thousand dollar laptop", "two hundred and fifty bucks") and "bigger than five hundred bucks" now
read.

## A leak, and what's done about it

My brief for v8's templates quoted a few dev phrasings as examples, and the template writer wrote some others close to
dev questions. Ten dev questions have a near-copy (token Jaccard 0.75 or more) among the new u1-u4 templates and none
among the 12,590 older ones (64 dev questions already had one there: common phrasings). Those ten are listed in
`dev5-v8-leaked.txt` and left out when picking. blind5 was never seen by anyone writing templates.

## Settled dev without the ten (344 questions, 261 supported)

| Combination | Supported shown | Right of shown (95% range) | Wrong | Apple calls/question |
|---|---|---|---|---|
| v7 + reading, K0 0.80 | 88.1% | 92.2% | 19 | 0 |
| v7 + reading, best at 95% (K8 lo 0.7 hi 0.9, match or same) | 84.3% | 95.2% | 11 | 0.90 |
| v8, K0 0.80 | 88.9% | 95.0% | 12 | 0 |
| v8, K4band lenient check 0.6-0.98 | 95.0% | 95.3% (92.0-97.3) | 12 | 0.24 |
| v8, K8 lo 0.5 hi 0.8 (strict "same" under 0.8) | 88.9% | 96.2% (93.0-98.0) | 9 | 0.85 |
| v8, K8 lo 0.5 hi 0.95 (PLAN.md's 97% rule) | 81.6% | 97.2% (94.1-98.7) | 6 | 0.95 |
| v8, no Apple: K1 0.85 nearS | 86.2% | 96.1% | 9 | 0 |

The date-aware check (`match`) is better than round 1's restatement check but still calls many right answers
different; Apple's answer check saying "no" or "partly" is the most useful single signal (11 of 13 such answers were
wrong). The close-call chooser (K9) didn't beat K8 on dev.

## Finalists for blind5's round-2 run (fixed now)

1. K8 lo=0.5 hi=0.95 upper=answers band=same: PLAN.md's rule (97%+ on dev).
2. K8 lo=0.5 hi=0.8 upper=answers band=same: best at 96%+ (a point over the owner's 95% bar).
3. K4band[answersPartly] lo=0.6 hi=0.98: best at 95%+.
4. K1 cut=0.85 nearS margin=-0.05 noneShare<=0.5: best without Apple at 96%+.
5. K0 cut=0.8: v8 with the cutoff alone.

`blind_score.py --round 2` scores these on blind5's round-2 run; round 1's finalists score round 1's run, as the before.
Both are scored at the same time, once.
