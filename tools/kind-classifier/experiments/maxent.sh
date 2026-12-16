#!/bin/zsh
# One maxent experiment: generate from a template folder, train, score dev-natural, then five-fold template cv.
#   experiments/maxent.sh NAME TEMPLATE_DIR [PER] [extra flags for generate and cv, e.g. --plain-pools]
set -euo pipefail
cd "$(dirname "$0")/../../.."
NAME=$1 TPL=$2 PER=${3:-12}; shift 3 2>/dev/null || shift $#
E=${EXP:-/Users/someone/scratch/exp}
K=${KC:-tools/kind-classifier/.build/kc2}
N=tools/kind-classifier/Fixtures/dev-natural/dev-natural.items.json
$K generate --templates $TPL --out $E/data/$NAME --per $PER --dev-share 0 "$@" | tail -1
$K train --data $E/data/$NAME --out $E/data/$NAME/maxent.mlmodel --algorithm maxent "$@" 2>&1 | tail -1
$K score --model $E/data/$NAME/maxent.mlmodel --items $N --out-dir $E/preds --name $NAME-maxent "$@" > /dev/null
python3 tools/kind-classifier/analyze.py $E/preds/$NAME-maxent.dev-natural.items.jsonl --name "$NAME maxent natural"
$K cv --templates $TPL --folds 5 --per $PER --algorithm maxent "$@" 2>&1 | grep -E "^dev:|cutoff for" | tr '\n' ' '; echo
