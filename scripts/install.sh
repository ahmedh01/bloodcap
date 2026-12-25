#!/bin/bash
# Builds BloodCap and puts it in /Applications. Takes SIGN_ID, as bundle.sh does.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=/Applications/BloodCap.app
if pgrep -qf "^$APP/Contents/MacOS/bloodcap\$"; then echo "BloodCap is open. Quit it first."; exit 1; fi
APP="$APP" exec scripts/bundle.sh
