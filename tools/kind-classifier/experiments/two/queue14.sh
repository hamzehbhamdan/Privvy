#!/bin/zsh
# Queue 14: v6 template CV, folds 2-5 (information only: is 0.75 above 98% on each fold?). Stops below 5 GB free.
S=/Users/someone/scratch; E=$S/exp
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
for k in 2 3 4 5; do
  FREE=$(df -g /System/Volumes/Data | tail -1 | awk '{print $4}'); [ "$FREE" -lt 5 ] && { echo "stop: ${FREE} GB free"; exit 1; }
  echo "== $(date +%H:%M) v6 fold $k (${FREE} GB free)"
  $S/kc8 generate --templates $E/tpl/v6 --fold $k/5 --per 24 --out $E/data/v6f$k-plain | tail -1
  $S/kc8 generate --templates $E/tpl/v6 --fold $k/5 --per 24 --delex names --out $E/data/v6f$k-dx | tail -1
  $S/kc8 train --data $E/data/v6f$k-dx --out $E/data/v6f$k-dx/maxent.mlmodel --algorithm maxent | grep "trained on"
  $S/kc8 score --model $E/data/v6f$k-dx/maxent.mlmodel --delex names --top 37 --items $E/data/v6f$k-plain/dev.json --out-dir $E/preds --name v6f$k-maxent
  $S/kc8 head --cache $E/cache --train $E/data/v6f$k-plain/train.json --items $E/data/v6f$k-plain/dev.json --top 37 --out-dir $E/preds --name v6f$k-head --embedding contextual --method lr > $E/data/v6f$k-plain/head.log 2>&1
  grep -E "^done" $E/data/v6f$k-plain/head.log
done
echo "== $(date +%H:%M) done"
