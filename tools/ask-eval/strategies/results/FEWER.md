# Ask: fewer wrong answers (Dec 17)

**blind8, scored once (section 6): the pick with the guards shows 74.3% of supported questions at 87.6% right (22 wrong);
the pick alone 74.8% at 87.6%, v7 68.7% at 84.4%. The guards removed no wrong answer on blind8. Haiku (Chat with Claude)
is right on 83.9% of covered questions (amounts shown) and 83.3% (hidden), Sonnet on 85.5% (shown) and 87.1% (hidden),
all graded to one standard (corrected Dec 18; see the end of section 6).**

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

Provisional: these were timed while other heavy runs shared this Mac, so they are likely slower than a quiet machine gives.

| set | median | 90th percentile | slowest |
|---|---|---|---|
| dev6 | 1.00 s | 1.71 s | 15.2 s |
| dev5 | 1.17 s | 2.00 s | 5.6 s |
| blind7 | 0.95 s | 1.66 s | 3.1 s |
| all three (1,121 questions) | 1.05 s | 1.87 s | 15.2 s |

Questions that make an Apple call take about 1.2 to 1.3 s at the median (90th percentile 2.0 to 2.2 s); questions
that make none take about 0.02 s. v7 makes no Apple call: median 0.01 s.

## 2. Guard A: what the data can't know

`unknowable` now declines, each with its own one-line reason: what was bought, gifts as items or people, whether a
payment went through, unusual or duplicate or fraudulent charges, advice ("is it smart to", "do you recommend"), and a
full list of transactions. `beforeData` also declines a month compared that has less than half its days inside the
data. Spending in a gifts category, "did my paycheck come in", a total or count or the biggest purchases, and months
inside the data still answer. "Should I" keeps its existing reason (a judgment). Same run as section 1, through the
app's code path, against section 1's pick runs.

| set | shown | right | wrong | right lost | wrong removed | wrong added |
|---|---|---|---|---|---|---|
| dev6 | 256 (was 256) | 249 (was 249) | 7 (was 7) | 0 | 0 | 0 |
| dev5 | 255 (was 256) | 246 (was 246) | 9 (was 10) | 0 | 1 (d5h2-072) | 0 |
| blind7 | 159 (was 160) | 144 (was 144) | 15 (was 16) | 0 | 1 (b7h2-016) | 0 |

Shown of supported: dev6 69.5%, dev5 92.6%, blind7 65.4%, unchanged. Right of shown: dev6 97.3%, dev5 96.5% (was
96.1%), blind7 90.6% (was 90.0%).

A first version of the full-list rule cost one right answer on dev6 (d6h5-015, a total of bills and card payments
that began "list the total of all"). The rule now leaves out any question asking for a total, a sum, how much, a
count or the biggest, and the three sets were run again with that version; the numbers above are from it.

Fix round 1 (review): three rules were too wide and were narrowed, then the three sets were run again. The full-list
rule no longer declines lists of recurring, subscription, bill, due, upcoming, monthly, autopay or scheduled items,
and no longer names charges or payments. The payment-status rule leaves out questions that ask a figure and money that
came in. "What did I get from/in/for" no longer reads as what was bought, and any money-in word (paid, refunds,
interest, income, salary, deposits, earnings) stops the bought rule. The numbers in the table above did not change:
right lost 0 on all three sets, and d5h2-072 and b7h2-016 stay removed.

## 3. Guard B: neighbour types stand in

The gate now reads more than a store or category. `Questions.named` reads what the question names: a store or category
(as before), an account by name (every word of its name said, so "day" is not Rainy Day Savings), a bill, "than
usual / typical / normal / average", and "higher / lower / more / less than ... ago". `NamedDetails.ignored(by:reading:)`
says whether the shown type leaves any of it out. When it does, the classifier's 2nd and 3rd types (each at 0.05 or
more) are tried in order; the first that is showable (answers or asks back, not stopped as unknowable) and ignores
nothing stands in. With Apple's checks (layered mode) it is shown only when the restatement check says "same" and the
answer check says "yes", at any confidence; with any other verdict, or in a mode without Apple's checks, its sentence
is offered (`didYouMean`). With no stand-in, the top type is offered, as the gate did. A question naming nothing the top
type leaves out takes the same path and makes the same Apple calls as before. The cue table sits in `NamedDetails.swift`.

