# The type classifiers

A model fixed for a blind run never changes after it: a new model needs a new blind set.

## Bundled: v8 + BERT, "v8bert" (Dec 17 night; the blind7 pick, now the app's)

The app's `Money/AI/TypedAskModel/` (and `models/v8bert/manifest.json`, the same manifest): v8's three files below plus
`kind-bert.mlmodel`, combined geometrically (weight 1 each). With Apple Intelligence, Apple's two checks decide in
layered bands: sure (0.70 and up) shown unless the answer check says no or partly; unsure (0.60 to 0.70) shown only
when the restatement check says same and the answer check yes. Without it, the 0.80 cutoff (0.92 when a part is
missing). The gate hides an answer that ignores a named store or category. Picked on dev6 before blind7 was scored
(`strategies/results/blind7-finalists.txt`, F1); blind7: 65.0% of supported shown, 90.6% right (DEC17.md).

| File | Recipe | sha256 |
|---|---|---|
| `v8/kind-bert.mlmodel` | Create ML BERT transfer learning on v8's templates, 6 questions each, names as placeholders (the overnight `bertw8`, Dec 16) | `ddeda3c2a3cd0dbe546663d0c2a9bed1e05b1a2de234001bee3b04899f73e66d` |

## v8 (Dec 16 evening; v7 plus four template authors; bundled with BERT since Dec 17)

Same three models and cutoffs as v7, trained on all 13,521 templates (v7's 12,590 plus `u1` to `u4`: 931, see
`experiments/V8.md`). Same recipe as v7 below (24 questions each: 318,096 for the words and letter pieces, 318,635 for
the head). Held-out check (fold 1 of 5): type accuracy 94.8% (v7 recipe) to 95.1%, right of shown at 0.80 98.0% both,
"none" declined 93.6% to 93.5%; on the u templates held out whole, accuracy 84.7% to 89.9%.

| File | sha256 |
|---|---|
| `kind-maxent-v8.mlmodel` | `f974a2c1c5c8fa5809b8b003cbbdec8ddae53504927503ab0ebdfe5edb284268` |
| `kind-head-v8.json` | `a1c0e479045df6b2c5662da3d15da26789ddd90246b85ad768b7664fb4f69be7` |
| `kind-chars-v8.mlmodel` | `ae8bdb44e2823f743e2f6bb79e6f259673e3448322dbe745f2fac00dfea2338a` |
| `manifest-v8.json` | `2366e5e94de613a7c3e56cb86e00bae2043d9a1695e4a341d5db7f9f02dfdae5` |

`models/v8/` holds the same files under the app's names (`manifest.json`, `kind-words.mlmodel`, `kind-head.json`,
`kind-chars.mlmodel`), ready for `ask-eval ... --model-dir`; `Money/AI/TypedAskModel/` holds these three plus BERT (above). The head's
embedding cache was a copy of an earlier run's (most of the v8 questions were new anyway, about 200,000 embedded,
45 minutes).

## Earlier: v7, the app's bundled setup until Dec 17 (fixed Dec 16, afternoon)

Three models read together, each giving its confidence in every type; their logs are averaged (geometric mean, equal
weights) and renormalized. An answer is shown at **0.80** or more; below it, Ask offers the type as "did you mean".
Apple Intelligence is never asked. Picked on the dev sets only; see `experiments/OVERNIGHT-LEDGER.md` (B0-B6).

