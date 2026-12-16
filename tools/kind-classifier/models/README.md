# The type classifiers for the guided3 run

Nothing here may change after seeing guided3: a new model needs a new blind set (see
`docs/superpowers/specs/2026-12-15-ask-kind-classifier-design.md`).

## Current: v6 (fixed Dec 16, 04:30, before the wide check set c1-c3 and before any blind run)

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
