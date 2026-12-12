#!/bin/zsh
# Builds Shotski.app into build/ and installs it to ~/Applications.
#
#   ./build.sh                 build for this Mac, sign, install
#   ./build.sh --no-install    build and sign only
#   UNIVERSAL=1 ./build.sh     Apple silicon + Intel in one app
#
# Optional settings go in .local.env (ignored by git), for example:
#   BUNDLE_ID=com.yourname.shotski
#   SIGN_IDENTITY="Shotski Local Signing"     # see scripts/make-signing-identity.sh
#
# Without SIGN_IDENTITY the app is signed ad hoc. That runs fine, but macOS forgets the
# Screen Recording permission after every rebuild. A local signing identity fixes that.
set -e
cd "$(dirname "$0")"
[ -f .local.env ] && source ./.local.env

VERSION=$(cat VERSION)
BUNDLE_ID=${BUNDLE_ID:-io.github.chadrosh.Shotski}
INSTALL=1
[[ "$1" == "--no-install" ]] && INSTALL=0

APP=build/Shotski.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ "$UNIVERSAL" == 1 ]]; then
  swift build -c release --triple arm64-apple-macosx15.0
  swift build -c release --triple x86_64-apple-macosx15.0
  lipo -create -output "$APP/Contents/MacOS/Shotski" \
    .build/arm64-apple-macosx/release/Shotski .build/x86_64-apple-macosx/release/Shotski
else
  swift build -c release
  cp .build/release/Shotski "$APP/Contents/MacOS/Shotski"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Shotski</string>
  <key>CFBundleDisplayName</key><string>Shotski</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Shotski</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Dangerous Human LLC. MIT License.</string>
  <key>NSMicrophoneUsageDescription</key><string>Shotski records your voice into videos when you pick a microphone.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Shotski takes the screenshots and recordings you ask for.</string>
</dict></plist>
PLIST

# Hardened runtime is required for notarization; the entitlement lets videos record a microphone.
SIGN_FLAGS=(--force --options runtime --entitlements Shotski.entitlements)
[[ "$TIMESTAMP" == 1 ]] && SIGN_FLAGS+=(--timestamp)
if [[ -n "$SIGN_IDENTITY" ]]; then
  codesign "${SIGN_FLAGS[@]}" -s "$SIGN_IDENTITY" "$APP"
else
  echo "No SIGN_IDENTITY set: signing ad hoc (macOS will ask for Screen Recording again after rebuilds)."
  codesign "${SIGN_FLAGS[@]}" -s - "$APP"
fi
echo "Built $APP ($VERSION, $BUNDLE_ID)"

if [[ $INSTALL == 1 ]]; then
  mkdir -p ~/Applications
  pkill -x Shotski 2>/dev/null || true
  rm -rf ~/Applications/Shotski.app
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/Shotski.app"
fi
