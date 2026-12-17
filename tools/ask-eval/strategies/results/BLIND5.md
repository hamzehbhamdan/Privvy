# blind5, scored once (Dec 16, 21:00)

726 questions by six writers (three type-balanced, three personas), labelled by GPT-5.5 and Claude Opus and settled by
two adjudicators; nobody read them. Scored once, after both rounds' finalists were fixed on dev: round 1 (v7, the old
reading; `blind_score.py`, FINALISTS) and round 2 (v8, the reading fixes and the card-terms rule; `--round 2`,
FINALISTS2). Full output: `BLIND5-round1.txt`, `BLIND5-round2.txt`. Settled labels (621 questions, 469 supported):

| Rule | Round | Supported shown | Right of shown | Wrong | Dev said |
|---|---|---|---|---|---|
| cutoff 0.80 | 1 (v7) | 84.9% | 89.7% (86.4-92.3) | 43 | |
| cutoff 0.80 | 2 (v8) | 85.9% | 91.8% (88.8-94.1) | 34 | 88.9% at 95.0% |
| K8 lo 0.5 hi 0.8 (Apple layered) | 2 | 82.9% | 94.7% (92.0-96.5) | 21 | 88.9% at 96.2% |
| K8 lo 0.5 hi 0.95 (PLAN rule) | 2 | 74.2% | 95.5% (92.8-97.2) | 16 | 81.6% at 97.2% |
| K8 lo 0.3 hi 0.98 (round 1's rule) | 1 | 67.8% | 94.7% (91.7-96.7) | 17 | |
| K4band answersPartly 0.6/0.98 | 2 | 88.5% | 92.5% (89.6-94.6) | 32 | 95.0% at 95.3% |

By writer (round 2, K8 0.5/0.8): type-balanced 86.3% shown at 98.0%; personas 77.7% at 89.3%. Wrong answers by
cause (same rule): a detail misread 9, unsupported answered 7, wrong type 5.

What it says: round 2 is better than round 1 at every setting (cutoff 0.80: 9 fewer wrong, a point more shown), but
dev overstated both numbers: about 6 points of coverage and 1.5 of right-of-shown at the Apple rules. Nothing reaches
90-95% shown at 95%+ right on blind5; the persona writers are where it falls short, and on them a misread detail is
the biggest cause, not the classifier.
