#!/bin/zsh
# Queue 7: maxent pieces for the two-classifier designs, on all of v5 (scored on the wide tuning set and d1-d3) and on
# fold 1 (scored on the fold's held-out templates, for cutoffs).
S=/Users/someone/scratch; E=$S/exp; T=$E/two
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
W=tools/kind-classifier/Fixtures/dev-wide/tune.full.items.json; N=tools/kind-classifier/Fixtures/dev-natural/dev-natural.items.json
for split in f1 full; do
  for m in all37 gate gatebal group in-spending in-income in-accounts in-netWorth in-budget in-bills in-planning; do
    [ "$split" = f1 ] || [ "$m" != all37 ] || continue   # all of v5 already has its maxent (the frozen one)
    FREE=$(df -g . | tail -1 | awk '{print $4}'); [ "$FREE" -lt 2 ] && { echo "stop: ${FREE} GB free"; exit 1; }
    $S/kc8 train --data $T/$split/$m --out $T/$split/$m/maxent.mlmodel --algorithm maxent | sed "s|^|$split/$m: |"
    if [ $split = f1 ]; then
      $S/kc8 score --model $T/$split/$m/maxent.mlmodel --top 37 --items $E/data/v5f1-dx/dev.json --out-dir $E/preds --name two-f1-$m >/dev/null
    else
      $S/kc8 score --model $T/$split/$m/maxent.mlmodel --delex names --top 37 --items $W,$N --out-dir $E/preds --name two-full-$m >/dev/null
    fi
  done
done
echo "== $(date +%H:%M) done"
