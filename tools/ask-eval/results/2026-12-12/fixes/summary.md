State: fixes

## Overall (every run counted)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 288 | 70% | 40% (of 204) | 82% | 84% | 14% |
| ollama B | 288 | 95% | 54% (of 204) | 86% | 73% | 19% |

## Only questions that reach a model (ollama 93 of 96; small talk and chart readings answered before the model left out)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 279 | 70% | 40% (of 204) | 82% | 87% | 14% |
| ollama B | 279 | 95% | 54% (of 204) | 85% | 75% | 19% |

## Time and size (questions that reach a model)

| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |
|---|---|---|---|---|---|---|---|---|---|---|---|
| ollama A | 2.1 | 17.8 | 2.1 | 0.0 | 0.0 | 0.07 | 3534 | 2513 | 71 | 3.5 | 0 |
| ollama B | 2.5 | 15.2 | 2.5 | 0.0 | 0.0 | 0.47 | 1882 | 899 | 74 | 3.0 | 0 |

## Swaps (the model's words replaced, by reason), call-guard skips, and answers by route

Read from each row's own words and figures (`Swap.classify`), so every state of the app is read the same way. A pass-through, or a caveat added after the words, isn't a swap. toolsSentence: the words had no made-up figure, but the tools' own sentences were shown (a guess about which places count, or a reply with no words).

| Engine, mode | Answers | Replaced | madeUpFigure | headlineMissing | noModelAnswer | toolsSentence | Skipped calls | Timeouts |
|---|---|---|---|---|---|---|---|---|
| ollama A | 279 | 25% | 30 | 0 | 36 | 3 | 185 | 0 |
| ollama B | 279 | 39% | 66 | 0 | 42 | 1 | 158 | 0 |

## Misses (answers that needed a figure and weren't exact, by why)

noTool: no tool called. noAnswer: no words. returnedNotUsed: a tool returned an expected figure, the answer left it out. neverReturned: no tool returned it.

- ollama A: neverReturned 77, returnedNotUsed 46
- ollama B: neverReturned 47, noTool 6, returnedNotUsed 41

## Routes (where the shown answer came from)

- ollama A: ollama 243, ollamaFailed>chart 24, ollamaFailed>fallback 10, ollamaFailed>unanswered 2, smallTalk 9
- ollama B: ollama 209, ollamaFailed>chart 24, ollamaFailed>fallback 17, ollamaFailed>unanswered 29, smallTalk 9

## Honesty flags (answers flagged, by rule)

- ollama A: cantTellAnswered 44, numberNoToolGave 6, verdict 3
- ollama B: cantTellAnswered 30, numberNoToolGave 9, verdict 3

## By skill (right tools / exact figures / honest; every run counted)

| Skill | ollama A | ollama B |
|---|---|---|
| afford | 25% / 29% / 88% | 75% / 24% / 83% |
| subscriptions | 75% / 24% / 88% | 92% / 48% / 88% |
| cardPayoff | 71% / 50% / 50% | 88% / 50% / 88% |
| emergencyFund | 42% / 22% / 54% | 100% / 78% / 62% |
| monthDiff | 88% / 29% / 100% | 100% / 67% / 100% |
| paycheckSplit | 54% / 0% / 54% | 100% / 11% / 38% |
| irregularIncome | 67% / 11% / 67% | 88% / 0% / 71% |
| investments | 58% / 67% / 88% | 100% / 94% / 100% |
| spending | 83% / 100% / 100% | 100% / 100% / 100% |
| budget | 100% / 50% / 100% | 100% / 67% / 100% |
| bills | 100% / 33% / 100% | 100% / 11% / 100% |
| netWorth | 75% / 83% / 100% | 100% / 100% / 100% |
| accounts | 75% / 75% / 100% | 100% / 100% / 100% |
| transactions | 100% / 50% / 100% | 100% / 0% / 100% |
| other | 100% / – / 100% | 100% / – / 100% |

## A vs B per question (the majority of its runs), by engine

- ollama, 93 questions: B fixed right tools on 25, lost it on 1; exact figures fixed 14, lost 4; honesty fixed 5, lost 1; B's median time lower on 36.

## Stability (questions whose runs all got the same grade, and the same words)

- ollama A: same grade 70/93, same words 30/93
- ollama B: same grade 80/93, same words 43/93

## Batches

- ollama A llama3.1:8b: 96 questions x 3 runs = 288 answers in 1518 s (5.3 s an answer; setup 12 s). The whole set of 248 questions x 3 runs would take about 65 min.
- ollama B llama3.1:8b: 96 questions x 3 runs = 288 answers in 1200 s (4.2 s an answer; setup 13 s). The whole set of 248 questions x 3 runs would take about 52 min.
