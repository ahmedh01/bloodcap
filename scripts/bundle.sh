#!/bin/bash
# Builds build/BloodCap.app. Set SIGN_ID to a code signing identity to keep macOS permissions
# across rebuilds; without it the app is signed ad hoc and macOS asks again after each build.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.blood/bin:$PATH"
APP="${APP:-build/BloodCap.app}"
blood build -o build/bloodcap
VERSION="$(build/bloodcap version 2>&1)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/bloodcap "$APP/Contents/MacOS/bloodcap"
cp assets/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>BloodCap</string>
<key>CFBundleDisplayName</key><string>BloodCap</string>
<key>CFBundleIdentifier</key><string>app.bloodcap.BloodCap</string>
<key>CFBundleExecutable</key><string>bloodcap</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSScreenCaptureUsageDescription</key><string>BloodCap records the screen or window you pick.</string>
<key>NSMicrophoneUsageDescription</key><string>BloodCap records your voice with the screen.</string>
<key>NSCameraUsageDescription</key><string>BloodCap records your camera next to the screen.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>BloodCap turns your speech into captions on this Mac.</string>
</dict></plist>
P
cat > build/entitlements.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.device.audio-input</key><true/>
<key>com.apple.security.device.camera</key><true/>
</dict></plist>
P
# With an identity it is signed as strictly as a release, so that both behave the same. Only a release needs
# Apple's proof of when it was signed.
STRICT=()
[ -z "${SIGN_ID:-}" ] || STRICT=(--options runtime)
case "${SIGN_ID:-}" in "Developer ID Application"*) STRICT+=(--timestamp) ;; esac
codesign --force --sign "${SIGN_ID:--}" ${STRICT[@]+"${STRICT[@]}"} --entitlements build/entitlements.plist "$APP"
codesign --verify --strict "$APP"
echo "ok: $APP"
