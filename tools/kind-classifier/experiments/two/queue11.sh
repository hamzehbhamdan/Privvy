#!/bin/zsh
# Queue 11: v6 template CV, fold 1 of 5 (the cutoff rule), after queue 9.
S=/Users/someone/scratch; E=$S/exp
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
while pgrep -f "queue9.sh" >/dev/null; do sleep 10; done
FREE=$(df -g . | tail -1 | awk '{print $4}'); [ "$FREE" -lt 2 ] && { echo "stop: ${FREE} GB free"; exit 1; }
echo "== $(date +%H:%M) v6 fold 1"
$S/kc8 generate --templates $E/tpl/v6 --fold 1/5 --per 24 --out $E/data/v6f1-plain | tail -1
$S/kc8 generate --templates $E/tpl/v6 --fold 1/5 --per 24 --delex names --out $E/data/v6f1-dx | tail -1
$S/kc8 train --data $E/data/v6f1-dx --out $E/data/v6f1-dx/maxent.mlmodel --algorithm maxent | grep "trained on"
$S/kc8 score --model $E/data/v6f1-dx/maxent.mlmodel --delex names --top 37 --items $E/data/v6f1-plain/dev.json --out-dir $E/preds --name v6f1-maxent
$S/kc8 head --cache $E/cache --train $E/data/v6f1-plain/train.json --items $E/data/v6f1-plain/dev.json --top 37 --out-dir $E/preds --name v6f1-head --embedding contextual --method lr | grep -E "^done|embedded"
echo "== $(date +%H:%M) done"
