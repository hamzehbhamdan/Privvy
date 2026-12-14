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

## Round 2: general fixes, then a third set (same day)

The owner said "Yes, fix and test". Before any fix, a helper who never saw the code or results wrote a third set of
105 questions (heldout2.json, frozen in 4eaf23b). Then general fixes, tuned on both earlier sets (6cb871a):
two or more things named (bills, stores, categories, accounts), what-ifs (paying from an account, a pay cut, months
of a payment, share of net worth), periods read in every skill, a can't-tell sentence for judgments, reasons,
usage and sync times, and typos of the person's own names. The rule for Apple's check was also fixed on the old
held-out set before the run (1af096a). Then one run on the third set.

| Right skill given | First set (tuned) | Held-out 1 (tuned in round 2) | Held-out 2 (new) |
|---|---|---|---|
| Code answer right | 100% | 100% (was 66%) | **62%** |

| Held-out 2, 105 new questions | Shown | Right of shown | Wrong, no warning | Flagged | Asked back |
|---|---|---|---|---|---|
| Right skill given (ceiling) | 100% | 62% | 38% | | |
| Code router and Apple agree, else ask | 50% | 53% | 24% | | 50% |
| ...with Apple's check | 22% | 74% | 6% | 29% | 50% |
| Right skill given, with Apple's check | 38% | 90% | 4% | 62% | |

Picking the skill on held-out 2 (103 questions that aren't small talk): Apple 80 right, code router 53.

### Why the 40 held-out 2 answers missed (with the right skill)

| Why | How many | Examples |
|---|---|---|
| A question the app can't answer, answered with figures and no "I can't" | 12 | "Is there a cheaper plan for my Streamflix?", "accont nubmer for my chekcing", "who did I Venmo last week" |
| A kind of question no handler covers, or a known one worded differently | 11 | "What's the priciest subscription I have?", "What was my cheapest month this year?", "ntworth highst this mnth" |
| A what-if or sum not covered | 9 | "how much more is in savings than checking", "If I add $10,000 to my IRA, what do my investments total?" |
| Two things named; code answered one | 8 | "Did I keep more of my pay in October or November?", "retirment accounts vs checkng" |

These are the same kinds as round 1, and round 2 fixed those kinds. But each new set words them differently
or combines them in new ways, so code written from examples covers the examples and little else. Two
independent new sets agree: code-written answers are right about 62 to 66% of the time on questions they weren't
written from.

### What this says

- "Apple picks, code answers" doesn't reach 95% on new questions, and another round of fixes wouldn't either: each
  round reaches 100% on what it has seen and stays near 62% on what it hasn't.
- Apple is the stronger part: it picks the skill better (78% against 51%), and as a checker it holds wrong answers
  shown without a warning to about 4% when the skill is right. But it flags most right answers too, so only about a
  third get a plain answer.
- What could still work is narrower: Ask answers only the question types it supports, shown as suggestions, and
  says "I can't answer that yet" to everything else. That would be measured by how often a shown answer is right,
  with coverage reported next to it.
