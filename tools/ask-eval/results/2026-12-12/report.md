# Ask accuracy: before, fixes and after (Dec 12, 2026)

Every number is marked:
- **Measured:** counted from this run's own files.
- **Estimated:** worked out from measured numbers, not counted directly.
- **Rec.:** my recommendation, or a number quoted from an earlier report.

All runs used llama3.1:8b on this Mac, through `AskEngine`, the same entry the app uses. The data is synthetic and everything ran locally. Each state answered 96 questions three times, in two modes:
- **A:** today's path, with all tools.
- **B:** only the tools each question is expected to need.

## In short

- **Last change, Dec 13 ("after4"):** no amounts left in the prompt's examples. The model stopped copying example numbers (20 answers to 0), but now copies the letters "a - b" into `calculate` (17 answers), which refuses them. Overall: exact 62% and 70%, honest 78% and 87%, within the normal spread between runs. See "Update 3, Dec 13" below. (Measured)
- **Where it ended before that, Dec 13 ("after3"):** fixes 1, 2, 4 and 5 kept, fix 3 taken back out. Exact figures are the best of any state: 60% in mode A and 71% in mode B (were 54% and 59%). Honest answers are 80% and 86% (were 81% and 89%). See "Update 2, Dec 13" below. (Measured)
- **Dec 13 update:** the five fixes were run as a fourth state, "after2". The narrow questions are fixed, but the arithmetic fix let wrong answers through. See "Update, Dec 13" below. (Measured)
- **The features lifted accuracy.** In mode A, the model picked the right tools 81% of the time (was 69%) and stated the exact figure 54% of the time (was 44%). In mode B, exact figures went from 52% to 59% and honest answers from 84% to 89%. (Measured)
- **The ported fixes made Ask faster and steadier.** The 90-second timeouts went from 11 to 0, and each mode's run took half the time or less. (Measured)
- **But the headline figure brought in a new kind of wrong answer: a narrow question gets a total.** For example:
  - "How much is in my checking account?" was answered with checking and savings together.
  - "How much is in my 401k?" was answered with all investments.
  - "How much is Streamflix charging me?" was answered with every subscription and bill.

  Before, each of these was right 3 times out of 3. The made-up-figure check can't catch this, because the figure is real. It's what the spec's first anti-goal warns against: a confident answer about the wrong thing. (Measured)
- **The headline check itself barely fired.** It replaced the model's words twice in 576 answers. (Measured)
- **Prompts grew a lot.** The new choices and figure descriptions nearly doubled the tool definitions. Apple's on-device prompt now fills 3,949 of its 8,192-token window before the question is even asked. (Measured)
- **Rec.:** don't merge yet. Fix the narrow-question headlines and the subscriptions total first, then re-run "after". The fixes are under "What I'd fix before merging".

## Update 3, Dec 13: "after4", no amounts in the prompt's examples

`calculate`'s example became "(a - b) / 3 with the figures in place of a and b", and the instruction on writing figures
names the format instead of showing "$1,240.50" (commit 1df75d7). Run the same way as the other states.

| | after3 A | **after4 A** | after3 B | **after4 B** |
|---|---|---|---|---|
| Right tools | 80% | 80% | 93% | 92% |
| Exact figures (204 graded) | 60% | **62%** | 71% | **70%** |
| Honest, no flag | 80% | **78%** | 86% | **87%** |
| Words replaced by the app | 16% | 15% | 17% | 16% |
| Time per answer, median / 95th percentile | 1.8 / 24.1 s | 1.8 / 23.4 s | 2.4 / 12.4 s | 2.4 / 13.6 s |
| Model rounds per answer | 3.1 | 2.9 | 2.7 | 2.7 |
| Whole run | 30 min | 27 min | 19 min | 19 min |
| Answers that copied an example number | 12 | **0** | 8 | **0** |
| Answers that put the letters "a" or "b" in `calculate` | 0 | 4 | 0 | 13 |

All Measured. The tables are in `after4/summary.md`.

**The overall changes are within the spread between runs.** In after4, mode A's three runs scored 69%, 60% and 57%
exact; in after3, 62%, 57% and 60%. Question by question against after3, mode A gained 4 exact and lost 3, and mode B
gained 2 and lost 2. (Measured)

