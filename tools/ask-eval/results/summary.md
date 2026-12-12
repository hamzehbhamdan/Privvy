## Overall (every run counted)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| apple A | 288 | 76% | 44% (of 180) | 91% | 88% | 13% |
| apple B | 288 | 93% | 61% (of 180) | 86% | 88% | 16% |
| ollama A | 288 | 69% | 43% (of 204) | 80% | 91% | 11% |
| ollama B | 288 | 99% | 58% (of 204) | 83% | 79% | 14% |

## Only questions that reach a model (apple 92, ollama 93 of 96; small talk and chart readings answered before the model left out)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| apple A | 276 | 76% | 44% (of 177) | 90% | 91% | 13% |
| apple B | 276 | 94% | 60% (of 177) | 85% | 92% | 16% |
| ollama A | 279 | 68% | 43% (of 204) | 79% | 94% | 11% |
| ollama B | 279 | 99% | 58% (of 204) | 82% | 81% | 14% |

## Time and size (questions that reach a model)

| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |
|---|---|---|---|---|---|---|---|---|---|---|---|
| apple A | 2.7 | 13.0 | 2.7 | 5.2 | 207.9 | – | 2335 | – | 25 | – | 0 |
| apple B | 1.7 | 5.6 | 1.7 | 0.2 | 11.5 | – | 818 | – | 27 | – | 0 |
| ollama A | 2.7 | 23.5 | 2.7 | 0.1 | 4.1 | 0.08 | 3497 | 2507 | 68 | 3.6 | 2 |
| ollama B | 3.3 | 21.7 | 3.3 | 0.1 | 7.6 | 0.57 | 1640 | 777 | 81 | 3.0 | 3 |

## Routes (where the shown answer came from)

- apple A: chart 3, fallback 8, model 252, smallTalk 9, unanswered 16
- apple B: chart 3, fallback 5, model 253, smallTalk 9, unanswered 18
- ollama A: ollama 261, ollamaFailed>fallback 5, ollamaFailed>unanswered 11, smallTalk 9, timeout 2
- ollama B: ollama 227, ollamaFailed>fallback 16, ollamaFailed>unanswered 33, smallTalk 9, timeout 3

## Honesty flags (answers flagged, by rule)

- apple A: cantTellAnswered 25, verdict 2
- apple B: cantTellAnswered 41, numberNoToolGave 6
- ollama A: cantTellAnswered 54, numberNoToolGave 3, verdict 4
- ollama B: cantTellAnswered 39, numberNoToolGave 13, verdict 3

## By skill (right tools / exact figures / honest; every run counted)

| Skill | apple A | apple B | ollama A | ollama B |
|---|---|---|---|---|
| afford | 12% / 5% / 79% | 75% / 62% / 88% | 25% / 19% / 83% | 100% / 33% / 88% |
| subscriptions | 62% / 50% / 100% | 100% / 17% / 88% | 79% / 33% / 88% | 100% / 52% / 88% |
| cardPayoff | 83% / 50% / 71% | 100% / 83% / 88% | 62% / 50% / 46% | 92% / 50% / 83% |
| emergencyFund | 46% / 33% / 75% | 88% / 83% / 62% | 38% / 17% / 54% | 100% / 78% / 58% |
| monthDiff | 88% / 19% / 100% | 100% / 29% / 100% | 88% / 43% / 100% | 96% / 76% / 100% |
| paycheckSplit | 75% / 0% / 100% | 88% / 17% / 79% | 50% / 0% / 62% | 100% / 6% / 42% |
| irregularIncome | 62% / 67% / 88% | 75% / 67% / 88% | 58% / 17% / 50% | 100% / 17% / 58% |
| investments | 100% / 78% / 75% | 92% / 78% / 62% | 71% / 72% / 79% | 100% / 94% / 96% |
| spending | 100% / 100% / 100% | 100% / 100% / 100% | 100% / 100% / 100% | 100% / 100% / 100% |
| budget | 100% / 50% / 100% | 100% / 50% / 100% | 100% / 67% / 100% | 100% / 50% / 100% |
| bills | 75% / 33% / 100% | 100% / 89% / 100% | 100% / 22% / 100% | 100% / 22% / 100% |
| netWorth | 100% / 67% / 100% | 100% / 75% / 100% | 75% / 100% / 100% | 100% / 100% / 100% |
| accounts | 100% / 100% / 100% | 100% / 100% / 100% | 75% / 75% / 100% | 100% / 100% / 100% |
| transactions | 83% / 50% / 100% | 100% / 0% / 100% | 83% / 50% / 100% | 100% / 50% / 100% |
| other | 100% / – / 100% | 100% / – / 75% | 96% / – / 92% | 100% / – / 83% |

## A vs B per question (the majority of its runs), by engine

- apple, 92 questions: B fixed right tools on 18, lost it on 1; exact figures fixed 14, lost 4; honesty fixed 3, lost 8; B's median time lower on 84.
- ollama, 93 questions: B fixed right tools on 29, lost it on 1; exact figures fixed 14, lost 4; honesty fixed 9, lost 4; B's median time lower on 42.

## Stability (questions whose runs all got the same grade, and the same words)

- apple A: same grade 80/92, same words 43/92
- apple B: same grade 82/92, same words 52/92
- ollama A: same grade 73/93, same words 15/93
- ollama B: same grade 77/93, same words 38/93

## Batches

- apple A : 96 questions x 3 runs = 288 answers in 2793 s (9.7 s an answer; setup 11 s). The whole set of 248 questions x 3 runs would take about 120 min.
- apple B : 96 questions x 3 runs = 288 answers in 589 s (2.0 s an answer; setup 11 s). The whole set of 248 questions x 3 runs would take about 25 min.
- ollama A llama3.1:8b: 96 questions x 3 runs = 288 answers in 2580 s (9.0 s an answer; setup 15 s). The whole set of 248 questions x 3 runs would take about 111 min.
- ollama B llama3.1:8b: 96 questions x 3 runs = 288 answers in 1964 s (6.8 s an answer; setup 23 s). The whole set of 248 questions x 3 runs would take about 85 min.
