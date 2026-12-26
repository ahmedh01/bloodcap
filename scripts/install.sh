#!/bin/bash
# Builds BloodCap and puts it in /Applications, or in the folder DEST. Takes SIGN_ID, as bundle.sh does.
# An open BloodCap and the helpers of open agent sessions move on to the new version by themselves.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${DEST:-/Applications}/BloodCap.app"
NEXT="${DEST:-/Applications}/.BloodCap-next"
rm -rf "$NEXT"; mkdir "$NEXT"
trap 'rm -rf "$NEXT"' EXIT
APP="$NEXT/BloodCap.app" scripts/bundle.sh

for try in $(seq 60); do
  pgrep -qf "^$APP/Contents/MacOS/bloodcap\$" || break
  case "$(build/bloodcap update-check 2>&1)" in
    ready) break ;;
    busy) [ "$try" -gt 1 ] || echo "BloodCap is recording or exporting. Waiting for it to finish." ;;
    *) echo "The open BloodCap cannot restart itself. Quit it first."; exit 1 ;;
  esac
  [ "$try" -lt 60 ] || { echo "BloodCap is still busy, so nothing was installed. Try again later."; exit 1; }
  sleep 2
done

# In one step: whoever looks finds the old version or the new one, never half of one.
if [ -e "$APP" ]; then mv "$APP" "$NEXT/old.app"; fi
mv "$NEXT/BloodCap.app" "$APP"
echo "installed: $APP"
