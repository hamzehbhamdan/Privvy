#!/bin/zsh
# Queue 10: the per-type checks (design C), fold 1 (scored on its held-out templates) and all of v5 (wide set, d1-d3).
S=/Users/someone/scratch; E=$S/exp; T=$E/two
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
W=tools/kind-classifier/Fixtures/dev-wide/tune.full.items.json; N=tools/kind-classifier/Fixtures/dev-natural/dev-natural.items.json
for d in $T/f1/ver-*(/); do m=${d:t}
  $S/kc8 train --data $d --out $d/maxent.mlmodel --algorithm maxent >/dev/null
  $S/kc8 score --model $d/maxent.mlmodel --delex names --top 2 --items $E/data/v5f1-plain/dev.json --out-dir $E/preds --name two-f1p-$m >/dev/null
done
echo "== $(date +%H:%M) f1 done"
for d in $T/full/ver-*(/); do m=${d:t}
  $S/kc8 train --data $d --out $d/maxent.mlmodel --algorithm maxent >/dev/null
  $S/kc8 score --model $d/maxent.mlmodel --delex names --top 2 --items $W,$N --out-dir $E/preds --name two-full-$m >/dev/null
done
echo "== $(date +%H:%M) done"
