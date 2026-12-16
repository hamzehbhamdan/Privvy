# Typed Ask coverage: v7 (Dec 16, afternoon)

**Typed Ask now shows about 89-91% of the questions it supports, up from about 80-84%, at 99-100% right (type level,
dev and fresh sets).** It does this with three models instead of two and 3,000 new templates. Apple Intelligence is never
asked. The setup is frozen in `models/` (v7) and bundled in the app as `Money/AI/TypedAskModel/`. Nothing is merged.

## Numbers

Type level, through the app's own path (`TypedAsk`, both patches). Shown answers count as right when the type is the
question's own. guided3 lost 1.5-2 points between this grading and its own grading, which also checks the figures.

| Set | Setup | Supported shown | All shown | Right of shown | "None" declined | One tap |
|---|---|---|---|---|---|---|
| Tuning w1-w7 (1,148) | **v7 @0.80** | **89.0%** | 78.6% | 99.0% (9 wrong) | 96.4% | 3.4% |
| | today @0.75 | 79.5% | 70.0% | 99.5% (4) | 97.9% | 10.4% |
| Natural d1-d5 (615) | **v7 @0.80** | **89.6%** | 79.0% | 99.0% (5) | 97.3% | 2.6% |
| | today @0.75 | 80.2% | 70.9% | 99.3% (3) | 96.0% | |
| c1-c3, seen (369) | **v7 @0.80** | **93.5%** | 82.4% | 98.7% (4) | 97.8% | 2.5% |
| | today @0.75 | 85.5% | 75.3% | 99.3% (2) | 97.8% | |
| **Fresh f1-f4, scored once (492)** | **v7 @0.80** | **90.7%** | 79.7% | **100% (0 of 392)** | 100% | 2.8% |
| | today @0.75 | 84.0% | 73.8% | 100% (0) | 100% | 7.2% |

- **The goal is met on dev:** 85%+ of supported shown at 97.5%+ right. Without questions near-copied from training
  text, the dev sets come to 86.3% at 98.6%, and the fresh set to 87.7% at 100%.
- "None" declining is equal within a question: 252 of 260 dev "none" questions vs 253 today.
- "One tap" is a held-back question whose offered type is right, so one tap answers it. It shrinks because most of
  those questions are now shown outright. Offering two types instead of one would add about one point; not built.

## What changed

1. **A third model.** A Create ML maxent over 3- and 4-letter pieces of each word (MoneyCore `KindCharGrams`). It
   reads typos, run-together words and word forms the word model has never seen.
2. **A geometric mean.** The three confidences are combined as a geometric mean instead of an average. Where the
   models disagree, the combined confidence drops further, which is what a cutoff needs.
3. **Templates where confidence was low.** Six new authors wrote 3,000 templates in the styles the classifier was least
   sure of: rambling, formal, keyword fragments, texting, dictation, and "none" in all five. The writers who showed least
   gained most: natural d3 85→90%, d5 81→87% (the same three models on v6 templates → v7).
4. **Cutoff 0.80.** Pooled dev is at 99.0% right of shown there.

The rest of the exploration is in `OVERNIGHT-LEDGER.md` (B0-B7).

**Didn't help:**
- Per-model temperatures and weights.
- Margin and agreement rules.
- Apple as a rescue vote below the cutoff. It shows 2-3 points more, but declines "none" worse and needs Apple
  Intelligence. It's built as `TypedMode.classifierRescue` and left off in the manifest.

## In the app

- `Money/AI/TypedAskModel/` holds `manifest.json` (MoneyCore `KindModelManifest`) and the three model files. Both apps
  bundle it as a folder reference, so the files arrive unchanged.
- `Money/AI/KindModels.swift` loads the folder and checks each file's sha256. It compiles the Create ML files once into
  Caches. A `TypedAskModel` folder in Application Support with its own manifest wins, so a later model is a file swap.
- `AskTyping.ask` now asks through that setup. Without one, it falls back to today's Apple typed Ask. Typed Ask stays
  opt-in, behind the same switch and the same Apple Intelligence check.
- If a model gives no guess for a question (the contextual head can fail when memory is short; one eval run here hit
  this while Xcode was building), that question uses the manifest's higher cutoff, 0.92. The other two models are at
  98.7-99.1% there.
- Checked:
  - The iPhone (simulator) and Mac apps build.
  - MoneyCore's tests pass: 1,864 tests. In the full run, 3 timing tests failed (CLI transport, Nearby sync); both
    suites pass when run alone.
  - `ask-eval pipeline --model-dir` gives the same type and outcome as the experiments on all 2,132 dev questions.
  - The built Finances.app's own folder gives the same on the natural set (confidences within 1e-15).

## Open

- **guided4 and heldout4:** the real measure, with figures graded, run once with his okay.
- **Apple Intelligence:** typed Ask with this setup never calls Apple, yet it is still only offered with Apple
  Intelligence on, because the availability check is unchanged. Offering it without Apple Intelligence is his call.
- **Merging with session A** (`claude/frosty-borg-202632`):
  - `TypedAsk.swift` changed on both branches.
  - A's new `.askBack` case needs its `shown()` wrap on the new rescue path too (off today).
- **Fragments:** the writing style that's still weakest, with 4 wrong of 128 shown on tuning's w1.
