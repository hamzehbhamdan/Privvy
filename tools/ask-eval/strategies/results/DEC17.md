# Dec 17: set 7, reading fixes, v10, pieces, blind7

**blind7, scored once (settled labels, 237 supported): the pick, v8 + BERT with Apple's layered check and the gate,
shows 65.0% of supported questions at 90.6% right (15 wrong).** dev6, where it was picked, said 69.5% at 97.3%. The
reading fixes do carry over: code alone gets 224 of blind7's 250 supported questions right under their labelled type,
207 before today. The classifier and the persona styles are what's left (section 5).

Set 7 was written and labelled on Dec 16 night (commit 446bc73): dev6 (480 questions, six personas, readable) and
blind7 (320, four other personas, sealed). Its labels come from two independent Claude labelers and two Claude
adjudicators (OpenAI wasn't used for this set).

"Shown" is the share of supported questions (labelled with a type) whose answer is shown; "right" is the share of
shown answers that are right (type and figures). Settled labels only (dev6 461 of 480, dev5 353 of 416).

## 1. Reading fixes from dev6 (commits 5bf1bd9 and fb0c72b)

dev6's causes (`causes.py`) showed code misreading questions whose type the classifier got right: names typed apart
or a letter off, a bill named by what it is, a feeling next to a figure taken as a judgment, a month of last year
read as this year's, the summer, the holidays, net worth "since" a month. Fixed in MoneyCore (`TypoFixer`,
`QuestionWords`, `Questions`); each commit lists them.

| Set | Labelled type now right | Lost |
|---|---|---|
| dev6 | +34 | 0 |
| dev5 | +1 | 0 |
| blind6 (spent; counts only) | +8 | 0 |

