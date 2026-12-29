#!/bin/bash
# Measures dist/SayChord.app with a separate data folder. Your settings and history are not touched.
# usage: scripts/bench.sh [<Qwen3 model folder> <audio file>...]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="dist/SayChord.app"
BIN="$APP/Contents/MacOS/SayChord"
export LITE_DATA_DIR="$(mktemp -d)"

echo "$(sw_vers -productVersion), $(sysctl -n machdep.cpu.brand_string), $(($(sysctl -n hw.memsize) / 1073741824)) GB"
echo "app size: $(du -sk "$APP" | awk '{printf "%.1f MB", $1 / 1024}')"
echo "launch until ready, five times, then 20 s idle:"
for _ in 1 2 3 4; do LITE_BENCH=2 "$BIN"; done
LITE_BENCH=20 "$BIN"
if [ $# -ge 2 ]; then
  # Loading can add a file to the model folder, so use a copy (APFS clone, takes no space).
  MODEL="$LITE_DATA_DIR/model"
  cp -cRL "$1" "$MODEL"
  shift
  echo "local recognition, the first line includes loading the model:"
  "$BIN" --transcribe "$MODEL" "$@"
fi
