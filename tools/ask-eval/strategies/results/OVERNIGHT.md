# Overnight comparison (Dec 16-17)

Every model part trained so far, every way of putting them together, and every showing rule, scored offline on dev5
(settled labels, without the 10 questions v8's templates near-copied: 344 questions, 261 supported). Picked on dev
only; blind5 is scored once with round 2's finalists (fixed before this), and a fresh sealed blind6 gives the
overnight winner its number. Tools: `overnight.py` (the search), `overnight_final.py` (blind6), and three new
`ask-eval` modes: `grade-all` (every question under every type, code only), `probs` (every type's confidence from a
model folder, read as the app reads it) and `checks` (Apple's three checks for chosen pairs).

Checks of the tools: the Python average of v8's three parts matches the app's (`AveragedClassifier`) to 1e-12 with
the same first type on every question; `grade-all` agrees with the strategies run's code grades on all 1,233 shared
(question, type) pairs; a plain 0.80 cutoff reproduces round 2's numbers.

How a rule is judged: supported questions shown, and right of shown, with a 95% interval (Wilson). Because the search
looks at hundreds of settings, the best dev number is optimistic; **nested** is the honest number for a whole search:
dev split in five (each writer spread over the five), the search run on four fifths and its pick scored on the fifth.

## Results (dev5, leak-free settled)

| Rule | Supported shown | Right of shown | Wrong | Apple calls/q |
|---|---|---|---|---|
| v8 as is, cutoff 0.80 (round 2) | 88.9% | 95.0% (91.5-97.1) | 12 | 0 |
| v8, Apple layered lo 0.6 hi 0.7 | 93.1% | 95.2% | 12 | 0.79 |
| v8, layered 0.6/0.7 + unused-detail gate | 92.7% | 96.0% (92.7-97.8) | 10 | 0.79 |
| letter pieces (c8) alone, layered 0.5/0.7 + gate | 93.9% | 96.4% (93.3-98.1) | 9 | 0.78 |
| search over all v8-part mixes, layered + gate, nested | 92.7% | 96.4% (93.2-98.1) | 9 | 0.77 |

What didn't help (nested, best of each family): reweighting v8's parts with a cutoff (89.3% / 93.4%); adding v7's
parts (88.1% / 94.6%); agreement votes between parts (86.2% / 93.6%); plain instead of geometric averaging with a
cutoff (90.0% / 93.9%); Create ML BERT (`kind-bert`) in the mix (89.3% / 94.2%); a gate on the chance of "none"
(trades shown for right about one for one). Each single part alone at 0.80: the letter pieces are the best part
(c8: 93.5% shown, 94.9% right; first type agrees with the label on 91.3%, the words model 88.4%, the head 82.8%).

The **unused-detail gate** (code only): when the spending reader finds a category or store in the question and the
shown type reads none, the answer would leave out part of what was asked, so it isn't shown. On dev it stops 2 wrong
answers and 1 right one.

Where the rest go wrong: mostly questions the app can't answer, read confidently as a near type (a month ranking or
comparison of one category, a savings goal, a future month, a list of every transaction, what a charge is for).
Apple's answer check says "yes" to all of them. By writer, the persona writers (h) are much harder than the
type-balanced ones (g): d5h1 73% shown at 92.9%, d5h2 93% at 87.5%, against 94-99% at 98% for g.

More that didn't help: two more letter-piece models on fresh fills (seeds 2 and 3; they were generated after u5.tsv
landed, so they're on v9's templates), alone or bagged with c8 or v8
(every mix under layered + gate ends at the same 9 wrong on dev: the classifier mix has topped out); an "unused time"
gate (a time named that the shown type records no detail for): several types use a time without recording it, so it
stops 32 right answers for 3 wrong. The 9 that survive every mix: 5 questions the app can't answer (a whole past year,
a month comparison by category, what a charge is for, a trip in a future month, every purchase listed), 2 close types
(owed vs due, balances vs investments) and 2 misread details (a named year a ranking ignored, a three-way comparison).

## blind6: the finalists, scored once (Dec 16, 22:20)

blind6 is new tonight: 726 questions by six writers (three type-balanced: two Claude, one GPT-5.5; three personas: a
shift worker by GPT, a homeowner saver by Claude, someone new to the app by GPT), sealed and never read. Labels: GPT-5.5
and Claude Opus label independently; GPT labelled 14 of 16 batches, and a second, independent
Claude labeler took GPT's place on the last 54 questions, and two independent Claude adjudicators settled the 167
disputes (699 settled, 27 not). The finalists and the pick were fixed on dev and committed (120606c, 8b6ba1c) before
scoring. Full output: `BLIND6-overnight.txt`. Settled labels (699 questions, 545 supported):

