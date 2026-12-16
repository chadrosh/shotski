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
# Releases must not pick up this Mac's personal settings.
if [[ "$SHOTSKI_RELEASE" != 1 && -f .local.env ]]; then source ./.local.env; fi

VERSION=$(cat VERSION)
BUNDLE_ID=${BUNDLE_ID:-io.github.chadrosh.Shotski}
INSTALL=1
case "$1" in
  "") ;;
  --no-install) INSTALL=0 ;;
  *) echo "Unknown option $1 (did you mean --no-install?)"; exit 64 ;;
esac

# Replacing the app while it runs could cut off a recording or lose an edit.
check_not_running() {
  if pgrep -xq Shotski; then
    echo "Shotski is running. Quit it from its menu-bar icon (right-click → Quit Shotski), then run this again."
    echo "To build without installing: ./build.sh --no-install"
    exit 1
  fi
}
if [[ $INSTALL == 1 ]]; then check_not_running; fi

APP=build/Shotski.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# The app is built without the command-line test hooks (see Tools in Settings.swift), in a folder of its own,
# so .build/release/Shotski stays the test binary.
# One-chip and two-chip builds don't share a folder: rebuilding after switching between them fails.
OUT=.build/app; [[ "$UNIVERSAL" == 1 ]] && OUT=.build/app-universal
BUILD=(swift build -c release --scratch-path $OUT -Xswiftc -DSHOTSKI_APP)
if [[ "$UNIVERSAL" == 1 ]]; then
  $BUILD --triple arm64-apple-macosx15.0
  $BUILD --triple x86_64-apple-macosx15.0
  lipo -create -output "$APP/Contents/MacOS/Shotski" \
    $OUT/arm64-apple-macosx/release/Shotski $OUT/x86_64-apple-macosx/release/Shotski
else
  $BUILD
  cp $OUT/release/Shotski "$APP/Contents/MacOS/Shotski"
fi
# A message only the test hooks contain. (check.sh makes sure it's still in the test binary.)
if grep -aq "width and height must be more than 0" "$APP/Contents/MacOS/Shotski"; then
  echo "The test hooks were built into the app. Something is wrong with this build."; exit 1
fi
cp Resources/AppIcon.icns LICENSE "$APP/Contents/Resources/"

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
  check_not_running       # it may have been opened during the build
  mkdir -p ~/Applications
  rm -rf ~/Applications/.Shotski-new.app
  cp -R "$APP" ~/Applications/.Shotski-new.app
  rm -rf ~/Applications/Shotski.app
  mv ~/Applications/.Shotski-new.app ~/Applications/Shotski.app
  echo "Installed ~/Applications/Shotski.app"
fi
