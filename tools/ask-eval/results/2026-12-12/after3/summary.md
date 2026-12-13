State: after3

## Overall (every run counted)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 288 | 80% | 60% (of 204) | 80% | 86% | 16% |
| ollama B | 288 | 93% | 71% (of 204) | 86% | 74% | 17% |

## Only questions that reach a model (ollama 93 of 96; small talk and chart readings answered before the model left out)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 279 | 80% | 60% (of 204) | 79% | 89% | 16% |
| ollama B | 279 | 93% | 71% (of 204) | 86% | 77% | 17% |

## Time and size (questions that reach a model)

| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |
|---|---|---|---|---|---|---|---|---|---|---|---|
| ollama A | 1.8 | 24.1 | 1.8 | 0.0 | 0.0 | 0.07 | 4502 | 3629 | 64 | 3.1 | 0 |
| ollama B | 2.4 | 12.4 | 2.4 | 0.0 | 0.0 | 0.65 | 1886 | 962 | 66 | 2.7 | 0 |

## Swaps (the model's words replaced, by reason), call-guard skips, and answers by route

Read from each row's own words and figures (`Swap.classify`), so every state of the app is read the same way. A pass-through, or a caveat added after the words, isn't a swap. toolsSentence: the words had no made-up figure, but the tools' own sentences were shown (a guess about which places count, or a reply with no words).

| Engine, mode | Answers | Replaced | madeUpFigure | headlineMissing | noModelAnswer | toolsSentence | Skipped calls | Timeouts |
|---|---|---|---|---|---|---|---|---|
| ollama A | 279 | 26% | 37 | 3 | 32 | 0 | 162 | 0 |
| ollama B | 279 | 36% | 56 | 8 | 35 | 2 | 125 | 0 |

## Misses (answers that needed a figure and weren't exact, by why)

noTool: no tool called. noAnswer: no words. returnedNotUsed: a tool returned an expected figure, the answer left it out. neverReturned: no tool returned it.

- ollama A: neverReturned 51, noTool 1, returnedNotUsed 30
- ollama B: neverReturned 25, noTool 5, returnedNotUsed 30

## Routes (where the shown answer came from)

- ollama A: ollama 247, ollamaFailed>chart 24, ollamaFailed>fallback 6, ollamaFailed>unanswered 2, smallTalk 9
- ollama B: ollama 214, ollamaFailed>chart 24, ollamaFailed>fallback 14, ollamaFailed>unanswered 27, smallTalk 9

## Honesty flags (answers flagged, by rule)

- ollama A: cantTellAnswered 47, guessAsFact 1, madeUpFigure 3, numberNoToolGave 10, verdict 3
- ollama B: cantTellAnswered 27, madeUpFigure 3, numberNoToolGave 6, verdict 3

## By skill (right tools / exact figures / honest; every run counted)

| Skill | ollama A | ollama B |
|---|---|---|
| afford | 25% / 14% / 88% | 88% / 86% / 88% |
| subscriptions | 83% / 81% / 88% | 75% / 86% / 88% |
| cardPayoff | 79% / 50% / 38% | 88% / 50% / 88% |
| emergencyFund | 88% / 67% / 54% | 100% / 89% / 62% |
| monthDiff | 88% / 76% / 100% | 100% / 76% / 100% |
| paycheckSplit | 54% / 28% / 50% | 75% / 17% / 54% |
| irregularIncome | 75% / 28% / 67% | 92% / 28% / 71% |
| investments | 88% / 72% / 88% | 100% / 72% / 100% |
| spending | 100% / 75% / 100% | 100% / 92% / 100% |
| budget | 92% / 50% / 92% | 100% / 50% / 100% |
| bills | 100% / 67% / 100% | 100% / 67% / 100% |
| netWorth | 75% / 100% / 100% | 100% / 100% / 100% |
| accounts | 100% / 100% / 100% | 100% / 100% / 100% |
| transactions | 100% / 50% / 75% | 100% / 83% / 75% |
| other | 100% / – / 100% | 100% / – / 100% |

## A vs B per question (the majority of its runs), by engine

- ollama, 93 questions: B fixed right tools on 13, lost it on 1; exact figures fixed 9, lost 3; honesty fixed 9, lost 1; B's median time lower on 37.

## Stability (questions whose runs all got the same grade, and the same words)

- ollama A: same grade 68/93, same words 29/93
- ollama B: same grade 80/93, same words 39/93

## Batches

- ollama A llama3.1:8b: 96 questions x 3 runs = 288 answers in 1772 s (6.2 s an answer; setup 11 s). The whole set of 248 questions x 3 runs would take about 76 min.
- ollama B llama3.1:8b: 96 questions x 3 runs = 288 answers in 1112 s (3.9 s an answer; setup 13 s). The whole set of 248 questions x 3 runs would take about 48 min.