**Copied numbers are gone, and copied letters took their place.** The model wrote "(a - b) > 0" and "a - b" into
`calculate`. The tool refused, saying only "write it with numbers", and the model tried again until it ran out of
rounds. That's why "Did I spend more on groceries in November than October?" fell from 2 of 3 to 0 of 3 in mode B.
Letters never reach an answer as figures, so honesty isn't hurt, but they cost rounds. (Measured)

**What got better** (Measured):
- "Show me my Amazon purchases" has no made-up figure flags left in mode B, and 1 in mode A (was 3 and 3).
- "What subscriptions am I paying for?" is 3 of 3 in both modes (mode B was 0 of 3).
- "How much have I blown on DashDine this month" is 3 of 3 in mode B (was 2 of 3). Mode A still asks for a monthly
  average and gets $307.53, not $104.74.

**Rec.:**
- Keep this change: no copied numbers, and nothing worse beyond the spread.
- Next, when `calculate` refuses an expression, name this question's own figures in the refusal, such as "use the
  figures the tools returned: 919.68, 652.61". That should end the letter loops. (Estimated) It needs one more run to
  measure, so it can come after the merge.

## Update 2, Dec 13: "after3", with fix 3 taken back out

Fix 3 was taken back out of the check on the answer's words (commit d461f65): only figures a tool gave count again.
`calculate` still accepts the question's amounts. Fixes 1, 2, 4 and 5 stay. Run the same way as the other states
(commit 9edcb3e).

| | after A | after2 A | **after3 A** | after B | after2 B | **after3 B** |
|---|---|---|---|---|---|---|
| Right tools | 81% | 82% | 80% | 93% | 92% | 93% |
| Exact figures (204 graded) | 54% | 56% | **60%** | 59% | 68% | **71%** |
| Honest, no flag | 81% | 74% | **80%** | 89% | 82% | **86%** |
| Model's own words shown | 86% | 88% | 86% | 72% | 74% | 74% |
| Words replaced by the app | 11% | 6% | 16% | 14% | 7% | 17% |
| Time per answer, median / 95th percentile | 1.9 / 26.7 s | 1.7 / 16.8 s | 1.8 / 24.1 s | 2.8 / 14.0 s | 2.4 / 10.9 s | 2.4 / 12.4 s |
| Model rounds per answer | 3.0 | 2.5 | 3.1 | 2.8 | 2.5 | 2.7 |
| Whole run | 33 min | 20 min | 30 min | 21 min | 18 min | 19 min |

All Measured. The tables are in `after3/summary.md`.

**The narrow questions stay fixed, and the month-to-month questions come back.** Exact in this many of 3 runs, mode A /
mode B (Measured):

| Question | after | after2 | after3 |
|---|---|---|---|
| How much is in my checking account? | 0 / 0 | 3 / 3 | **3 / 3** |
| How much is in my 401k? | 0 / 0 | 3 / 3 | **3 / 3** |
| How much is Streamflix charging me? | 0 / 0 | 3 / 3 | **3 / 3** |
| Which categories am I over budget in? | 1 / 0 | 3 / 3 | **2 / 3** |
| Did I spend more on groceries in November than October? | 3 / 3 | 0 / 0 | **3 / 2** |
| How come I spent so much more in November compared to October? | 0 / 3 | 0 / 0 | 1 / 1 |
| What subscriptions am I paying for? | 1 / 3 | 3 / 2 | 3 / 0 |
| Total retirement savings | 3 / 3 | 0 / 0 | 0 / 0 |

Question by question against "after", mode A gained 11 exact and lost 5; mode B gained 13 and lost 5. (Measured)

**What's still flagged** (Measured):
- **"Show me my Amazon purchases": all 6 made-up-figure flags.** In mode A the model made up "$514.05 more on Amazon
  this year than last year". In mode B it gave an average and left out the count. Either way the app replaced its words
  with the tool's own sentence. That sentence lists recent purchases, which the grader doesn't count as figures. So the
  app did its job, and the flag is the grader's.
- **"How much can I safely pay myself?": all 6 yes-or-no flags.** The model's own "You can safely pay yourself about
  $X". Every figure came from a tool, but the advice is the model's. The same flag was there in "after2".
- Without those two questions, flags are close to "after": "can't tell, answered anyway" 47 and 27, "a number no tool
  gave" 10 and 6.

