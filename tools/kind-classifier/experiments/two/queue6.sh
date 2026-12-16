#!/bin/zsh
# Queue 6: a plain-text fold-1 split (same order as v5f1-dx) and the 37-way head on it, saved, for template CV of the
# two-classifier designs.
S=/Users/someone/scratch; E=$S/exp
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
FREE=$(df -g . | tail -1 | awk '{print $4}'); [ "$FREE" -lt 2 ] && { echo "stop: ${FREE} GB free"; exit 1; }
echo "== $(date +%H:%M) generate plain fold 1"
$S/kc8 generate --templates $E/tpl/v5 --fold 1/5 --per 24 --out $E/data/v5f1-plain | tail -1
echo "== $(date +%H:%M) head fold 1"
$S/kc8 head --cache $E/cache --train $E/data/v5f1-plain/train.json --items $E/data/v5f1-plain/dev.json --top 37 --out-dir $E/preds --name f1h --embedding contextual --method lr --save $E/data/v5f1-plain/head.json | grep -E "^done|trained"
echo "== $(date +%H:%M) done"
