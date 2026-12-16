#!/bin/zsh
# Queue 13: the check set (c1-c3), scored once, after v6 was frozen. Raw (both pairs) and the app path: today's code,
# the net-worth fix and both patches, without Apple; then with Apple (versions 1 and 4) on both patches.
S=/Users/someone/scratch; E=$S/exp
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
C=tools/kind-classifier/Fixtures/dev-wide/check.full.items.json; M=tools/kind-classifier/models
echo "== $(date +%H:%M) raw"
for v in v5 v6; do
  $S/kc8 score --model $M/kind-maxent-$v.mlmodel --delex names --top 37 --items $C --out-dir $E/preds --name chk-$v-maxent
  $S/kc8 headscore --load $M/kind-head-$v.json --cache $E/cache --top 37 --items $C --out-dir $E/preds --name chk-$v-head
done
echo "== $(date +%H:%M) app path, no Apple"
for b in "cur tools/ask-eval/.build/ask-eval" "fit $S/fitfix/build/ask-eval-fitfix" "trust $S/trustclf/build/ask-eval-trust"; do set -- ${=b}
  for v in v5 v6; do
    $2 pipeline --items $C --classifier $M/kind-maxent-$v.mlmodel --placeholders --head $M/kind-head-$v.json --no-apple --out $E/pipe/chk-$v-$1.jsonl | tail -1
  done
done
echo "== $(date +%H:%M) app path, Apple"
cp $E/pipe/apple-cache-wide.json $E/pipe/apple-cache-check.json
$S/fm-check | tail -2
for v in v5 v6; do
  $S/trustclf/build/ask-eval-trust pipeline --items $C --classifier $M/kind-maxent-$v.mlmodel --placeholders --head $M/kind-head-$v.json --out $E/pipe/chk-$v-trust-apple.jsonl --apple-cache $E/pipe/apple-cache-check.json | tail -1
done
echo "== $(date +%H:%M) done"