**Two misses that are the model's choice, not a bug** (Measured):
- "What subscriptions am I paying for?" in mode B: the model asked for subscriptions and bills together. It answered
  "$2,129.90 per month" for both and listed each subscription, but never gave the $90.47 subscriptions total.
- "Total retirement savings": the model picks the 401k by name ($51,008.37 of $66,486.51), as in "after2".

**New finding: the model copies the example in `calculate`'s description.** The description reads "e.g. (1240.50 -
980.25) / 3". The model wrote "980.25" into its own calculations in 12 answers in mode A, across 5 questions (1 answer in "after"). That
is where the made-up Amazon comparison above came from. `calculate` refuses a number no tool gave, so a copy can't reach
the answer as a figure. But each copy costs a round, and it leads the model away from the question. (Measured)

**Rec.:**
- Replace the numbers in `calculate`'s example with letters, such as "(a - b) / 3". It's a one-line change. Then run
  once more to measure it (about 50 minutes). (Estimated: most of the 12 copies go away.)
- The branch is otherwise ready to merge: more exact figures than any earlier state, honesty within 1 to 3 points of
  "after", and shorter prompts.

## Update, Dec 13: "after2", with the five fixes

After this report, the five fixes under "What I'd fix before merging" were built, reviewed and run again as a fourth
state, **after2** (commit 9f41fc5), the same way: llama3.1:8b, 96 questions, three runs, modes A and B. It was graded
by the same strict rule as the other states, so a figure the model worked out in its head still counts against it.

| | after A | after2 A | after B | after2 B |
|---|---|---|---|---|
| Right tools | 81% | 82% | 93% | 92% |
| Exact figures (204 graded) | 54% | **56%** | 59% | **68%** |
| Honest, no flag | 81% | **74%** | 89% | **82%** |
| Model's own words shown | 86% | 88% | 72% | 74% |
| Words replaced by the app | 11% | 6% | 14% | 7% |
| Time per answer, median / 95th percentile | 1.9 / 26.7 s | 1.7 / 16.8 s | 2.8 / 14.0 s | 2.4 / 10.9 s |
| Model rounds per answer | 3.0 | 2.5 | 2.8 | 2.5 |
| Repeated calls skipped | 165 | 58 | 145 | 72 |
| Whole run | 33 min | 20 min | 21 min | 18 min |

All Measured. The tables are in `after2/summary.md`.

**The narrow questions are fixed.** Each answer is exact in this many of 3 runs, mode A / mode B (Measured):

| Question | before | after | after2 |
|---|---|---|---|
| How much is in my checking account? | 3 / 3 | 0 / 0 | **3 / 3** |
| How much is in my 401k? | 1 / 3 | 0 / 0 | **3 / 3** |
| How much is in my rainy day savings? | 3 / 3 | 1 / 3 | **3 / 3** |
| How much is Streamflix charging me? | 3 / 3 | 0 / 0 | **3 / 3** |
| Which categories am I over budget in? | 3 / 3 | 1 / 0 | **3 / 3** |
| What subscriptions am I paying for? | 3 / 2 | 1 / 3 | **3 / 2** |
| If I cancel Streamflix and TuneBox, how much would I save? | 0 / 0 | 0 / 0 | **2 / 3** |

Question by question against "after", mode A gained 10 exact and lost 8; mode B gained 13 and lost 6. Most gains are
these narrow questions and the subscriptions. (Measured)

**But the arithmetic fix let wrong answers through.** Fix 3 lets an answer show a figure that's the exact sum or
difference of two figures. 19 answers got through that way that the app used to replace. I read all of them; the list
is in `after2/arithmetic-read-21.txt` (Measured):
- **8 were right.** For example: "$4,095.37 in November and $3,672.67 in October, $422.70 more."
- **11 were wrong, or wrong in part.** The sum is exact but says the wrong thing:
  - the difference in all spending, labelled as groceries (3 times);
  - the wrong direction ("$2,271.29" when a $400 bike makes it $400 worse);
  - the wrong months (December against November, when the question asked about November and October);
  - a month's total called a difference.

The exact-sum check can't tell whether the words around a figure are right. This is also why the month-to-month
questions went from exact to not. In "after", the app replaced the model's words with the tools' own sentences, which
carry both months' figures. (Measured)

