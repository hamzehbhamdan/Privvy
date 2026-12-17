# Strategies round: dev5 results and the finalists (Dec 16)

Written before blind5 is run; the finalists below are fixed. Plan and every part: `../PLAN.md`.

## Data and labels

- dev5: 416 questions (105 unsupported) from four writers: two type-balanced (a Claude helper and GPT-5.5) and two
  general, written without the type list (GPT-5.5, a Claude helper). blind5: 726 (185 unsupported), six writers,
  sealed: only ids and counts have been printed.
- Labels: GPT-5.5 and Claude Opus label every question. 867 of 1,142 labels agree in type and figure values; the
  275 others went to two adjudicators (GPT-5.5 high, Claude Opus) who saw the labels unnamed. They agreed on 107;
  the 168 they didn't are kept with GPT's adjudication and marked unsettled. dev5: 353 settled (83 unsupported).
  Gemini, the planned third labeler, wasn't used.
- Cost: $1.58 writing, $8.26 GPT labelling, $8.66 GPT adjudication: $18.50 in all. Claude's share ran
  as Claude helpers.
- The winner is chosen on settled questions; all questions are reported too. The main source of unsettled labels
  is systematic: GPT calls a store question with no period ("how much at greenleaf market") unsupported, and
  Claude calls it spending at that store, any common window being fine.

## What each part showed (dev5, the classifier's pick at 0.80, 277 shown, 39 wrong)

How well each signal separates right from wrong answers (AUC; 0.5 is no better than chance):

| Signal | AUC | Signal | AUC |
|---|---|---|---|
| classifier confidence | 0.73 | top-two margin | 0.73 |
| R nearness, contextual | 0.67 | R nearness, sentence | 0.68 |
| R: share of the 10 nearest with the same type (sentence) | 0.72 | R: share of "none" among the 10 nearest | 0.63-0.65 |
| V embedding: question vs restatement | 0.56-0.58 | T tagger: no detail left unread | 0.55 |
| A: Apple's pick agrees | 0.62 | A: Apple's details don't disagree | 0.54 |
| V: Apple's restatement check says same | 0.69 | | |

The two Apple checks fail in opposite ways:

- Restatement check (same or different): strict. "Same" 102 right and 2 wrong. "Different" 136 right and 37 wrong.
- Answer check (does the answer give what was asked: yes, partly or no): lenient. "Yes" 234 right and 28 wrong.
  "No" 4 right and 11 wrong. It never said partly.

That led to K8: a sure pick is checked by the lenient check, an unsure one by the strict check.

Apple's guardrail refused 11 of 410 picks and 2 of 389 restatement checks ("may contain sensitive content");
they count as no answer.

## Every family's best (settled dev5; the full frontier is in `dev5-frontier-settled.txt`)

661 combinations were scored on dev, so the best of them is flattered by the choosing; blind5 is the check.

| Combination | Right of shown (95% range) | Supported shown | Wrong | Apple calls per question |
|---|---|---|---|---|
| K0 cut 0.80 (today, v3) | 90.8% (86.4-93.8) | 83.3% | 22 | 0 |
| K0 cut 0.95 | 93.2% (89.0-95.9) | 73.7% | 14 | 0 |
| K1 cut 0.95, contextual nearness >= +0.05, none share <= 0.5 | 95.1% (91.0-97.4) | 66.3% | 9 | 0 |
| K2 cut 0.90 (tagger guard) | 94.7% (90.5-97.1) | 67.4% | 10 | 0 |
| K3 cut 0.70, sentence similarity >= 0.6 (no-Apple rule winner) | 97.7% (88.2-99.6) | 15.9% | 1 | 0 |
| K7 learned gate, no Apple, 0.75 | 90.1% (85.6-93.3) | 80.7% | 23 | 0 |
| K4band 0.3-0.98, restatement check | 96.5% (92.9-98.3) | 71.9% | 7 | 0.23 |
| K7A learned gate with Apple, 0.85 | 95.2% (91.4-97.4) | 75.6% | 10 | about 3 |
| **K8 lo 0.3, hi 0.90** | 95.0% (91.2-97.2) | 78.1% | 11 | 0.85 |
| **K8 lo 0.3, hi 0.98 (rule winner)** | **97.4% (94.1-98.9)** | **70.4%** | **5** | 0.96 |

On all 416 dev questions (unsettled labels included):

| Combination | Right of shown | Supported shown |
|---|---|---|
| K0 cut 0.80 | 85.9% | 82.0% |
| K8 hi 0.98 | 94.5% | 67.5% |
| K8 hi 0.90 | 91.1% | 75.6% |

Didn't earn a place:
- K5 and K6 (Apple picks the type below the cutoff, then is checked) show little, because the strict check
  rejects most of what they rescue.
- KF (Apple's details as a guard) adds little: Apple must pick from fixed options and picks wrong ones.
- K7 (a learned gate) is no better than the simple layered rule.

Time added by Apple:
- K8 hi 0.98: median 1.4 s per question, slowest tenth 2.6 s or more, worst 5.5 s.
- K8 hi 0.90: median 1.25 s.
- The classifier, retrieval and code take under 0.1 s.

## Finalists for blind5 (fixed now)

1. **K8 lo 0.3, hi 0.98, upper check answers, band check same**: the rule's winner with Apple (ties went to
   fewer Apple calls).
2. **K8 lo 0.3, hi 0.90, same checks**: the same design at the goal's coverage, reported beside it.
3. **K1 cut 0.95, contextual nearness >= +0.05, none share <= 0.5**: the best no-Apple combination at 95% or more
   on dev. The rule's own no-Apple pick (K3, 15.9% shown) is also scored, but it shows too little to use.
4. **K0 cut 0.80**: today's typed Ask, as the baseline.

Each is reported on blind5's settled questions and on all of them, with the 95% range, coverage, wrong answers
with their causes, Apple calls and seconds.

## Disclosure

The labelers' and one adjudicator's reports to me paraphrased some disputed questions, among them 7 blind5 ids.
Nothing in the strategies was changed after reading them: the answer check and K8 came from dev's numbers.
