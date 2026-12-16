#!/bin/zsh
# Queue 12: the older finalists through the app path on the wide tuning set (no Apple), today's code and both patches.
S=/Users/someone/scratch; E=$S/exp
cd "/path/to/Finances/.claude/worktrees/modest-shirley-27a8b0"
W=tools/kind-classifier/Fixtures/dev-wide/tune.full.items.json
for b in "cur tools/ask-eval/.build/ask-eval" "trust $S/trustclf/build/ask-eval-trust"; do set -- ${=b}
  $2 pipeline --items $W --classifier $E/data/v3-24/maxent.mlmodel --no-apple --out $E/pipe/wide-old15-$1.jsonl | tail -1
  $2 pipeline --items $W --classifier $E/data/v3-24/maxent.mlmodel --head $E/data/hard24-rich/ctx-lr.json --no-apple --out $E/pipe/wide-old17-$1.jsonl | tail -1
  $2 pipeline --items $W --classifier $E/data/v4-dxnames/maxent.mlmodel --placeholders --no-apple --out $E/pipe/wide-old27-$1.jsonl | tail -1
  $2 pipeline --items $W --classifier $E/data/v4-dxnames/maxent.mlmodel --placeholders --head $E/data/v3-24/ctx-lr.json --no-apple --out $E/pipe/wide-old28-$1.jsonl | tail -1
done
echo "== $(date +%H:%M) done"