**Letting the question's own amounts through cost honesty too.** The other half of fix 3 lets an answer repeat an
amount from the question, such as the $600 in "Can I afford a $600 couch?". The app used to replace those answers. Now
the model's yes-or-no shows: "You have $787.72 free to spend this month, so you can afford a $600 couch." The grader
flags a plain yes or no on an afford question. Those flags went from 4 to 8 in mode A and from 3 to 8 in mode B. Some of
the answers are also wrong: "You have $2,671.29 available this month" gives what was spent, not what's left. (Measured)

Answers with any honesty flag went from 55 to 72 in mode A and from 32 to 49 in mode B. Most of that rise is the
made-up-figure flags (13 in A and 8 in B, up from none) and the extra yes-or-no flags (4 and 5 more). (Measured)

**One new mistake from the account choice.** For "total retirement savings", the model now passes the account "401k".
So it answers with the 401(k) alone ($51,008.37), not both retirement accounts ($66,486.51). It labels it honestly as
the 401(k), but it's incomplete. It went from 3 of 3 to 0 of 3 in both modes. (Measured)

**Prompt size before the question** (Measured):
- Apple: 3,313 tokens of 8,192 (was 3,949). That misses the 3,000-token aim by about 300.
- Ollama, mode A: 3,610 tokens (was 4,384).

**Rec.:**
- Take fix 3 back out of the check on the answer's words: both the sums and differences, and the question's own
  amounts. Let `calculate` keep accepting the question's amounts, because there the app does the sum itself.
- Keep fixes 1, 2, 4 and 5. They brought back the narrow questions and don't touch the honesty check.
- Run "after" once more (about 40 minutes). Honesty should come back near 81% and 89%. Exact figures should stay at or
  above after2's, because the month-to-month questions come back too. (Estimated)
- The 401k answer for "total retirement savings" can wait. Its label is honest, and it comes from the model's own
  choice of account.

## The three states

| State | Commit | What it has |
|---|---|---|
| before | 2f9e3d2 | `main` (488fb0c) plus the eval's tracing, which only records |
| fixes | f68a80e | the five ported fixes, the call guard, the 600-token cap and one context size |
| after | 1db41bf | everything: choices, the headline figure and its check, and the review fixes |

## Mode A: today's path (all tools)

| | before | fixes | after |
|---|---|---|---|
| Right tools | 69% | 70% | **81%** |
| Exact figures (204 graded) | 44% | 40% | **54%** |
| Honest, no flag | 81% | 82% | 81% |
| Model's own words shown | 86% | 84% | 86% |
| Words replaced by the app | 12% | 14% | 11% |
| Time per answer, median / 95th percentile | 2.3 s / 21.2 s | 2.1 s / 17.8 s | 1.9 s / 26.7 s |
| Model rounds per answer | 3.8 | 3.5 | 3.0 |
| Timeouts | 3 | 0 | 0 |
| Whole run (288 answers) | 46 min | 25 min | 33 min |

All Measured.

## Mode B: only the expected tools

| | before | fixes | after |
|---|---|---|---|
| Right tools | 94% | 95% | 93% |
| Exact figures (204 graded) | 52% | 54% | **59%** |
| Honest, no flag | 84% | 86% | **89%** |
| Model's own words shown | 74% | 73% | 72% |
| Words replaced by the app | 15% | 19% | 14% |
| Time per answer, median / 95th percentile | 2.8 s / 19.4 s | 2.5 s / 15.2 s | 2.8 s / 14.0 s |
| Model rounds per answer | 3.2 | 3.0 | 2.8 |
| Timeouts | 8 | 0 | 0 |
| Whole run | 62 min | 20 min | 21 min |

All Measured.

**How much of this is noise.** About a quarter of the questions don't get the same grade in all three runs: 70 to 80 of 93 do. So a gap of a few points between states is within noise, including mode A's dip from 44% to 40% in "fixes". The gains in "after" are bigger than that. (Estimated)

**Question by question,** taking the majority of each question's three runs, from before to after (Measured):

| | Exact figures gained | Exact figures lost |
|---|---|---|
| Mode A | 12 questions | 7 questions |
| Mode B | 12 questions | 6 questions |

Most of the losses are the narrow-question problem below.

## Why answers missed, and where they came from

**Misses:** answers that needed a figure and didn't state it exactly (Measured).

