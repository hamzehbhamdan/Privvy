#!/bin/zsh
# Queue 8: contextual-embedding heads for the two-classifier designs (gate, group, one per group), all of v5 and fold 1.
S=/Users/someone/scratch; E=$S/exp; T=$E/two
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
W=tools/kind-classifier/Fixtures/dev-wide/tune.full.items.json; N=tools/kind-classifier/Fixtures/dev-natural/dev-natural.items.json
for m in gate gatebal group in-spending in-income in-accounts in-netWorth in-budget in-bills in-planning; do
  $S/kc8 head --cache $E/cache --train $T/f1-plain/$m/train.json --items $E/data/v5f1-plain/dev.json --top 37 --out-dir $E/preds --name twoh-f1-$m --embedding contextual --method lr --save $T/f1-plain/$m/head.json | grep -E "^done" | sed "s|^|f1 |"
  $S/kc8 head --cache $E/cache --train $T/full-plain/$m/train.json --items $W,$N --top 37 --out-dir $E/preds --name twoh-full-$m --embedding contextual --method lr --save $T/full-plain/$m/head.json | grep -E "^done" | sed "s|^|full |"
done
echo "== $(date +%H:%M) done"