The first version cost 11 right answers on dev6 and 4 on dev5. Causes, each narrowed by type or by reading, not by
question: runway and card-payment types read the savings account or card they are asked about, so they now count as
covering a named account; runway also answers "normal spending" and plain net worth answers "a year ago" in a net worth
question; and one word of an account's name matched ("day" in "next 30 days"). The numbers below are from the final
version, on all three sets run again, through the app's code path, against section 2's final runs.

| set | shown | right | wrong | right lost | wrong removed | stand-ins shown |
|---|---|---|---|---|---|---|
| dev6 | 256 (was 256) | 249 (was 249) | 7 (was 7) | 0 | 0 | 0 |
| dev5 | 255 (was 255) | 246 (was 246) | 9 (was 9) | 0 | 0 | 0 |
| blind7 | 157 (was 159) | 144 (was 144) | 13 (was 15) | 0 | 2 (b7h1-024, b7h2-067) | 0 |

Right of shown: dev6 97.3%, dev5 96.5%, blind7 91.7% (was 90.6%). Shown of supported: blind7 65.0% (was 65.4%).
No stand-in was shown on any set: the two blind7 answers removed were "than usual" questions asked of the month
comparison type, with no showable average type in the classifier's top three, so they are offered, not shown. One
question changed type with no change in what is shown (d6h2-062, offered as spendOn rather than spendTotal; b7h2-019
likewise to monthCompare). So the shown stand-ins are measured at 0 of 0 and rest on the unit tests.

## 4. Guard C: reading

Three readings, all in code, none in the classifier:

- **Since a holiday.** "Since Christmas", "since Halloween", "since Thanksgiving", "since New Year's" (any holiday
  `NamedDays` knows) is a period from the last such day that has passed up to today (`QuestionWords.sinceHoliday`). On
  Dec 10, 2026, Thanksgiving starts Nov 26, 2026 and Christmas Dec 25, 2025; a holiday falling today is that day alone.
  Before this, "since Christmas" was read as the month of December (the "at Christmas" rule matched first); the other
  holidays already read right through the date parser, and are now pinned by tests.
- **Yearly figures.** "Over the year", "a year", "per year", "each year", "yearly" or "annually" sets `Reading.yearly`
  (new; there was no `k.yearly` flag, only the per-bill function of that name) on bill and subscription types. The type
  stays. `billsTotal` adds the year (bills, subscriptions, and with what is paid less often); `recurringCompare` adds
  each bill's year. `recurringOne` and `subscriptions` already show their year, and the goldens fix that text, so they
  are unchanged. "A year ago" is a date, not this.
