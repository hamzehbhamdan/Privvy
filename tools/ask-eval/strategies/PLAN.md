# Typed Ask with more models: strategies, combinations and how they're judged (Dec 16)

The owner asked for more model-based ways to understand a question than word lists, "several strategies and several
combinations", tested, with an overall design that makes sense. He suggested embeddings with vector search to find
the right question and hand it to a model, and liked a trained tagger. Labels come from Gemini, OpenAI and Claude
(he doesn't label these sets).

## What the final run says (9ca29dd, before this round)

Version 3 (v7 classifier, cutoff 0.80, code reads details) met the goal on guided4 (95.8% right of shown, 84.1% of
supported shown) but not on heldout4, the general questions (82.7% right of shown, 64.6% of supported shown). Its 47
wrong answers across both: 17 unsupported questions answered by a close type ("Do I really need both Streamflix and
TuneBox?" as a bill comparison), 20 details read wrong (mostly periods: "this yr", "past thirty days", "over the last
year" as 2025; "rent" as the Household category), 10 wrong types. In nearly all of them, the sentence the app shows
for what it answered ("How much did I spend on Household over the last 12 months?") visibly differs from the
question. So this round adds a part that checks exactly that, and aims the tagger and Apple at details, not only at
the type.

## The one idea behind every combination

Models understand the question; code works out the answer. A model may choose the type, find the details and pick
from the person's own lists. It never writes a figure, a date range or a name that isn't in their data: code turns
its choices into exact numbers, as today. Every model output is checked by something independent before a figure is
shown (another model, code, or a score), because a small model slips on details and the bar is the whole answer.

What this round changes is **understanding** (which type, which details), inside the 36 types and the answer code
that exists, so every combination is graded end to end on the same figures. Going beyond 36 types (a general
"form" the model fills, for date-to-date spending, 12-month sums and the like) is the next step, once the best
understanding layer is known; it's in his wish list and C's report.

## The parts

| Part | What it is | Model? | Runs on |
|---|---|---|---|
| **C** classifier | v7: words + letters + meaning models, combined score (today) | trained, Create ML + contextual embedding | every device |
| **R** retrieval | every template question (14,068, names as placeholders) embedded on device; the nearest ones to the question, with their types and details | on-device embedding + vector search | every device |
| **T** tagger | Create ML word tagger trained on filled-in templates: marks the period, store, category, account, amount, month and count words | trained, Create ML | every device |
| **W** code reader | today's word lists and date reader (`QuestionWords`) | no | every device |
| **A** Apple's model | given the question, the nearest template questions with their types (from R) and the candidate types (from C and R), it picks the type and fills the details from the person's own lists, with guided generation | Apple's on-device model | Apple Intelligence devices |
| **V** verifier | does the app's restatement ask what the question asks? Apple's model answers same or different, and what differs (type, period, place, account, amount). A cheap form compares the two by embedding, against how close the nearest template came | Apple's model; on-device embedding | Apple Intelligence devices; the embedding form everywhere |

R's uses: examples for A (the "hand it to the model" step); nearness, how close the question comes to any supported
template compared with the nearest unsupported one (a guard against close-but-unsupported questions, the biggest
miss on heldout4); and a better "did you mean": the nearest supported question instead of a generic one. Not as a
type vote: the Dec 15 overnight run measured nearest-neighbour types at 81.8% against the trained head's 93-95%
(kind-classifier/experiments/OVERNIGHT-REPORT.md), so a vote would mostly add noise.

## The combinations

Each is a full typed Ask: fixed replies first, then the parts below, then the same answer code.

| Name | Type from | Details from | Shown when | Tests |
|---|---|---|---|---|
| K0 | C | W | C's score >= 0.80 | today (v7), the baseline |
| K1 | C | W | C's score >= cutoff, and R's nearness passes | does nearness catch close-but-unsupported questions |
| K2 | as K1 | W, checked by T: every detail T finds must be one the reading used | K1's rule, and nothing left unread | a trained tagger as a guard |
| K3 | as K1 or K2 | as K1 or K2 | their rule, and the embedding verifier passes | a verifier with no Apple |
| K4 | C | W | C sure, and Apple's verifier says same | Apple only as a verifier: it can only remove answers |
| K5 | C; below the cutoff, A picks from C's and R's candidates, with R's nearest examples | W | C sure or A's pick, and Apple's verifier says same | Apple as a rescue, handed the retrieval, then checked |
| K6 | as K5 | W; what T finds and W didn't read, A rewrites into the app's own words for code to read ("last 30 days", a store from the person's list) | as K5 | Apple for details too |
| K7 | the best of K1-K6 | | a small gate trained on dev's signals (scores, votes, agreements, the verifier), cross-validated | a learned show/hide decision instead of one cutoff |

Without Apple Intelligence a device runs the best of K0-K3, so both winners are reported. Each Apple call is timed;
a combination that adds more than about 2 s to a typical question says so.

## The data

Never trained or tuned on: guided*, heldout*, agent-blind* (all used up or sealed). Templates are training data.

- **dev5** (about 420): tune and choose on it. Half type-balanced (3 per type + close unsupported ones), half
  general questions written without the type list.
- **blind5** (about 720): sealed until the finalists are fixed, scored once. Same mix, larger.
- Writers: fresh Claude helpers plus GPT-5.5 and Gemini, so the questions aren't all from the family that wrote the
  templates. Each reads only its brief, the 36 types (type-balanced only), the demo world's facts, the figure keys
  and the owner's labelling rules. New personas and styles, not guided4's.
- Labels: Gemini 3.1 Pro, GPT-5.5 and Claude (Opus helpers) each label every question in full (type, other fair
  types, figure keys), from his rules. A label stands when two agree on the type and on the figure values (keys
  are compared by the amounts `ask-eval expect` gives them); the rest go to GPT-5.5 at high effort with all three
  answers. Keys `expect` can't read are dropped.
- Label noise is counted, not hidden: after scoring, every wrong answer of a finalist gets a second look (GPT-5.5
  and a Claude helper), applied to every finalist's wrong answers alike.

## Changes made while building, before any dev score was seen

- **Labels.** Gemini wasn't used, so GPT-5.5 and Claude Opus label every question, and
  GPT-5.5 and a Claude helper wrote Gemini's share of the questions. A label stands when both labelers agree on the
  type and the figure values. A dispute goes to two adjudicators, GPT-5.5 (high) and Claude Opus, each seeing the
  labels unnamed and shuffled (one labeler is GPT). Where the adjudicators agree the label is settled. Where they
  don't, GPT's adjudicator's label is kept and marked `labelSettled: false`; results are given on all questions and
  on the settled ones.
- **R.** The templates are 24,974 filled questions (12,590 templates, two fills each, 2,840 unsupported), not
  14,068 placeholders, so names and periods look like real questions. Both embeddings are standardized per dimension
  over the pool before cosine: averaged contextual vectors otherwise all sit about 0.95 apart, and the nearest
  neighbours were noise (seen on the 49 explainer questions, which belong to no test set).
- **A's details** are a check, not only a rewrite. Apple copies the words it read as the period, the place and the
  account, and picks the matching option from the person's lists. Code then reads Apple's words and Apple's option.
  If both read the same, they agree. If code reads them differently, they disagree, and that is a signal against
  showing the answer. If code can't read Apple's words at all, Apple's option replaces them in a rewritten question,
  which is read and graded as K6.
- **V's Apple instruction** says that where a question names no period, store or account, the app picking one is
  fine, and so is giving more than asked ("this month and this year"). On the explainer questions it had flagged a
  plain "how much did I spend at Fieldstone Foods?" for that.
- **More combinations** in the same families: KF (K0, with Apple's details checked: no field the type uses
  disagrees), K4band (Apple's verifier asked only between two confidence levels; above the upper one the answer is
  shown, below the lower one it isn't), K5F and K6F (K5 and K6 with the field check), and two forms of K7: K7 gates
  with signals that need no Apple, K7A adds Apple's verdict, pick and field check. K7's dev numbers are 5-fold (each
  question scored by a model fit on the other four fifths); for blind5 it is fit on all of dev.
- **Apple's answers are cached** by call and input (temperature 0 gives the same answer each time), so a run after
  a label change asks Apple nothing new. A failed call (the guardrail refused one of the 49) isn't cached and counts
  as no answer.
- Measured on the 49 explainer questions: the classifier, retrieval and code take under 0.1 s; Apple's pick about
  0.5 s, its details about 1.2 s, its verifier about 1.2 s per restatement.

## Added after the first dev look (dev is for this; blind5 untouched)

- **Two Apple checks that fail opposite ways.** The restatement check (same or different) is strict. On dev at
  cutoff 0.80, "same" was right 102 times of 104, but it called 136 of 238 right answers "different", often with
  nonsense ("period" for "is my savings bigger than my checking"). A second check hands Apple the app's actual answer
  and asks whether it gives what was asked (yes, partly, no). It is lenient: "yes" on 234 of 238 right answers and
  on 28 of 39 wrong ones, while its "no" was truly wrong 11 times of 15. The embedding similarity of question and
  restatement separated right from wrong barely (AUC 0.56-0.58), so K3 is reported but not leaned on.
- **K8, layered.** A sure classifier pick (at `hi` and up) is shown unless the lenient answer check says no. An
  unsure one (between `lo` and `hi`) is shown only if the strict check says same (and the answer check passes),
  with R's nearness guard as an option. About one Apple call per question.
- **Labels.** Wrong answers cluster where the labelers disagreed. GPT, as labeler and adjudicator, calls a store
  question with no period ("how much at greenleaf market") unsupported, and Claude's adjudicator calls it spendOn
  with any common window. Those splits are unsettled by the rule above, so the winner is chosen on settled
  questions, with all questions reported too.

## How the winner is picked (fixed before any run)

On dev5, among combinations whose right-of-shown is at least 97% (margin over the 95% bar), the one that shows
the most supported questions; ties go to fewer Apple calls, then faster. Same rule for the no-Apple winner. Then the
finalists (the winner, the no-Apple winner, K0) run once on blind5, and that's the number reported. Also reported:
coverage of all questions, wrong answers with their causes, median and slowest time per question, Apple calls per
question.

## Order and guardrails

1. Writers and labels (no Apple, no rebuild while the final guided4/heldout4 run uses this checkout).
2. Build R, T and A as separate pieces behind the eval's new modes; the app doesn't change until the owner picks.
3. Dev runs for every combination; then the blind run.

Apple's model is only called after the final run has finished. Only Apple frameworks ship; nothing is downloaded.
Disk is checked before training (stop below 1.5 GB).

## Round 2: toward 90-95% of supported questions shown (written before the dev rerun)

The owner's new bar: of the questions the app can answer, show 90-95%, with more than 95% of what's shown right. Round
1's best (K8) showed 70% at 97.4% on settled dev. The dev misses fell in four groups, and each gets a general fix
(none copies a dev or blind question):

1. **Reading** (MoneyCore). `TypoFixer.readable` runs before the typo fixer, for code only: numbers in words as
   digits ("a four hundred dollar", "two hundred and fifty bucks", "twenty twenty five"), amounts in digits with
   "$" ("500 dollars", "5k", "3 grand"), names typed apart or run together as the name ("dash dine" is DashDine),
   and shorthand (MTD, acct, pmt, txns, bal, avg, mo, 1Y, "last-month", "year-to-date"). `amount` reads a bare
   number after "over", "above", "than", "exceeding", "at least"; `monthsSpan` reads "the past 3 full months" and
   number words one to twelve. "Set an alert" and "remind me" are turned away as actions the app can't take.
2. **Classifier v8** (tools/kind-classifier): four new template authors (u1-u4) written from general patterns:
   supported questions said as a check or a judgment ("do we still pay for {bill}", "is {category} bad this
   month"), spreadsheet shorthand, the confused pairs written to show their difference, and people who don't know
   what the app can do, each with "none" templates of the same shapes. Same recipe as v7 otherwise.
3. **A date-aware check of the answer** (V3, `match`): round 1's strict check saw only the restated question, without
   today's date, so "last month" against "in November" or a named card against "my cards" read as different (it
   called 136 of 238 right answers different). `match` sees today's date, the question, the restatement and the
   answer, and says same or different.
4. **A chooser for close calls** (K9): when the classifier's top pick is unsure, or its top is "none" without much
   confidence, the first two types are each checked and the first that passes is shown. The harness now runs the
   checks on the classifier's second type too.

Combinations: K8 and K9 with `match`, `matchOrSame`, `same` or `both` as the strict check and `answers`,
`answersPartly` or `match` as the lenient one. The pick rule is unchanged (at least 97% right of shown on settled
dev, then the most supported shown, then fewer Apple calls), and a finalist list is fixed from the dev results
before blind5 is scored. blind5 stays sealed until then; its round-1 run (v7, round-1 reading) is scored at the same
time, as the before.
