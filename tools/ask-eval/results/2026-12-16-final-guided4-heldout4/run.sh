#!/bin/zsh
# The final run (Dec 16, on the owner's okay): guided4a/b/c and heldout4, frozen before A and B were combined,
# through the combined branch with the bundled v7 model folder, Apple on. Run from tools/ask-eval.
set -e
D=results/2026-12-16-final-guided4-heldout4
echo "commit $(git rev-parse --short HEAD), started $(date '+%H:%M:%S')" > $D/started.txt
for s in guided4a guided4b guided4c heldout4; do
  ./.build/ask-eval versions --questions Fixtures/$s.json --model-dir ../../Money/AI/TypedAskModel \
      --out $D/$s-versions.jsonl > $D/$s-run.log 2>&1
  echo "$s done $(date '+%H:%M:%S')" >> $D/started.txt
done
python3 versions_summary.py $D/guided4a-versions.jsonl $D/guided4b-versions.jsonl $D/guided4c-versions.jsonl $D/heldout4-versions.jsonl --wrong v3 > $D/summary.txt
python3 versions_summary.py $D/guided4a-versions.jsonl $D/guided4b-versions.jsonl $D/guided4c-versions.jsonl --wrong v3 > $D/summary-guided4.txt
python3 versions_summary.py $D/heldout4-versions.jsonl --wrong v3 > $D/summary-heldout4.txt
echo "summaries done $(date '+%H:%M:%S')" >> $D/started.txt