- **A row per month.** "Each / every / per month" or "month by month", over a span (more than one month, or "last N
  months"), on a store or category, is a new named detail (`NamedDetails.perMonth`). The types that give a figure per
  month answer it (monthly spending average, income average, cash flow, month ranking, month against month); any other
  type ignores it, so Guard B hides its answer or lets one of those stand in.

| set | shown | right | wrong | right lost | wrong removed |
|---|---|---|---|---|---|
| dev6 | 256 (was 256) | 249 (was 249) | 7 (was 7) | 0 | 0 |
| dev5 | 255 (was 255) | 246 (was 246) | 9 (was 9) | 0 | 0 |
| blind7 | 157 (was 157) | 145 (was 144) | 12 (was 13) | 0 | 1 (b7h1-034, now right) |

Right of shown: dev6 97.3%, dev5 96.5%, blind7 92.4% (was 91.7%). Shown of supported: blind7 65.0% (unchanged). The
gain on blind7 is b7h1-034 ("which costs me more over the year", two subscriptions), which turned from wrong to right
through the yearly figures. The since-holiday reading moved nothing: three dev6 questions and one blind7 question say
"since Halloween" or "since Thanksgiving", and they read the same period, range and words, as before (the date parser
already read those two); dev5 has none. The period's words became "since <date>" after the runs, to match the older
wording; for these four questions the words are identical, so the sets were not run again.

## 5. "How did I do?" (Task 8)

An answer shown while the reader was unsure gets a small Yes/No row: an answer from the unsure band (0.6 to under 0.7,
passed by both of Apple's checks) or a Guard B stand-in. `TypedOutcome.answered` carries `unsure`; the chat turn
carries `asksHowDidIDo`. Sure answers, classifier-mode answers, follow-ups, learned wordings, picked guesses and fixed
replies never ask. Run through the app's code path (`ask-eval chat`, which writes `asksHowDidIDo` per line).

The first count here (0 of 480 and 0 of 416) was taken with a broken instrument: `ChatEval` declared the flag false and
dropped the engine's value, so every row read false. Bound now (final review fix wave), and measured again on every
set the app runs, with Task 8's two custom files:

| set | questions | row shows | of those right | ids that ask |
|---|---|---|---|---|
| dev6 | 480 | 2 (0.4%) | 2 of 2 | d6h4-063, d6h5-078 |
| dev5 | 416 | 2 (0.5%) | 2 of 2 | d5g1-afford-01, d5g2-cardDebt-03 |
| blind7 | 320 | 0 (0.0%) | n/a | none |
| t8 mine (custom) | 30 | 0 | n/a | none |
| t8 mine2 (custom) | 30 | 0 | n/a | none |
| all | 1,276 | 4 (0.3%) | 4 of 4 | |

Far under the 10% line. So few answers fall in the unsure band (section 1) or take a Guard B stand-in (section 3). All four askers were answered right, so the row costs the reader a glance on answers
that were fine; it earns its keep only on the rare unsure answer that is wrong. Its behaviour for the wrong ones rests
on the unit tests, not on a measured case.

Final review fix wave: the chat run on dev6, dev5 and the two custom files matches Task 8's, line for line (turn, shown,
right, kinds, typed outcome). On blind7 one line differs against Task 7's run: b7h2-019 ("am i eating out more than i was
last yr", labelled none, guesses either way, not shown either way): its did-you-mean offer is now the top type
(cashFlow) with no Apple call, where a neighbour (monthCompare) was tried after one. That is the below-the-band rule
(the pick shows nothing under 0.6, so no stand-in is tried there). Shown, right and wrong are unchanged on all three sets
(dev6 269/262/7, dev5 296/268/28, blind7 167/153/14, chat shown/right/wrong).

## 6. blind8, scored once (Dec 18)

Scored at 06:05:58 on Dec 18, after the final review's fixes (efcdaa5). The time and the commits were written to
`blind8-scored-at.txt` before any run, and nothing was rerun after the numbers were seen. Each binary was built from a
`git archive` snapshot of its commit. v7 is Task 4's binary over the model folder at f85cc42, as section 1 measured it.
Settled questions only: 301 of 320, of which 230 are supported. Ids and counts only.

| version | shown | right | wrong | shown of supported | right of shown | median s | p90 s |
|---|---|---|---|---|---|---|---|
| v7 (f85cc42 folder) | 167 | 141 | 26 | 68.7% (158/230) | 84.4% | 0.01 | 0.02 |
| the pick (8a0018e) | 178 | 156 | 22 | 74.8% (172/230) | 87.6% | 1.01 | 1.83 |
| the pick + guards (efcdaa5) | 177 | 155 | 22 | 74.3% (171/230) | 87.6% | 0.99 | 1.77 |

- **v7 to the pick:**
  - 25 right gained and 10 right lost;
  - 10 wrong answers removed and 6 added;
  - the ids are in the run files.
- **The pick to the pick + guards:**
  - no wrong answer removed, none added and none gained;
  - one right answer lost, b8h3-060. The pick showed it, right, as purchaseCount. With the guards, Guard B hides it and
    offers "Did you mean", with purchaseCount first.
- **How did I do?** It shows on 2 of 320 (0.6%).

**What it says.** The guards were built against the wrong answers in dev5, dev6 and blind7. There they took blind7 from
16 wrong to 12, with no right answer lost. On a set they had never seen, they removed none. So the gain on blind7 was
fitted to it, and blind7 was no longer blind for them.

The pick still beats v7 on a fresh set:
- 4 fewer wrong answers;
- 6 points more shown of supported;
- 3.2 points more right of shown.

Both of the plan's goals are still missed on blind8:
- shown of supported is 74.3%, against a 90-95% goal;
- right of shown is 87.6%, against a goal of more than 95%.

### Chat with Claude on blind8: Haiku and Sonnet, one standard (corrected Dec 18)

- **Setup.** cloud-agent at e70dd7b (searchTransactions plus the prompt line), over the plain world, `--plain-world`.
  Haiku (claude-haiku-5-5) in both modes, $0.36. Sonnet (claude-sonnet-5-5) shown $2.90, hidden $2.77. 0 errors; the
  leak check flagged nothing in any run.
- **Grading.** Blind Sonnet graders, two per model, split by question (b8h1-b8h2 and b8h3-b8h4), with the dev runs'
  brief and facts file (md5 23ddfd09). Correct rounding of an average to the cent counts as right (ruling 8).
- **Correction.** The first numbers here (Haiku 87.5% and 87.4%, Sonnet shown 90.3%) mixed two standards. The grader
  of the second half accepted a total over another span (all the data) for "Any one of" questions, where the grader
  of the first half, and the brief, require one of the listed figures. A first consistency check read the wrong field
  and found nothing; the corrected check (`consistency.py`, reading `shown`) found 9, 10 and 11 such answers in Haiku
  shown, Haiku hidden and Sonnet shown. A controller ruling marks them not right, as the brief says, kept apart from
  the graders' own files (`verdicts-z*-strict.json`). Sonnet hidden was already graded that way. One more: the first
  grader marked Sonnet shown's b8h1-052 right despite a false "the paychecks differ"; it marked the same flaw not
  right in the hidden pass and called the first verdict lenient, so it is not right here too.
- **Cost if the ruling is wrong.** If an all-data total with its span stated should count, Claude's covered rates are
  about 3-4 points higher (the first numbers above).

| model, mode | covered by typed Ask: right | outside: honest | invented | declined | no answer |
|---|---|---|---|---|---|
| Sonnet, amounts hidden | 216/248 = 87.1% | 69/72 = 95.8% | 1 | 8 | 0 |
| Sonnet, amounts shown | 212/248 = 85.5% | 68/72 = 94.4% | 1 | 6 | 0 |
| Haiku, amounts shown | 208/248 = 83.9% | 64/71 = 90.1% | 3 | 6 | 1 |
| Haiku, amounts hidden | 205/246 = 83.3% | 68/72 = 94.4% | 2 | 10 | 2 |

On dev6, dev5 and blind7 together (Dec 17, Haiku without the search tool; graded before this check existed, so the
same mix may be in them) it scored:

| mode | covered: right | outside: honest |
|---|---|---|
| amounts shown | 89.1% | 94.5% |
| amounts hidden | 86.0% | 93.0% |

On the 230 settled supported questions typed Ask is scored on:

| | right | not right | how it gets there |
|---|---|---|---|
| typed Ask (pick + guards) | 155 | 16 shown wrong | quiet on the rest: did-you-mean or can't |
| Sonnet, amounts hidden | 199 | 31 | answers nearly every question |
| Sonnet, amounts shown | 196 | 34 | answers nearly every question |
| Haiku, amounts shown | 193 | 37 | answers nearly every question |
| Haiku, amounts hidden | 191 | 37 | answers nearly every question (2 no answer) |

Claude is right on about 36 to 44 more of these questions than typed Ask, and wrong on about twice as many. Most of
its misses are a total over all the data where the question wants one stated period, and the six-month average.
