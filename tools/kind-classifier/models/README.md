# The type classifiers for the guided3 run

Fixed on Dec 15, before any blind run. Nothing here may change after seeing guided3: a new model needs a new
blind set (see `docs/superpowers/specs/2026-12-15-ask-kind-classifier-design.md`).

| File | Used by | Recipe | sha256 |
|---|---|---|---|
| `kind-bert.mlmodel` | versions 2 and 4 | Create ML BERT transfer learning, all 2,064 templates, 12 questions each (24,430) | `371d05f3eedb7671b593e95c8745f71a424f5be82391b2ebaff6218d5ea26b31` |
| `kind-maxent.mlmodel` | version 3, cutoff 0.95 | Create ML maxent, the same 24,430 questions | `790cca37443f72ad102984282a6ac83237ccb76dd5735b9528e3cc406a5a3c09` |

Made with:

```
tools/kind-classifier/build.sh
K=tools/kind-classifier/.build/kind-classifier
$K generate --templates tools/kind-classifier/templates --out DATA --per 12 --dev-share 0
$K train --data DATA --out kind-bert.mlmodel
$K train --data DATA --out kind-maxent.mlmodel --algorithm maxent
$K cv --templates tools/kind-classifier/templates --folds 5 --per 12 --algorithm maxent   # the 0.95 cutoff
```

The seed is the default (1). The generated questions repeat exactly (checked: the same sha256), but neither model
file comes out byte for byte the same when trained again, which is why the files are kept.
