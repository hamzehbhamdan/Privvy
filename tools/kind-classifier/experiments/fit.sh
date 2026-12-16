#!/bin/zsh
# Generate, train maxent and score dev-natural, without cv (fast): experiments/fit.sh NAME TEMPLATE_DIR PER [flags]
set -euo pipefail
cd "$(dirname "$0")/../../.."
NAME=$1 TPL=$2 PER=$3; shift 3
E=${EXP:-/Users/someone/scratch/exp}
K=${KC:-tools/kind-classifier/.build/kc5}
N=tools/kind-classifier/Fixtures/dev-natural/dev-natural.items.json
$K generate --templates $TPL --out $E/data/$NAME --per $PER --dev-share 0 "$@" | tail -1
$K train --data $E/data/$NAME --out $E/data/$NAME/maxent.mlmodel --algorithm maxent "$@" 2>&1 | tail -1
$K score --model $E/data/$NAME/maxent.mlmodel --items $N --out-dir $E/preds --name $NAME-maxent "$@" > /dev/null
python3 tools/kind-classifier/analyze.py $E/preds/$NAME-maxent.dev-natural.items.jsonl --name "$NAME maxent natural"
