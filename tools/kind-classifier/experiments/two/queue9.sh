#!/bin/zsh
# Queue 9: v6 data (v5 + t12-t15, n4), its maxent with placeholders and its contextual head; scored on the wide tuning
# set and d1-d3.
S=/Users/someone/scratch; E=$S/exp
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
W=tools/kind-classifier/Fixtures/dev-wide/tune.full.items.json; N=tools/kind-classifier/Fixtures/dev-natural/dev-natural.items.json
FREE=$(df -g . | tail -1 | awk '{print $4}'); [ "$FREE" -lt 2 ] && { echo "stop: ${FREE} GB free"; exit 1; }
echo "== $(date +%H:%M) generate"
$S/kc8 generate --templates $E/tpl/v6 --dev-share 0 --per 24 --delex names --out $E/data/v6-dx | tail -1
$S/kc8 generate --templates $E/tpl/v6 --dev-share 0 --per 24 --out $E/data/v6-24 | tail -1
echo "== $(date +%H:%M) maxent"
$S/kc8 train --data $E/data/v6-dx --out $E/data/v6-dx/maxent.mlmodel --algorithm maxent | grep "trained on"
$S/kc8 score --model $E/data/v6-dx/maxent.mlmodel --delex names --top 37 --items $W,$N --out-dir $E/preds --name v6-maxent
echo "== $(date +%H:%M) head"
$S/kc8 head --cache $E/cache --train $E/data/v6-24/train.json --items $W,$N --top 37 --out-dir $E/preds --name v6-head --embedding contextual --method lr --save $E/data/v6-24/ctx-lr.json | grep -E "^done|embedded|trained"
echo "== $(date +%H:%M) done"