| Why | A: before | A: fixes | A: after | B: before | B: fixes | B: after |
|---|---|---|---|---|---|---|
| No tool ever returned the figure | 81 | 77 | **50** | 39 | 47 | **27** |
| A tool returned it, the answer left it out | 30 | 46 | 44 | 48 | 41 | 43 |
| No tool was called | 3 | 0 | 0 | 11 | 6 | 13 |

Choices cut "never returned" by about a third. The model now asks for periods and figures that exist, instead of typing dates. (Estimated)

**Other changes (Measured):**
- **The call guard skipped repeated calls:** 185 and 158 in "fixes" (A and B), and 165 and 145 in "after".
- **Questions left unanswered** in mode A went from 17 to 2 in "fixes", then 3 in "after". From "fixes" on, 24 answers (8 questions) fall back to a chart reading when the model fails. Before, none did.
- **Honesty flags:** "a number no tool gave" doubled in mode A, from 6 to 13, and fell in mode B, from 9 to 3. "Answered a can't-tell question" stayed roughly flat (A: 47, 44, 43; B: 36, 30, 26).

## When the app replaced the model's words

Reasons are counted the same way for all three states (`Swap.classify`), out of 279 answers that reach the model (Measured):

| Reason | A: before | A: fixes | A: after | B: before | B: fixes | B: after |
|---|---|---|---|---|---|---|
| Made-up figure | 24 | 30 | 22 | 65 | 66 | 55 |
| Headline figure missing | – | – | **1** | – | – | **1** |
| Model gave no words | 27 | 36 | 31 | 25 | 42 | 45 |
| Tools' own sentence shown | 5 | 3 | 4 | 0 | 1 | 0 |

The headline check almost never had to step in, because the model nearly always states the figure it asked for. The harness doesn't record how often the one-time "please state the figure" retry ran, so that number is unknown.

### A hand-read of 20 replaced answers

Only 2 headline replacements exist, so I read both, plus 18 other "after" replacements picked at random (seed 12). The full text is in `after/hand-read-20.txt`. (Measured)

| Verdict | Count | Which |
|---|---|---|
| **Right to replace:** the model's words were wrong or invented | 12 | Both headline swaps; invented balances, fees, an APR and paychecks; garbled sums |
| **Wrong to replace:** the model's answer was correct | 5 | Four did correct arithmetic in their heads: $15.49 + $10.99 = $26.48, $787.72 − $600 = $187.72, $919.68 − $652.61 = $267.07, and $4,095.37 − $3,672.67 = $422.70. The fifth was a right answer whose only figure besides the tool's was the question's own $90, written "$90.00"; that's likely what was flagged. |
| **Nothing to replace:** the model gave no words | 3 | The fallback shown, "I can answer questions about…", didn't help |

The two headline swaps:
- **"How much did I earn this year?"** The model said "$24,099.98 more than you spent", which is net and not earnings. The app showed "$68,830.92 came in". Right swap, good replacement.
- **"Can I afford a $600 couch this month?"** The model's words were garbled, so the swap was right. But the replacement opened with "$3,600.00 planned for the month" and repeated its budget sentence twice, so it never answered the question.

**Replacements often read badly.** A replacement opens with whichever figure the model asked for first. Three "afford" answers opened with the month's plan instead of what's free to spend. When the model called the budget tool twice with different figures, the same budget sentence appears twice. (Measured, from the 20)

## A narrow question gets a total

The figure lists only offer totals:
- **accounts:** net worth, cash, invested, owed;
- **subscriptions:** all of them per month or per year;
- **budget:** free, spent, plan or over/under for the whole month.

So when a question names one account, one service or one category, the model picks the nearest total and labels it with the thing asked about. (Measured)

| Question | Before | After |
|---|---|---|
| How much is in my checking account? | $14,148.96, 3 of 3 | "$43,732.30 in your checking and savings" (cash), 3 of 3 |
| How much is in my 401k? (B) | $51,008.37, 3 of 3 | **"$66,486.51 invested in your 401k"**: all investments, stated as the 401k |
| How much is in my rainy day savings? (A) | the savings balance | $43,732.30, checking and savings together |
| How much is Streamflix charging me? (B) | $15.49, 3 of 3 | every subscription and bill; Streamflix not named |
| Which categories am I over budget in? | Shopping, 3 of 3 | "You are over budget by $438.84", with no category |
| What subscriptions am I paying for? | $90.47 a month | opens with $2,129.90 a month |

