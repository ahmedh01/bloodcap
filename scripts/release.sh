#!/bin/bash
# Makes build/release/BloodCap-VERSION.dmg, which opens on any Mac without a warning, and a .zip for BloodCap's own
# updates. It publishes nothing.
#   scripts/release.sh          needs a "Developer ID Application" certificate, and once:
#                               xcrun notarytool store-credentials bloodcap
#   scripts/release.sh --try    makes the same file without Apple's approval, to see that it works here
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=build/release
KEYS=(--keychain-profile "${NOTARY_PROFILE:-bloodcap}")
TRY=""; [ "${1:-}" != "--try" ] || TRY=1

if [ -z "$TRY" ]; then
  [ -z "$(git status --porcelain)" ] || { echo "There are changes that are not committed. Commit them first."; exit 1; }
  if [ -z "${SIGN_ID:-}" ]; then
    ALL="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)".*/\1/p' | sort -u)"
    [ -n "$ALL" ] || { echo "This Mac has no \"Developer ID Application\" certificate. Make one in Xcode: Settings, Accounts, Manage Certificates, +."; exit 1; }
    [ "$(echo "$ALL" | wc -l)" -eq 1 ] || { echo "There are several certificates. Put the one to use in SIGN_ID:"; echo "$ALL"; exit 1; }
    SIGN_ID="$ALL"
  fi
  xcrun notarytool history "${KEYS[@]}" > /dev/null 2>&1 || { echo "Apple's notary service does not know you yet. Run: xcrun notarytool store-credentials bloodcap"; exit 1; }
fi
export SIGN_ID="${SIGN_ID:-}"

# Sends a file to Apple and waits for the answer, usually a few minutes.
approve() {
  local said id
  said="$(xcrun notarytool submit "$1" "${KEYS[@]}" --wait 2>&1)" || { echo "$said"; exit 1; }
  if ! grep -q "status: Accepted" <<< "$said"; then
    echo "$said"
    id="$(sed -n 's/^ *id: //p' <<< "$said" | head -1)"
    [ -z "$id" ] || xcrun notarytool log "$id" "${KEYS[@]}"
    echo "Apple did not accept $1."; exit 1
  fi
}

rm -rf "$OUT"; mkdir -p "$OUT/disk"
APP="$OUT/disk/BloodCap.app" scripts/bundle.sh
VERSION="$(build/bloodcap version 2>&1)"
DMG="$OUT/BloodCap-$VERSION.dmg"

# The app carries its own approval too, so it also opens the first time without a network.
if [ -z "$TRY" ]; then
  ditto -c -k --keepParent "$OUT/disk/BloodCap.app" "$OUT/app.zip"
  approve "$OUT/app.zip"
  xcrun stapler staple -q "$OUT/disk/BloodCap.app"
  rm "$OUT/app.zip"
fi

# What an open BloodCap fetches to update itself.
ditto -c -k --keepParent "$OUT/disk/BloodCap.app" "$OUT/BloodCap-$VERSION.zip"
ln -s /Applications "$OUT/disk/Applications"
hdiutil create -quiet -volname BloodCap -srcfolder "$OUT/disk" -fs APFS -format ULFO "$DMG"
[ -z "$SIGN_ID" ] || codesign --sign "$SIGN_ID" $([ -n "$TRY" ] || echo --timestamp) "$DMG"
if [ -z "$TRY" ]; then
  approve "$DMG"
  xcrun stapler staple -q "$DMG"
  spctl --assess --type open --context context:primary-signature "$DMG"
  spctl --assess --type execute "$OUT/disk/BloodCap.app"
fi
rm -rf "$OUT/disk"
echo "ok: $DMG, and the .zip next to it for updates"
