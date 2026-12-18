# Chat engine (AskChat) measured in ask-eval, 2026-12-17

Numbers only: no question's or follow-up's words appear here. Run with the app's classifier folder (Money/AI/TypedAskModel),
Apple's model (`AppleQuestionModel`, Apple rescue on), learned wordings empty, typo fixer on. Commands:
`ask-eval chat --questions dev5.json|dev6.json`, `ask-eval followups --pairs Fixtures/followups1.json`,
`ask-eval phrasing --questions dev5.json --n 60`. Grade: the strict grade of `VersionsEval` (figures right, and the kind is
the question's `kind` or one in `kindAlso`). Only settled labels are counted unless a line says "all labels".
"Answered at once" is an answer or a question back (graded as its first choice), as typed Ask's own outcome is. Typed Ask's
numbers come from `typed.ask` on the same question in the same run.

## Gates

| Gate | Result | Pass |
| --- | --- | --- |
| Follow-ups right >= 95% (followups1, 223 later turns) | 53.8% (120/223); yes turns 37.2% (61/164), new turns 100% (59/59) | FAIL |
| Follow-ups right >= 95%, unseen (followups2, 215 later turns) | 92.6% (199/215); dev set (followups-dev1) 97.8% | FAIL on the unseen set, accepted |
| Guesses <= 30% of questions on dev6 | 20.4% (94/461 settled); 20.0% (96/480 all labels) | pass |
| Chat right-of-shown at once >= typed Ask's, same set | dev6: 95.0% vs 95.0% (229/241 both); dev5: 93.9% vs 93.9% (229/244 both) | n/a on fresh state: chat equals typed Ask by construction (nothing above to follow up, so only guesses differ) |

## chat, dev6 (461 settled questions)

- Answered at once: 52.3% (241/461) (answers 241, questions back 0)
- Guesses: 20.4% (94/461); can't answer: 26.5% (122/461); not matched: 0%; fixed reply: 0.9% (4/461)
- Right of shown: chat 95.0% (229/241); typed Ask 95.0% (229/241), shown 52.3%
- Guess lists, kind in the labels: 1st 52.1% (49/94), 2nd-3rd 16.0% (15/94), none 31.9% (30/94)
- Guess lists, strict (figures too): 1st 52.1% (49/94), 2nd-3rd 14.9% (14/94), none 33.0% (31/94)
- Time per chat turn: median 0.02 s, p95 0.04 s (typed Ask 0.01 s, 0.02 s)
- All 480 labels: answered at once 53.1% (255/480); guesses 20.0% (96/480); right of shown 94.5% (241/255), same for typed Ask

## chat, dev5 (353 settled questions)

- Answered at once: 69.1% (244/353) (answers 244, questions back 0)
- Guesses: 11.0% (39/353); can't answer: 17.8% (63/353); not matched: 0%; fixed reply: 2.0% (7/353)
- Right of shown: chat 93.9% (229/244); typed Ask 93.9% (229/244), shown 69.1%
- Guess lists, kind in the labels: 1st 56.4% (22/39), 2nd-3rd 15.4% (6/39), none 28.2% (11/39)
- Guess lists, strict: 1st 53.8% (21/39), 2nd-3rd 15.4% (6/39), none 30.8% (12/39)
- Time per chat turn: median 0.01 s, p95 0.03 s (typed Ask 0.01 s, 0.02 s)
- All 416 labels: answered at once 68.0% (283/416); guesses 13.0% (54/416); right of shown 88.7% (251/283), same for typed Ask

On both sets chat and typed Ask give the same answered-at-once turns (a fresh state has nothing to follow up, so guesses are
the only difference).

## follow-ups (followups1: 240 conversations, 220 with 2 turns, 20 with 3; held out, never tuned against)

- Conversations: turn 1 answered right in 205; skipped (turn 1 not answered right) 35; unreadable labels 0. Later turns measured: 223
- Right overall: 53.8% (120/223)
- Yes turns: 37.2% (61/164). Path taken: follow-up 62, confirm 0, new question 90, none 12 (no question above, or a fixed reply).
  Of the 62 that took the follow-up path, 61 were right (98.4%); the 90 that went down the new-question path ended as guesses 58,
  can't answer 14, answer 18, and none of them was right; the 12 with no path ended as guesses 7, can't answer 2, answer 3
- New turns: 100% (59/59) took the new-question path; of those, 45.8% (27/59) then answered their own label right (measured before a "none" label counted a decline as right, so it understates)
- By group (right): account 40.0% (6/15), bill 31.6% (6/19), chain 13.9% (5/36), months 12.5% (1/8), new 100% (59/59),
  period 62.5% (25/40), place 32.4% (11/34), two details 58.3% (7/12)
- Time per chat turn: median 0.03 s, p95 0.04 s

Conversation turns after a wrong follow-up check run on from the unconfirmed state, so a third turn compounds a second-turn error.

## friendly line (Apple, first 60 dev5 turns that get one: 35 can't answer, 25 guesses)

- Kept: 96.7% (58/60); dropped 2 (both for a new name or figure word in the line); none late (2 s deadline), none empty
- By turn: can't answer 100% (35/35), guesses 92.0% (23/25)
- Time per line: median 0.44 s, p95 0.54 s

## Follow-ups after the fix (followups-dev1, dev set: 240 conversations, written fresh for tuning)

- Conversations: turn 1 answered right in 212; skipped 28. Later turns measured: 231
- Right overall: before 48.9% (113/231), after the floor fix 69.7% (161/231), after the word rules 97.8% (226/231)
- Yes turns: before 31.4% (54/172), after 97.1% (167/172). Path taken, before: follow-up 52, confirm 2, new question 104, none 14;
  after: follow-up 76, confirm 91, new question 5, none 0
- New turns: before 100% (59/59), after 100% (59/59) took the new-question path
- By group (right), before to after: account 12.5% to 93.8% (15/16), bill 33.3% to 83.3% (15/18), chain 10.5% to 100% (38/38),
  months 50% to 100% (10/10), period 51.2% to 100% (41/41), place 28.6% to 100% (35/35), two details 42.9% to 92.9% (13/14), new 100% to 100%
- Steps: the guess floor (a guess of 10% or more no longer made a word-less message a question of its own) 48.9% to 69.7%;
  a classifier that is sure but only sees details ("October") no longer vetoes (the reply is asked first) 69.7% to 79.7%;
  shorthand spelled out, "one" and "than / versus" words, days that are not an account or money, a card after "paying" 79.7% to 97.8%
- Time per chat turn: median 0.02 s, p95 0.04 s
- Gate (dev set): right overall >= 95% pass; new turns >= 95% pass. A second unseen set is the final measure.
- chat, dev6 (461 settled): answered at once 52.3% (241/461), guesses 20.4% (94/461), right of shown 95.0% (229/241): unchanged
- chat, dev5 (353 settled): answered at once 69.1% (244/353), guesses 11.0% (39/353), right of shown 93.9% (229/244): unchanged

### Fix round 1 (followups-dev1, splits)

- Right overall 97.8% (226/231), yes 97.1% (167/172), new 100% (59/59): unchanged by the fixes (they close wrong-at-once cases the set doesn't contain)
- Turns that should build on the answer above (172): answered at once 76, right of answered at once 100% (76/76); asked first 91; became a new question 5
- Questions of their own (59): answered at once 59.3% (35/59), guesses 22.0% (13/59), asked "Same question...?" first 0% (0/59), declined 18.6% (11/59)
- By group (builds on above: at once / right of at once / asked first / became new): account 5/5/10/1, bill 6/6/9/3, chain 13/13/25/0,
  months 4/4/6/0, period 28/28/13/0, place 12/12/23/0, two details 8/8/5/1
- chat, dev6 and dev5: unchanged (52.3% (241/461), 20.4% (94/461), 95.0% (229/241); 69.1% (244/353), 11.0% (39/353), 93.9% (229/244)). These sets have no answer above, so they never reach the follow-up path; the splits above are the multi-turn measure


## Follow-ups, final measure (followups2: 240 conversations, written by a fresh writer, unseen until this one run; now spent)

Run once at a75d42c (the lists commits after it don't touch follow-ups): `ask-eval followups --pairs Fixtures/followups2.json`.

- Conversations: turn 1 answered right in 200; skipped 40. Later turns measured: 215
- Right overall: 92.6% (199/215). Below the dev set's 97.8%: the rules were written against followups-dev1
- Turns that should build on the answer above (153): right 91.5% (140/153). Answered at once 76, right of answered at once 98.7% (75/76);
  asked first 65 (every one asked the right question); became a new question 12 (a fresh answer or guesses, not a wrong figure)
- Questions of their own (62): right 95.2% (59/62). Answered at once 50.0% (31/62), guesses 16.1% (10/62),
  asked "Same question...?" first 1.6% (1/62), declined 32.3% (20/62)
- By group (right): account 88.2% (15/17), bill 100% (16/16), chain 96.7% (29/30), months 70.0% (7/10), new 94.9% (56/59),
  period 95.0% (38/40), place 90.6% (29/32), two details 81.8% (9/11)
- Path taken by the questions of their own (62), from the result rows: new question 59, fixed reply 2, asked first 1, answered at once on the follow-up path 0.
  None of them went down the follow-up path to a figure
- Asked back, of the later turns (215): 83 (38.6%): "Same question...?" checks 66 (30.7%), guesses 17 (7.9%)
- Gate: right overall >= 95% is missed on the unseen set (92.6%); it was met on the dev set (97.8%). Accepted as the measure; DECISIONS.md carries both numbers
- Time per chat turn: median 0.02 s, p95 0.04 s
- Not tuned against: a better number needs a new unseen set.
