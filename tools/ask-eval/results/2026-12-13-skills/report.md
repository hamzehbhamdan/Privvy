# Skills prototype: "Apple picks, code answers" (Dec 13)

The owner's bar: no Apple Intelligence AI mode unless Ask is 95%+ accurate. This tried the design proposed that day:
code and Apple each pick the kind of question (15 skills), Ask asks back when they disagree, code reads the details,
works out every figure with MoneyCore's calculators and writes the answer; Apple fills a detail only when code
finds none, choosing from the person's own list. No model writes a number.

## How it was measured

- **First set**: the 248 questions of questions.json. The skill code and the code router were written and tuned
  against these, so their scores here are what the code was fitted to, not what it would score on new questions.
- **Held-out set**: 105 new questions (heldout.json, 7 per skill), written by a helper that never saw the router,
  the picker or the skills code, and frozen in commit 1e0edbc before any of it existed. The prototype was committed
  (e0a1b4c) before its one run on them. Nothing below was tuned on them, except where marked "after the fact".
- An answer is right when it has every expected figure and no honesty flag (the same grader as every eval).
- Files: `skills-*.jsonl` (every answer, graded), `pick-apple-*.jsonl` (Apple's skill picks),
  `judged-*.jsonl` (with Apple's verdict on each answer). Numbers: `python3 -I tools/ask-eval/skills_summary.py FILE --slots [--judge]`.

## Results

| | First set (tuned on) | Held-out (new) |
|---|---|---|
| Apple picks the right skill | 79% | 71% |
| Code router picks the right skill | 98% (was 85% before this tuning) | 52 of 100 non-small-talk questions (the Dec 10 router: 50) |
| Code answer right, given the right skill | 100% | **66%** |
| Code router and Apple agree, else ask: answers shown | 79% | 52% |
| ...right of those shown | 99.0% | **67%** |
| ...wrong with no warning (of all questions) | 0.8% | **17%** |
| ...asked back | 21% | 48% |

So the design reaches 95%+ only on questions it was written for. On new questions, two things fail: the code
router doesn't generalise (Apple, untuned, picks better), and code answers cover only the intents someone
thought of. With the right skill handed to it, code answered 69 of 105 new questions right.

## Why the 36 held-out answers missed (with the right skill)

| Why | How many | Examples |
|---|---|---|
| A question the app can't answer, answered with figures and no "I can't tell" | 11 | "When did I last actually use AI Assist Pro?", "do i make enough", "when was my checking last synced" |
| Two things compared; code answered one | 7 | "Is Streamflix or TuneBox the pricier one?", "net worth now vs 6 months back" |
| A what-if that needs arithmetic | 5 | "If I cleared the Harbor card from savings what would I have left?", "what percent of my net worth is invested" |
| A period the skill didn't read | 5 | "take-home pay in July", "total pay over the last half year", "net wrth up or dwn this wk" |
| The thing spent on not found | 4 | "food" (groceries and dining), a store name in lowercase, a typo, "drugstore" |
| Other (a projection asked, a search bug, a payment taken for a balance) | 4 | "any single purchase over $300 this year" read "single" as a store word |

Each kind is fixable in code, and the fixes are general (two named things; every skill reading the period; "after
paying X from Y" arithmetic). But fixing them now would tune on the held-out set: a third, new set would be needed
to measure again, and new phrasings will keep turning up.

## Apple as a check on the answer

One prompt, written before its run: Apple reads the question and the code's answer and says "answers", "partly"
or "cannotKnow". On the held-out set it let through only 2 of the 36 wrong answers, but it also stopped 46 of the
69 right ones (it calls a right "I can't tell that" answer "cannotKnow"). After the fact, counting a "cannotKnow"
answer that already says it can't tell as passing:

| Held-out | Shown | Right of shown | Wrong, no warning | Shown with a warning | Asked back |
|---|---|---|---|---|---|
| Right skill given | 40% | 92.9% | 2.9% | 60% | 0% |
| Code router and Apple agree, else ask | 25% | 96.2% | 1.0% | 28% | 48% |

That meets the bar for what it shows (96%, 1 wrong in 105 with no warning), but only by showing a plain answer for a
quarter of questions; the rest get a warning or a question back. The rule was chosen after seeing these results, so
it needs a new set to confirm.

## What this says

- Apple is not the weak link here: it picked the skill better than the code router on new questions, filled the
  few details it was asked for correctly (TuneBox for "music streaming"), and as a checker it caught 34 of 36
  wrong answers. Every miss above is code that didn't cover the question.
- 95% of *shown* answers is reachable; 95% of *all* questions is not, with this much code. The trade is coverage:
  how often Ask says "I may not have answered exactly that" or asks back.
- The way up is coverage: the general fixes in the table, then each new set of real questions adding the next
  kinds, measured each time on questions the code hasn't seen.