(Commits 5bf1bd9, fb0c72b, 1ed15f4 and 5468e96, in that order: +19, +10, +5 and 0 on dev6; the last one, last
weekend and half a year, changed only what Apple's answer check sees.)

MoneyCore's tests pass; four goldens changed on purpose and are noted in `TypedAskTests` and
`QuestionReadingTests.readSinceRound3`.

dev6 with all four (and Apple's checks redone for answers that changed):

| Setup | dev6 shown | right | wrong | dev5 shown | right | wrong |
|---|---|---|---|---|---|---|
| v8, layered .6/.7 + gate, old code | 62.9% | 93.6% | 15 | | | |
| v8, layered .6/.7 + gate | 67.3% | 96.0% | 10 | 93.3% | 96.1% | 10 |
| v8, layered .5/.95 + gate | 58.2% | 98.1% | 4 | 81.1% | 97.8% | 5 |
| v8 + BERT, cut .8 | 73.1% | 94.1% | 16 | 91.5% | 96.4% | 9 |
| v8 + BERT, layered .6/.7 + gate | 69.5% | 97.3% | 7 | 92.6% | 96.5% | 9 |
| v8 + BERT, layered .5/.95 + gate | 64.3% | 98.3% | 4 | 88.1% | 97.9% | 5 |

## 2. Pieces (not adopted)

`pieces.py`: when the whole message reads as "none" (or under .6), each sentence, and a second ask cut off (", and
how many …"), is classified alone; the surest piece's type stands in, code still reads the whole message, and
Apple's checks see the whole message. It applies to 27 dev6 questions and 2 on dev5.

| Setup (v8 + BERT) | dev6 shown | right | wrong |
|---|---|---|---|
| layered .6/.7 + gate | 68.4% | 97.2% | 7 |
| + pieces | 69.5% | 96.1% | 10 |
| + pieces, a piece's pick always checked by Apple | 68.4% | 97.2% | 7 |

(Measured before the last two reading commits.)

Pieces gains 4 right and 3 wrong; checked by Apple, it gains nothing. Not a finalist.

## 3. What dev6 still misses (v8 + BERT, layered .6/.7 + gate, after fb0c72b)

Of 383 supported (all labels): 258 shown right; not shown: 49 the classifier calls "none", 32 code misreads, 18
wrong first type, 15 Apple's check, 4 gate, 3 under the cutoff; shown wrong: 2 figures, 2 type. 3 of 97
unsupported answered. (1ed15f4 and 5468e96 then fixed 5 of the misreads and 2 of Apple's.)

Some of the "none" calls are the templates' policy, not the model's mistake: the labelers counted these as
answerable, the templates say "none":
- interest one account earned ("how much interest did my savings earn"): the app's income answer shows all
  interest, not one account's (55 "none" templates about interest);
- "if I cancel X, how much would I save in a year": the bill's yearly cost;
- a 401k's balance: three templates said "none" as if the app didn't track a 401k. Fixed (now `balance`), after
  v10 was trained.

## 4. v10: v8's templates plus u6-u9 (not adopted)

u6-u9 (written for the patterns dev6 missed, without its questions) were added to v8's templates, u5 left out, and
every part retrained: words, letters, the embedding head (52 minutes to embed 348,296 questions) and BERT (85
minutes on 87,637). Each part alone calls fewer supported dev6 questions "none" (words 64 to 56, letters 55 to 45),
but no mix does better than v8 + the overnight BERT, on dev6 or dev5:

| Setup, layered .6/.7 + gate | dev6 shown | right | wrong | dev5 shown | right | wrong |
|---|---|---|---|---|---|---|
| v8 + BERT | 69.5% | 97.3% | 7 | 92.6% | 96.5% | 9 |
| v10 (no BERT) | 67.6% | 95.2% | 12 | 93.0% | 96.1% | 10 |
| v10 + BERT (v8's) | 69.5% | 96.5% | 9 | 92.6% | 96.5% | 9 |
| v8 + BERT10 | 69.2% | 95.7% | 11 | 91.9% | 95.3% | 12 |
| v10 + BERT10 | 69.5% | 94.9% | 13 | 91.9% | 95.7% | 11 |
| v8 + both BERTs | 70.9% | 94.7% | 14 | 91.9% | 95.7% | 11 |

## 5. blind7, scored once

Finalists were written down first (`blind7-finalists.txt`, 14:41); blind7 was scored at the time in
`blind7-scored-at.txt`, with the code at 5468e96. Only ids and counts were read. Full output: `BLIND7.txt`.

| Setup | Settled: shown | right | wrong | All labels: shown | right | wrong |
|---|---|---|---|---|---|---|
| F1 v8 + BERT, layered .6/.7 + gate (the pick) | 65.0% | 90.6% | 15 | 65.6% | 89.9% | 17 |
| F2 v8 + BERT, layered .5/.95 + gate | 60.3% | 90.5% | 14 | 59.2% | 90.2% | 15 |
| F3 v8 + BERT, cut .8, no Apple | 68.4% | 87.4% | 21 | 68.0% | 87.4% | 22 |
| F4 v8, layered .6/.7 + gate | 65.0% | 91.1% | 14 | 64.0% | 90.9% | 15 |
| F5 v10 + BERT10, layered .6/.7 + gate | 68.4% | 89.9% | 17 | 68.8% | 89.3% | 19 |

F1's causes (all labels, 250 supported): 152 shown right; not shown: 36 the classifier calls "none", 18 code
misreads, 16 wrong first type, 9 Apple's check, 7 under the cutoff; shown wrong: 6 figures, 6 wrong type; 5 of 70
unsupported answered.

What it says:
- dev6 over-promised: 97.3% right there, 90.6% here. Its reading fixes were made from its own questions: there, the
  pick's wrong figures fell from 10 to 2 as they went in; blind7 still has 6, and 6 wrong types and 5 unsupported
  answered on top.
- BERT adds nothing on blind7 (F1 and F4 are level), and the stricter .5/.95 rule doesn't buy accuracy here (F2).
- Code alone gained 17 questions on blind7 (207 to 224 of 250): the reading fixes generalize, the persona styles'
  wrong types and "none" calls don't.
- For persona-style questions the 95%-right line is not met at any coverage tried; for the plainer dev5 it is
  (92.6% shown at 96.5%, .5/.95: 88.1% at 97.9%).
