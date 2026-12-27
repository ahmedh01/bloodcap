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
# The made-up recording also types a word, an accent, a space and a delete, and pauses. None of that may be kept.
[ "$(cut -d' ' -f2- "$P/takes/take-1/keys.txt" | tr '\n' ' ')" = "⌘S ↓ ↓ ↓ Return " ] || { echo "FAIL kept the wrong keys:"; cat "$P/takes/take-1/keys.txt"; exit 1; }
echo "ok   shortcuts and special keys are kept, and typing is not"
cp -R "$BLOODCAP_HOME" "$T/for-ui"; cp -R "$BLOODCAP_HOME" "$T/for-agent"; mkdir -p "$T/ui"
# These share nothing but the binary, so they run side by side.
pids=""
./build/bloodcap export Pause-Test "$T/out.mp4" & pids="$pids $!"
for t in 0.3 2.2 4.6 7.4; do ./build/bloodcap still Pause-Test $t "$T/still-$t.png" & pids="$pids $!"; done
# A recording killed part way must come back in the app, and must not stop the next one.
(
  export BLOODCAP_HOME="$T/for-ui" BLOODCAP_TRASH="$T/trash"
  mkdir -p "$T/trash"; cp -R "$T/for-ui/Pause-Test" "$T/for-ui/Spare-Project"
  ./build/bloodcap crash-check Pause-Test & crash=$!
  sleep 8; kill -9 $crash; wait $crash 2>/dev/null || true
  exec ./build/bloodcap ui-check "$T/ui"
) & pids="$pids $!"
python3 scripts/mcp_check.py build/bloodcap "$T/for-agent" & pids="$pids $!"
python3 scripts/update_check.py build/bloodcap "$T/update" "$BLOODCAP_HOME" & pids="$pids $!"
python3 scripts/self_update_check.py "$T/self-update" & pids="$pids $!"
./build/bloodcap silence-check "$T/silence" & pids="$pids $!"
mkdir -p "$T/voice"; cp -R "$BLOODCAP_HOME/Pause-Test" "$T/voice/"
( export BLOODCAP_HOME="$T/voice"; ./build/bloodcap voice-check Pause-Test && ./build/bloodcap export Pause-Test "$T/voice.mp4" 720 && python3 scripts/voice_check.py "$T/voice.mp4" ) & pids="$pids $!"
mkdir -p "$T/play"; cp -R "$BLOODCAP_HOME/Pause-Test" "$T/play/"
BLOODCAP_HOME="$T/play" ./build/bloodcap play-check Pause-Test & pids="$pids $!"
mkdir -p "$T/redo-trash"
BLOODCAP_HOME="$T/redo" BLOODCAP_TRASH="$T/redo-trash" ./build/bloodcap redo-check Redo & pids="$pids $!"
for p in $pids; do wait "$p" || { echo "FAIL one of the checks above"; exit 1; }; done
K="$T/for-ui/Pause-Test"
python3 -c 'import json,sys; t=json.load(open(sys.argv[1]))["takes"]; assert t[2]["id"]=="take-3" and t[2]["duration"]>=4.5 and t[2]["zooms"], t' "$K/project.json" || { echo "FAIL a crashed recording is recovered"; exit 1; }
[ "$(ls "$T/redo-trash" | wc -l)" -eq 2 ] || { echo "FAIL recordings deleted while recording or after a crash go to the Trash"; exit 1; }
echo "ok   Redo that goes back to the pause and leaves the bad part out, also after a crash"
echo "ok   a recording deleted while it runs, or after a crash, goes to the Trash"
echo "ok   the time stays right when the video is edited while it plays"
echo "ok   a silent microphone is noticed, and a working one is not"
echo "ok   a crashed recording is recovered with its clicks"
[ -f "$(echo "$T"/trash/*-Spare-Project/project.json)" ] && [ ! -e "$T/for-ui/Spare-Project" ] && [ ! -e "$K/takes/take-4" ] || { echo "FAIL a recording and a project go to the Trash"; exit 1; }
echo "ok   a recording and a project go to the Trash"
near "$(dur "$T"/trash/*-take-4/screen.mov)" 2.5 1.3 "the next one records"
size() { ffprobe -v error -select_streams v -show_entries stream=width,height -of csv=p=0:s=x "$1"; }
W="$K/exports/Pause-Test-16x9.mp4"; V="$K/exports/Pause-Test-9x16.mp4"
[ "$(size "$W") $(size "$V")" = "1920x1080 1080x1920" ] || { echo "FAIL two shapes export: $(size "$W") $(size "$V")"; exit 1; }
near "$(dur "$V")" "$(dur "$W")" 0.05 "one export makes a wide and a tall movie"
near "$(dur "$T/out.mp4")" 8.5 0.35 "both clips export as one movie"
echo "files in $T"
