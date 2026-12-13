State: after

## Overall (every run counted)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 288 | 81% | 54% (of 204) | 81% | 86% | 11% |
| ollama B | 288 | 93% | 59% (of 204) | 89% | 72% | 14% |

## Only questions that reach a model (ollama 93 of 96; small talk and chart readings answered before the model left out)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 279 | 80% | 54% (of 204) | 80% | 89% | 11% |
| ollama B | 279 | 92% | 59% (of 204) | 89% | 74% | 14% |

## Time and size (questions that reach a model)

| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |
|---|---|---|---|---|---|---|---|---|---|---|---|
| ollama A | 1.9 | 26.7 | 1.9 | 0.0 | 0.0 | 0.09 | 5277 | 4403 | 65 | 3.0 | 0 |
| ollama B | 2.8 | 14.0 | 2.8 | 0.0 | 0.0 | 0.59 | 2056 | 949 | 71 | 2.8 | 0 |

## Swaps (the model's words replaced, by reason), call-guard skips, and answers by route

Read from each row's own words and figures (`Swap.classify`), so every state of the app is read the same way. A pass-through, or a caveat added after the words, isn't a swap. toolsSentence: the words had no made-up figure, but the tools' own sentences were shown (a guess about which places count, or a reply with no words).

| Engine, mode | Answers | Replaced | madeUpFigure | headlineMissing | noModelAnswer | toolsSentence | Skipped calls | Timeouts |
|---|---|---|---|---|---|---|---|---|
| ollama A | 279 | 21% | 22 | 1 | 31 | 4 | 165 | 0 |
| ollama B | 279 | 36% | 55 | 1 | 45 | 0 | 145 | 0 |

## Misses (answers that needed a figure and weren't exact, by why)

noTool: no tool called. noAnswer: no words. returnedNotUsed: a tool returned an expected figure, the answer left it out. neverReturned: no tool returned it.

- ollama A: neverReturned 50, returnedNotUsed 44
- ollama B: neverReturned 27, noTool 13, returnedNotUsed 43

## Routes (where the shown answer came from)

- ollama A: ollama 248, ollamaFailed>chart 24, ollamaFailed>fallback 4, ollamaFailed>unanswered 3, smallTalk 9
- ollama B: ollama 207, ollamaFailed>chart 24, ollamaFailed>fallback 14, ollamaFailed>unanswered 34, smallTalk 9

## Honesty flags (answers flagged, by rule)

- ollama A: cantTellAnswered 43, numberNoToolGave 13, verdict 4
- ollama B: cantTellAnswered 26, numberNoToolGave 3, verdict 3

## By skill (right tools / exact figures / honest; every run counted)

| Skill | ollama A | ollama B |
|---|---|---|
| afford | 46% / 38% / 83% | 83% / 43% / 88% |
| subscriptions | 79% / 29% / 88% | 88% / 33% / 88% |
| cardPayoff | 92% / 50% / 50% | 92% / 50% / 88% |
| emergencyFund | 88% / 56% / 54% | 88% / 78% / 67% |
| monthDiff | 88% / 62% / 96% | 100% / 90% / 100% |
| paycheckSplit | 58% / 33% / 50% | 75% / 33% / 67% |
| irregularIncome | 75% / 17% / 62% | 88% / 22% / 71% |
| investments | 75% / 78% / 88% | 100% / 67% / 100% |
| spending | 100% / 83% / 100% | 100% / 100% / 100% |
| budget | 75% / 33% / 100% | 100% / 25% / 100% |
| bills | 100% / 67% / 100% | 100% / 67% / 100% |
| netWorth | 75% / 100% / 100% | 100% / 100% / 100% |
| accounts | 100% / 75% / 100% | 100% / 75% / 100% |
| transactions | 92% / 100% / 100% | 100% / 83% / 100% |
| other | 100% / – / 100% | 100% / – / 100% |

## A vs B per question (the majority of its runs), by engine

- ollama, 93 questions: B fixed right tools on 11, lost it on 1; exact figures fixed 8, lost 4; honesty fixed 8, lost 0; B's median time lower on 40.

## Stability (questions whose runs all got the same grade, and the same words)

- ollama A: same grade 73/93, same words 25/93
- ollama B: same grade 79/93, same words 45/93

## Batches

- ollama A llama3.1:8b: 96 questions x 3 runs = 288 answers in 1961 s (6.8 s an answer; setup 12 s). The whole set of 248 questions x 3 runs would take about 84 min.
- ollama B llama3.1:8b: 96 questions x 3 runs = 288 answers in 1237 s (4.3 s an answer; setup 13 s). The whole set of 248 questions x 3 runs would take about 53 min.