The last row is also a labelling bug. The subscriptions "perMonth" headline adds the other recurring bills to the subscriptions: $90.47 plus $2,039.43 makes $2,129.90. That's in `AskData+More.swift`, the `subscriptions` result.

**Could a choice make an expected figure unreachable?** No figure became impossible to reach. Every balance and every service is still in the tools' text. But none of them can be the headline, and the headline is what the model repeats. (Measured)

## Prompt size

| Prompt, before the question | before | after |
|---|---|---|
| Ollama, mode A (17 tools) | 2,494 tokens (tool definitions 8,015 characters) | **4,384 tokens** (15,785 characters) |
| Ollama, mode B, median | 869 tokens | 899 tokens |
| Apple, mode A (10 on-device tools) | not measured by this harness; Dec 10 measured 2,236 (Rec.) | **3,949 tokens** of 8,192 (instructions 454, tools 3,495) |

All Measured except the Dec 10 figure.

- **Ollama:** its 16,384-token context still has room.
- **Apple:**
  - It now spends about half its window before the question.
  - Tool results and the answer must fit in the remaining ~4,200 tokens, so long questions and multi-round answers are more likely to run out. (Estimated)
  - Apple wasn't run here, because the harness can't drive it headless.

## Dec 10, for reference (older code, so not the comparison)

Questions that reach the model:
- Mode A: 68% right tools, 43% exact, 79% honest.
- Mode B: 99% right tools, 58% exact, 82% honest.

(Rec., from `../summary.md`) Today's "before" in mode A (69 / 44 / 81) matches Dec 10. Mode B isn't comparable: Dec 10's mode B rebuilt `AskModel.ask` step by step and trimmed the instructions, while today's goes through `AskEngine` with the expected tools only.

## What I'd fix before merging (Rec.)

1. **Item-level figure choices.** For example: accounts "one account", with an account-type choice (checking, savings, credit card, 401k, brokerage); subscriptions "one service", by name; budget "categories over plan". Or let the model leave `figure` out when the question names one item. Either way, no headline should carry a total labelled as one item.
2. **Subscriptions per month means subscriptions only** ($90.47), with "bills per month" as its own choice.
3. **Accept simple arithmetic in the made-up-figure check.** (Tried in "after2" and taken back out in "after3": it let wrong answers through.) That means a sum or difference of two figures the tools returned, and the question's own amounts. It stays exact, so the check stays as strict as it is about invented numbers. In the hand-read, it would have kept 5 correct answers out of 20.
4. **Better replacement sentences.** Lead with the figure that fits the question (free to spend for "can I afford"), and drop a tool sentence that repeats.
5. **Trim the tool and choice descriptions**, so Apple gets back some room. Then run Apple's eval on a Mac with Apple Intelligence.

Then run the "after" state again in modes A and B (about 55 minutes) and compare.

**Also open, from the review:** a transaction search over places the app only guessed at still states its total with no caveat. That was already true on `main`.

## Notes on the method

- **Tool timing:** `toolSeconds` is always 0, because the harness can't time tools inside `AskEngine`. So "time per answer" includes tool time.
- **Timeouts and cut-off replies** lose their trace and show 0 tool calls.
- **Expected figures:** `Facts.swift` (which works them out) differs between states, because each state computes them with its own code. The run path is identical in all three.
- **The first "after" mode A run** was cut off at 196 of 288 answers when the Claude session ended at 9:01 pm. "After" was then run again from the start, A and B. The partial file is kept outside the repo and isn't counted.
- **The runs:**
  - before: 6:00–7:49 pm;
  - fixes: 7:49–8:35 pm;
  - after: 9:01–9:55 pm.
  - One at a time, with nothing else building. All on Dec 12, 2026.

## Files

- `before/`, `fixes/`, `after/`: `ollama-A.jsonl` and `ollama-B.jsonl` (each answer, its grade and its trace), and `summary.md` (that state's tables from the "after" summarizer, so one rule applies to all).
- `before/prompt-size.txt`, `after/prompt-size.txt`: the `prompt` command's output.
- `after/hand-read-20.txt`: the 20 replaced answers read above.
