#!/bin/zsh
# Builds Shotski and runs the self-tests that need no screen permissions.
# They use made-up data in a temporary folder, never your own library or captures.
#   scripts/check.sh                 build, run the automated tests, render the demo through the real editor
#   scripts/check.sh tall.png        also run the scrolling-capture stitch test on a tall image
set -e
cd "$(dirname "$0")/.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "→ build"
swift build -c release        # not piped: a pipe would hide a failed build

echo "→ automated tests"
.build/release/Shotski --regressions

echo "→ wrong arguments are refused"
for bad in "--grab 0 0 1" "--rec 0 0 10 10 1 avi" "--gif only-one" "--no-such-option"; do
  code=0; .build/release/Shotski ${=bad} 2>/dev/null || code=$?
  [ $code = 64 ] || { echo "\"$bad\" exited with $code instead of 64"; exit 1; }
done
code=0; .build/release/Shotski --gif /nonexistent.mp4 "$TMP/x.gif" 2>/dev/null || code=$?
[ $code = 1 ] || { echo "a missing video exited with $code instead of 1"; exit 1; }

# build.sh looks for this text to prove the hooks aren't in Shotski.app, so it has to be here.
grep -aq "width and height must be more than 0" .build/release/Shotski || { echo "update the test-hook marker in build.sh and check.sh"; exit 1; }

echo "→ demo render"
.build/release/Shotski --demo "$TMP/demo.gif"
[ -s "$TMP/demo.gif" ] || { echo "demo GIF missing"; exit 1; }

if [ -n "$1" ]; then
  echo "→ stitch test"
  .build/release/Shotski --stitch "$1" "$TMP/stitched.png" || { echo "stitch test: output differs from the original"; exit 1; }
fi
echo "✓ all checks passed"