| Rule | Supported shown | Right of shown | Wrong | Personas (h): shown / right | Dev said |
|---|---|---|---|---|---|
| v8, cutoff 0.80 (today's round 2) | 74.9% | 91.1% (88.0-93.5) | 37 | 61.2% / 82.3% | 88.9% / 95.0% |
| v8, cutoff 0.80 + gate (no Apple) | 73.9% | 91.5% (88.4-93.8) | 35 | 60.8% / 82.8% | 88.5% / 95.4% |
| **v8, Apple layered 0.6/0.7 + gate** | **76.0%** | **94.0% (91.3-95.9)** | **25** | 63.0% / 88.4% | 92.7% / 96.0% |
| v8, Apple layered 0.5/0.95 + gate | 66.6% | 95.1% (92.4-96.9) | 18 | 50.7% / 90.7% | 76.7% / 97.2% |
| v9, Apple layered 0.6/0.7 + gate | 72.7% | 94.5% (91.8-96.3) | 22 | 59.0% / 89.8% | 92.0% / 96.3% |
| v9, cutoff 0.80 + gate | 71.2% | 91.4% (88.3-93.8) | 34 | 57.3% / 82.6% | 90.8% / 95.1% |
| dev's pick: letter pieces alone, layered 0.5/0.7 + gate | 76.7% | 92.7% (89.8-94.8) | 31 | 65.2% / 87.6% | 93.9% / 96.4% |
| letter-piece bag, layered 0.5/0.7 + gate | 76.1% | 92.6% | 31 | 65.2% / 87.5% | 93.1% / 96.4% |

(The "all labels" rows are in the output file; there, 20 pairs for the 27 unsettled questions had no Apple check,
because the pairs were listed from the settled questions only.)

What blind6 says:
- Dev's pick lost: the letter-piece model's edge on dev was noise (three seeds of it already spanned the gap on dev).
  The rule that holds up best is **v8 with Apple's layered check and the unused-detail gate**: against today's v8 at
  0.80, 12 fewer wrong answers (25 vs 37) and a point more shown. v9 is close (3 fewer wrong, 3 points less shown).
- Nothing reaches 90-95% shown at 95%+ right. Type-balanced writers do (v8 layered: 85.2% shown at 97.0%); the
  persona writers don't (63.0% at 88.4%), and blind6's personas are much harder than dev's two.
- Where the persona questions are lost (v8 layered, 227 supported): the classifier says "none" 28, no type's code gives
  the labelled answer 23 (reading), a wrong type 14, Apple's check fails 13, under the cutoff 4, the gate 2. Wrong ones:
  a detail misread 7, wrong type 6, unsupported answered 4. Mixing models moves none of the first two, which are most
  of the gap: what's left is the classifier's recall on natural phrasing and the reading code, measured on a dev set
  whose personas are as varied as real people's (dev5's two personas lose only 5 this way).

## Model variants trained tonight (dev5 leak-free settled, after blind6; information for the next round)

All on v8's templates, 6 questions each unless noted, Create ML, Apple frameworks only:

| Part | First type agrees | cutoff 0.80: shown / right / wrong | layered 0.6/0.7 + gate |
|---|---|---|---|
| BERT transfer (words, placeholders) | 86.3% | 91.2% / 92.0% / 20 | 89.7% / 94.6% / 13 |
| dynamic embedding | 82.6% | 91.6% / 89.1% / 28 | 89.3% / 92.6% / 18 |
| static embedding | 82.6% | 87.4% / 90.0% / 24 | 86.6% / 94.0% / 14 |
| letter pieces, 6 a template | 90.4% | 93.5% / 95.2% / 12 | 92.3% / 96.7% / 8 |
| v8 + BERT part (four parts) | 91.3% | 91.2% / 96.3% / 9 | 92.3% / 96.3% / 9 |
| v8 + dynamic part | 89.2% | 92.3% / 93.7% / 16 | 90.4% / 95.9% / 10 |

v8 with the BERT part added is the best no-Apple rule seen on dev (9 wrong at 0.80, against v8's 12), but that's
within dev's noise; it's carried into the dev6 comparison, not decided here. (The 48-a-template runs were stopped: the
generator's "skipped template" check is quadratic and would have taken hours.)
