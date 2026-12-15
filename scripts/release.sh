#!/bin/zsh
# Builds a signed, notarized, stapled Shotski-<version>.dmg in dist/, ready to upload to a GitHub release.
#
# One-time setup (see RELEASING.md):
#   1. A "Developer ID Application" certificate in your keychain (Apple Developer account).
#   2. Notary credentials saved once:
#        xcrun notarytool store-credentials shotski-notary --apple-id you@example.com --team-id TEAMID
#      (it asks for an app-specific password from appleid.apple.com)
#
# Then:
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" BUNDLE_ID=com.yourname.shotski scripts/release.sh
set -e
cd "$(dirname "$0")/.."
[ -f .release.env ] && source ./.release.env     # optional, ignored by git: DEVELOPER_ID, BUNDLE_ID, NOTARY_PROFILE

: ${DEVELOPER_ID:?Set DEVELOPER_ID to your \"Developer ID Application: Name (TEAMID)\" identity}
: ${BUNDLE_ID:?Set BUNDLE_ID, e.g. com.yourname.shotski}
NOTARY_PROFILE=${NOTARY_PROFILE:-shotski-notary}
VERSION=$(cat VERSION)
APP=build/Shotski.app
DMG=dist/Shotski-$VERSION.dmg
STAGE=$(mktemp -d); trap 'rm -rf "$STAGE" dist/Shotski-notarize.zip' EXIT

fail() { echo "✗ $1"; exit 1; }
# is "what" "expected" "actual"
is() { [[ "$2" == "$3" ]] || fail "$1 is \"$3\", expected \"$2\""; }
signer() { codesign -dvv "$1" 2>&1 | sed -n 's/^Authority=//p' | head -1; }

[[ "$DEVELOPER_ID" == "Developer ID Application: "* ]] || fail "DEVELOPER_ID must start with \"Developer ID Application: \""
security find-identity -v -p codesigning | grep -qF "\"$DEVELOPER_ID\"" || fail "Can't find \"$DEVELOPER_ID\" in your keychain."
[[ -z "$(git status --porcelain)" ]] || fail "There are uncommitted changes. Commit them first, so the release matches the source."

echo "== Test"
scripts/check.sh

echo "== Build (universal, Developer ID)"
SHOTSKI_RELEASE=1 UNIVERSAL=1 TIMESTAMP=1 SIGN_IDENTITY="$DEVELOPER_ID" BUNDLE_ID="$BUNDLE_ID" ./build.sh --no-install
codesign --verify --strict --verbose=2 "$APP"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
is "Bundle ID" "$BUNDLE_ID" "$(plist CFBundleIdentifier)"
is "Version" "$VERSION" "$(plist CFBundleShortVersionString)"
is "App signer" "$DEVELOPER_ID" "$(signer "$APP")"
lipo "$APP/Contents/MacOS/Shotski" -verify_arch arm64 x86_64 || fail "The app isn't universal"

echo "== Notarize the app"
mkdir -p dist
ditto -c -k --keepParent "$APP" dist/Shotski-notarize.zip
xcrun notarytool submit dist/Shotski-notarize.zip --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"
rm dist/Shotski-notarize.zip

echo "== Make the DMG"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Shotski $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
codesign --timestamp -s "$DEVELOPER_ID" "$DMG"

echo "== Notarize the DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"

echo "== Check it like a downloader's Mac would"
is "DMG signer" "$DEVELOPER_ID" "$(signer "$DMG")"
xcrun stapler validate "$APP"
xcrun stapler validate "$DMG"
spctl -a -t open --context context:primary-signature -v "$DMG"
spctl -a -t exec -v "$APP"

echo
echo "Done: $DMG"
shasum -a 256 "$DMG"
