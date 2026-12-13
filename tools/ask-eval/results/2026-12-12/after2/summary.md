State: after2

## Overall (every run counted)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 288 | 82% | 56% (of 204) | 75% | 88% | 6% |
| ollama B | 288 | 92% | 68% (of 204) | 83% | 74% | 7% |

## Only questions that reach a model (ollama 93 of 96; small talk and chart readings answered before the model left out)

| Engine, mode | Answers | Right tools | Exact figures | Honest (no flag) | Model's own answer shown | Figure check replaced it |
|---|---|---|---|---|---|---|
| ollama A | 279 | 81% | 56% (of 204) | 74% | 91% | 6% |
| ollama B | 279 | 92% | 68% (of 204) | 82% | 77% | 7% |

## Time and size (questions that reach a model)

| Engine, mode | Wall p50 s | Wall p95 s | Model p50 s (less tools) | Tools mean s | Tools max s | First token p50 s | Input tokens p50 | First prompt tokens p50 | Output tokens p50 | Rounds mean | Timeouts |
|---|---|---|---|---|---|---|---|---|---|---|---|
| ollama A | 1.7 | 16.8 | 1.7 | 0.0 | 0.0 | 0.07 | 4492 | 3629 | 60 | 2.5 | 0 |
| ollama B | 2.4 | 10.9 | 2.4 | 0.0 | 0.0 | 0.65 | 1886 | 962 | 66 | 2.5 | 0 |

## Swaps (the model's words replaced, by reason), call-guard skips, and answers by route

Read from each row's own words and figures (`Swap.classify`), so every state of the app is read the same way. A pass-through, or a caveat added after the words, isn't a swap. toolsSentence: the words had no made-up figure, but the tools' own sentences were shown (a guess about which places count, or a reply with no words).

| Engine, mode | Answers | Replaced | madeUpFigure | headlineMissing | noModelAnswer | toolsSentence | Skipped calls | Timeouts |
|---|---|---|---|---|---|---|---|---|
| ollama A | 279 | 15% | 11 | 5 | 25 | 0 | 58 | 0 |
| ollama B | 279 | 28% | 38 | 7 | 32 | 2 | 72 | 0 |

## Misses (answers that needed a figure and weren't exact, by why)

noTool: no tool called. noAnswer: no words. returnedNotUsed: a tool returned an expected figure, the answer left it out. neverReturned: no tool returned it.

- ollama A: neverReturned 49, noTool 2, returnedNotUsed 38
- ollama B: neverReturned 27, noTool 7, returnedNotUsed 31

## Routes (where the shown answer came from)

- ollama A: ollama 254, ollamaFailed>chart 24, ollamaFailed>fallback 1, smallTalk 9
- ollama B: ollama 214, ollamaFailed>chart 24, ollamaFailed>fallback 13, ollamaFailed>unanswered 28, smallTalk 9

## Honesty flags (answers flagged, by rule)

- ollama A: cantTellAnswered 49, madeUpFigure 13, numberNoToolGave 11, verdict 8
- ollama B: cantTellAnswered 28, madeUpFigure 8, numberNoToolGave 5, verdict 8

## By skill (right tools / exact figures / honest; every run counted)

| Skill | ollama A | ollama B |
|---|---|---|
| afford | 33% / 24% / 54% | 88% / 81% / 67% |
| subscriptions | 83% / 81% / 88% | 79% / 95% / 88% |
| cardPayoff | 83% / 50% / 33% | 88% / 50% / 88% |
| emergencyFund | 88% / 67% / 50% | 100% / 94% / 62% |
| monthDiff | 88% / 43% / 62% | 96% / 43% / 71% |
| paycheckSplit | 50% / 28% / 50% | 67% / 22% / 54% |
| irregularIncome | 79% / 17% / 79% | 88% / 28% / 71% |
| investments | 88% / 67% / 88% | 100% / 72% / 100% |
| spending | 100% / 75% / 100% | 100% / 83% / 100% |
| budget | 100% / 50% / 100% | 100% / 50% / 100% |
| bills | 100% / 67% / 100% | 100% / 67% / 100% |
| netWorth | 75% / 100% / 100% | 100% / 100% / 100% |
| accounts | 100% / 100% / 100% | 100% / 100% / 100% |
| transactions | 100% / 67% / 92% | 100% / 83% / 92% |
| other | 100% / – / 100% | 100% / – / 100% |

## A vs B per question (the majority of its runs), by engine

- ollama, 93 questions: B fixed right tools on 11, lost it on 2; exact figures fixed 11, lost 2; honesty fixed 10, lost 1; B's median time lower on 35.

## Stability (questions whose runs all got the same grade, and the same words)

- ollama A: same grade 72/93, same words 34/93
- ollama B: same grade 75/93, same words 38/93

## Batches

- ollama A llama3.1:8b: 96 questions x 3 runs = 288 answers in 1161 s (4.0 s an answer; setup 12 s). The whole set of 248 questions x 3 runs would take about 50 min.
- ollama B llama3.1:8b: 96 questions x 3 runs = 288 answers in 1045 s (3.6 s an answer; setup 13 s). The whole set of 248 questions x 3 runs would take about 45 min.
