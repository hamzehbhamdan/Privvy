#!/bin/zsh
# Builds the type classifier tool (tools/kind-classifier) as one command-line binary, without Xcode and without
# touching the app. It links the MoneyCore library the Ask eval harness builds (tools/ask-eval/build.sh brings it up
# to date) and uses the harness's synthetic world (World.swift). Create ML and NaturalLanguage are the OS's own.
#
#   tools/kind-classifier/build.sh && tools/kind-classifier/.build/kind-classifier help
set -euo pipefail
cd "$(dirname "$0")/../.."
tools/ask-eval/build.sh > /dev/null
OUT=tools/kind-classifier/.build
mkdir -p "$OUT"
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macos27.0 -suppress-warnings \
    -I tools/ask-eval/.build -L tools/ask-eval/.build -lMoneyCore \
    tools/ask-eval/.build/Generated.swift tools/ask-eval/Sources/World.swift tools/kind-classifier/Sources/*.swift \
    -o "${KIND_CLASSIFIER_BIN:-$OUT/kind-classifier}"
echo "Built ${KIND_CLASSIFIER_BIN:-$OUT/kind-classifier}"
