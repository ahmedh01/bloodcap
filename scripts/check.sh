#!/bin/sh
# Records a synthetic project (with a pause and a second clip), then checks the files it makes.
set -eu
cd "$(dirname "$0")/.."
export PATH="$HOME/.blood/bin:$PATH"
T=${1:-$(mktemp -d)}; export BLOODCAP_HOME=$T/home
mkdir -p build; blood build -o build/bloodcap
P=$(./build/bloodcap demo "Pause Test" 2>&1)
dur() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1"; }
near() { awk -v a="$1" -v b="$2" -v t="$3" 'BEGIN{d=a-b;if(d<0)d=-d;exit !(d<=t)}' || { echo "FAIL $4: got $1, want $2"; exit 1; }; echo "ok   $4 ($1 s)"; }
near "$(dur "$P/takes/take-1/screen.mov")" 5.5 0.25 "a 1.5 s pause is left out"
near "$(dur "$P/takes/take-2/screen.mov")" 3.0 0.25 "a second clip records"
cp -R "$BLOODCAP_HOME" "$T/for-ui"; cp -R "$BLOODCAP_HOME" "$T/for-agent"; mkdir -p "$T/ui"
# These share nothing but the binary, so they run side by side.
pids=""
./build/bloodcap export Pause-Test "$T/out.mp4" & pids="$pids $!"
for t in 0.3 2.2 4.6 7.4; do ./build/bloodcap still Pause-Test $t "$T/still-$t.png" & pids="$pids $!"; done
BLOODCAP_HOME="$T/for-ui" ./build/bloodcap ui-check "$T/ui" & pids="$pids $!"
python3 scripts/mcp_check.py build/bloodcap "$T/for-agent" & pids="$pids $!"
for p in $pids; do wait "$p" || { echo "FAIL one of the checks above"; exit 1; }; done
near "$(dur "$T/out.mp4")" 8.5 0.35 "both clips export as one movie"
echo "files in $T"
