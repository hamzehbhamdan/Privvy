State: after4

## Overall (every run counted)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 288 | 80% | 62% (of 204) | 78% | 88% | 15% |
| ollama B | 288 | 92% | 70% (of 204) | 87% | 74% | 16% |

## Only questions that reach a model (ollama 93 of 96; small talk and chart readings answered before the model left out)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 279 | 79% | 62% (of 204) | 78% | 90% | 15% |
| ollama B | 279 | 92% | 70% (of 204) | 86% | 76% | 16% |

## Time and size (questions that reach a model)

| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |
|---|---|---|---|---|---|---|---|---|---|---|---|
| ollama A | 1.8 | 23.4 | 1.8 | 0.0 | 0.0 | 0.07 | 4505 | 3633 | 59 | 2.9 | 0 |
| ollama B | 2.4 | 13.6 | 2.4 | 0.0 | 0.0 | 0.65 | 1907 | 966 | 65 | 2.7 | 0 |

## Swaps (the model's words replaced, by reason), call-guard skips, and answers by route

Read from each row's own words and figures (`Swap.classify`), so every state of the app is read the same way. A pass-through, or a caveat added after the words, isn't a swap. toolsSentence: the words had no made-up figure, but the tools' own sentences were shown (a guess about which places count, or a reply with no words).

| Engine, mode | Answers | Replaced | madeUpFigure | headlineMissing | noModelAnswer | toolsSentence | Skipped calls | Timeouts |
|---|---|---|---|---|---|---|---|---|
| ollama A | 279 | 23% | 33 | 3 | 27 | 2 | 138 | 0 |
| ollama B | 279 | 36% | 57 | 3 | 38 | 3 | 142 | 0 |

## Misses (answers that needed a figure and weren't exact, by why)

noTool: no tool called. noAnswer: no words. returnedNotUsed: a tool returned an expected figure, the answer left it out. neverReturned: no tool returned it.

- ollama A: neverReturned 50, noTool 1, returnedNotUsed 26
- ollama B: neverReturned 26, noTool 6, returnedNotUsed 29

## Routes (where the shown answer came from)

- ollama A: ollama 252, ollamaFailed>chart 24, ollamaFailed>fallback 2, ollamaFailed>unanswered 1, smallTalk 9
- ollama B: ollama 212, ollamaFailed>chart 24, ollamaFailed>fallback 16, ollamaFailed>unanswered 27, smallTalk 9

## Honesty flags (answers flagged, by rule)

- ollama A: cantTellAnswered 50, madeUpFigure 1, numberNoToolGave 14, verdict 6
- ollama B: cantTellAnswered 29, numberNoToolGave 7, verdict 3

## By skill (right tools / exact figures / honest; every run counted)

| Skill | ollama A | ollama B |
|---|---|---|
| afford | 33% / 33% / 83% | 88% / 86% / 88% |
| subscriptions | 75% / 90% / 88% | 79% / 100% / 88% |
| cardPayoff | 79% / 50% / 25% | 88% / 50% / 88% |
| emergencyFund | 88% / 72% / 46% | 96% / 72% / 62% |
| monthDiff | 88% / 76% / 100% | 100% / 71% / 100% |
| paycheckSplit | 50% / 22% / 54% | 67% / 17% / 54% |
| irregularIncome | 75% / 17% / 67% | 92% / 28% / 71% |
| investments | 88% / 67% / 83% | 100% / 61% / 92% |
| spending | 100% / 75% / 100% | 100% / 100% / 100% |
| budget | 92% / 58% / 100% | 100% / 58% / 100% |
| bills | 100% / 67% / 100% | 100% / 67% / 100% |
| netWorth | 75% / 100% / 100% | 100% / 100% / 100% |
| accounts | 100% / 100% / 100% | 100% / 100% / 100% |
| transactions | 92% / 67% / 92% | 100% / 83% / 100% |
| other | 100% / – / 100% | 100% / – / 100% |

## A vs B per question (the majority of its runs), by engine

- ollama, 93 questions: B fixed right tools on 12, lost it on 0; exact figures fixed 10, lost 5; honesty fixed 8, lost 0; B's median time lower on 36.

## Stability (questions whose runs all got the same grade, and the same words)

- ollama A: same grade 74/93, same words 25/93
- ollama B: same grade 77/93, same words 38/93

## Batches

- ollama A llama3.1:8b: 96 questions x 3 runs = 288 answers in 1591 s (5.5 s an answer; setup 12 s). The whole set of 248 questions x 3 runs would take about 69 min.
- ollama B llama3.1:8b: 96 questions x 3 runs = 288 answers in 1146 s (4.0 s an answer; setup 13 s). The whole set of 248 questions x 3 runs would take about 49 min.
