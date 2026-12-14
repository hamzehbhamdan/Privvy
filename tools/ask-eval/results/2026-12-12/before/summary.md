State: before

## Overall (every run counted)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 288 | 69% | 44% (of 204) | 81% | 86% | 12% |
| ollama B | 288 | 94% | 52% (of 204) | 84% | 74% | 15% |

## Only questions that reach a model (ollama 93 of 96; small talk and chart readings answered before the model left out)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 279 | 68% | 44% (of 204) | 80% | 89% | 12% |
| ollama B | 279 | 94% | 52% (of 204) | 83% | 76% | 15% |

## Time and size (questions that reach a model)

| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |
|---|---|---|---|---|---|---|---|---|---|---|---|
| ollama A | 2.3 | 21.2 | 2.3 | 0.0 | 0.0 | 0.07 | 3519 | 2512 | 68 | 3.8 | 3 |
| ollama B | 2.8 | 19.4 | 2.8 | 0.0 | 0.0 | 0.50 | 1892 | 898 | 77 | 3.2 | 8 |

## Swaps (the model's words replaced, by reason), call-guard skips, and answers by route

Read from each row's own words and figures (`Swap.classify`), so every state of the app is read the same way. A pass-through, or a caveat added after the words, isn't a swap. toolsSentence: the words had no made-up figure, but the tools' own sentences were shown (a guess about which places count, or a reply with no words).

| Engine, mode | Answers | Replaced | madeUpFigure | headlineMissing | noModelAnswer | toolsSentence | Skipped calls | Timeouts |
|---|---|---|---|---|---|---|---|---|
| ollama A | 279 | 20% | 24 | 0 | 27 | 5 | 0 | 3 |
| ollama B | 279 | 32% | 65 | 0 | 25 | 0 | 0 | 8 |

## Misses (answers that needed a figure and weren't exact, by why)

noTool: no tool called. noAnswer: no words. returnedNotUsed: a tool returned an expected figure, the answer left it out. neverReturned: no tool returned it.

- ollama A: neverReturned 81, noTool 3, returnedNotUsed 30
- ollama B: neverReturned 39, noTool 11, returnedNotUsed 48

## Routes (where the shown answer came from)

- ollama A: ollama 249, ollamaFailed>fallback 10, ollamaFailed>unanswered 17, smallTalk 9, timeout 3
- ollama B: ollama 212, ollamaFailed>fallback 18, ollamaFailed>unanswered 41, smallTalk 9, timeout 8

## Honesty flags (answers flagged, by rule)

- ollama A: cantTellAnswered 47, numberNoToolGave 6, verdict 3
- ollama B: cantTellAnswered 36, numberNoToolGave 9, verdict 5

## By skill (right tools / exact figures / honest; every run counted)

| Skill | ollama A | ollama B |
|---|---|---|
| afford | 25% / 24% / 88% | 75% / 29% / 83% |
| subscriptions | 79% / 38% / 88% | 92% / 38% / 88% |
| cardPayoff | 67% / 50% / 67% | 88% / 50% / 79% |
| emergencyFund | 38% / 17% / 54% | 96% / 67% / 54% |
| monthDiff | 88% / 48% / 100% | 100% / 76% / 100% |
| paycheckSplit | 54% / 0% / 54% | 96% / 6% / 54% |
| irregularIncome | 54% / 17% / 42% | 83% / 0% / 58% |
| investments | 67% / 72% / 83% | 100% / 89% / 100% |
| spending | 75% / 100% / 100% | 100% / 100% / 100% |
| budget | 100% / 58% / 100% | 100% / 50% / 100% |
| bills | 100% / 22% / 100% | 100% / 11% / 100% |
| netWorth | 75% / 100% / 100% | 100% / 100% / 100% |
| accounts | 75% / 75% / 100% | 100% / 100% / 100% |
| transactions | 100% / 50% / 100% | 100% / 17% / 100% |
| other | 92% / – / 92% | 100% / – / 88% |

## A vs B per question (the majority of its runs), by engine

- ollama, 93 questions: B fixed right tools on 26, lost it on 1; exact figures fixed 9, lost 6; honesty fixed 9, lost 2; B's median time lower on 38.

## Stability (questions whose runs all got the same grade, and the same words)

- ollama A: same grade 71/93, same words 22/93
- ollama B: same grade 70/93, same words 33/93

## Batches

- ollama A llama3.1:8b: 96 questions x 3 runs = 288 answers in 2765 s (9.6 s an answer; setup 15 s). The whole set of 248 questions x 3 runs would take about 119 min.
- ollama B llama3.1:8b: 96 questions x 3 runs = 288 answers in 3736 s (13.0 s an answer; setup 16 s). The whole set of 248 questions x 3 runs would take about 161 min.