| File | What | Recipe | sha256 |
|---|---|---|---|
| `kind-maxent-v7.mlmodel` | Create ML maxent over words, about 420 KB | all 12,590 templates (27 authors: v6's 21 plus t16-t20 and n5), 24 questions each (296,214), `--delex names` | `e1419438ecf82de2a816c083bfa530e13680e4f94e0138f51149cede8e289788` |
| `kind-head-v7.json` | softmax head on `NLContextualEmbedding`, about 240 KB | the same templates, 24 each, plain text (296,723) | `97cb1242269ea1236d4c24de081474d6df95a0eff1fffaf2f6f3fe4fa342cc46` |
| `kind-chars-v7.mlmodel` | Create ML maxent over letter pieces (MoneyCore `KindCharGrams`), about 1.4 MB | the same questions as the word model, placeholders first, then pieces (`--chars`) | `3e2d25aaeb9087e24e74cfa7622880971063acfdbd8de513d7a6d46ffbac21bd` |
| `manifest-v7.json` | how the three are read and combined, and the cutoffs (MoneyCore `KindModelManifest`) | written with the models; its file names are the app folder's | `34de211da3475bfcc8bf6163dee98fb180982d22987bcdbfaf59ca2b6ca60453` |

The app bundles the same four files as `Money/AI/TypedAskModel/` (`manifest.json`, `kind-words.mlmodel`,
`kind-head.json`, `kind-chars.mlmodel`), loaded by `Money/AI/KindModels.swift`; `ask-eval pipeline|versions --model-dir`
loads a folder the same way. When the head can't load (no embedding assets), the other two run at the manifest's
`cutoffWithMissingPart`, 0.92.

```
tools/kind-classifier/build.sh
K=tools/kind-classifier/.build/kind-classifier
T=tools/kind-classifier/templates
$K generate --templates $T --out DX --per 24 --dev-share 0 --delex names
$K train --data DX --out kind-maxent-v7.mlmodel --algorithm maxent --delex names
$K train --data DX --out kind-chars-v7.mlmodel --algorithm maxent --chars
$K generate --templates $T --out PLAIN --per 24 --dev-share 0
$K head --cache CACHE --train PLAIN/train.json --items ITEMS --out-dir PREDS --name v7h \
    --embedding contextual --method lr --save kind-head-v7.json --top 40
```

Embedding the 296,723 head questions took 40 minutes on this Mac (most of them new: adding n5 shifts the fills of every
later template). Regenerating from the templates in this repo gives byte-identical training files; training again gives
the same predictions (within 2e-7) but not byte-identical model files, which is why the files are kept.

## Earlier: v6 (fixed Dec 16, 04:30, before the wide check set c1-c3 and before any blind run; used for guided3)

The same recipe as v5 below, on all 9,590 templates (21 authors: v5's 16 plus t12-t15 and n4, written after the wide
dev set). Read together: the maxent with placeholders and the contextual head, averaged half and half; version 3's
cutoff stays **0.75**. On the wide tuning set (w1-w7) it beats v5 a little at the same accuracy; see
`experiments/OVERNIGHT-LEDGER.md` (rulings 11 and 12) for why it was picked and why the cutoff stays.

| File | What | Recipe | sha256 |
|---|---|---|---|
| `kind-maxent-v6.mlmodel` | Create ML maxent, about 360 KB | all 9,590 templates, 24 questions each (225,435), `--delex names` | `5a4430db80977facd7a1b05eb441a12de2d29c5e945d72b3d090ba80d05196fa` |
| `kind-head-v6.json` | softmax head on `NLContextualEmbedding`, about 240 KB | the same templates, 24 each, plain text (225,771) | `718f59820fc65dbf749c93cb53de59d13fde9672a6d0e3dc51286911e5465f7e` |

Made exactly as below, with `v6` in the file names. The cutoff check: `--fold 1/5` on the v6 templates (45,075
held-out questions); the average reaches 98% right of shown at 0.62 and is at 98.8% at 0.75.

## Earlier: v5, the overnight setup (fixed Dec 16, 01:12, before d4; superseded at 04:30, kept)

Both files are read together: the maxent with placeholders and the contextual head, averaged half and half. Version 3's
cutoff is **0.75** on the average. See `experiments/OVERNIGHT-REPORT.md` for why, and `experiments/OVERNIGHT-LEDGER.md` (ruling 9) for the
record.

| File | What | Recipe | sha256 |
|---|---|---|---|
| `kind-maxent-v5.mlmodel` | Create ML maxent, about 310 KB | all 7,160 templates (16 authors), 24 questions each (168,154), names, months and amounts as placeholders (`--delex names`; in the app, MoneyCore's `KindPlaceholders`) | `95a09f72d1c7b6dfebb91f75300f75ca69503ad944e785af4d81d8d1b46981cd` |
| `kind-head-v5.json` | softmax head on `NLContextualEmbedding` (English, mean of the token vectors, 512 numbers), about 240 KB; read by `Money/AI/ContextualKindHead.swift` | the same templates, 24 each, plain text (168,432) | `c9b14ad10b37c7cbd46384414dfafab7e8164699da8277c0b143e7c934dc56e4` |

The head uses the OS's own embedding assets (`hasAvailableAssets`); it never downloads them. The repo ignores `*.json`,
so `kind-head-v5.json` was added by name (`git add -f`).

Made with:

```
tools/kind-classifier/build.sh
K=tools/kind-classifier/.build/kind-classifier
T=tools/kind-classifier/templates
N=tools/kind-classifier/Fixtures/dev-natural/dev-natural.items.json
$K generate --templates $T --out DX --per 24 --dev-share 0 --delex names
$K train --data DX --out kind-maxent-v5.mlmodel --algorithm maxent --delex names
$K generate --templates $T --out PLAIN --per 24 --dev-share 0
$K head --cache CACHE --train PLAIN/train.json --items $N --out-dir PREDS --name v5-ctx-lr \
    --embedding contextual --method lr --save kind-head-v5.json
# the 0.75 cutoff: one fold of five held out whole, both models trained on the rest, averaged
$K head --cache CACHE --templates $T --fold 1/5 --per 24 --items $N --out-dir PREDS --name v5f1-ctx \
    --embedding contextual --method lr --also-maxent
```

The seed is the default (1). Training again gives the same questions, but the model files may not come out byte for
byte the same, which is why the files are kept.

## Earlier: the Dec 15 pair (superseded, kept)

| File | Used by | Recipe | sha256 |
|---|---|---|---|
| `kind-bert.mlmodel` | versions 2 and 4 (Dec 15 plan) | Create ML BERT transfer learning, all 2,064 templates, 12 questions each (24,430) | `371d05f3eedb7671b593e95c8745f71a424f5be82391b2ebaff6218d5ea26b31` |
| `kind-maxent.mlmodel` | version 3, cutoff 0.95 (Dec 15 plan) | Create ML maxent, the same 24,430 questions | `790cca37443f72ad102984282a6ac83237ccb76dd5735b9528e3cc406a5a3c09` |

On the natural dev set (d1-d3) these two scored 89.8% and 91.7% top-1; the overnight setup scores 96.9%.
