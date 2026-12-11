#!/bin/zsh
# Builds Shotski and runs the self-tests that need no screen permissions.
#   scripts/check.sh                 build + render the demo through the real editor
#   scripts/check.sh tall.png        also run the scrolling-capture stitch test on a tall image
set -e
cd "$(dirname "$0")/.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "→ build"
swift build -c release 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | tail -3

echo "→ demo render"
.build/release/Shotski --demo "$TMP/demo.gif"
[ -s "$TMP/demo.gif" ] || { echo "demo GIF missing"; exit 1; }

if [ -n "$1" ]; then
  echo "→ stitch test"
  OUT=$(.build/release/Shotski --stitch "$1" "$TMP/stitched.png")
  echo "$OUT"
  echo "$OUT" | grep -q "pixels differing: 0 " || { echo "stitch test: output differs from the original"; exit 1; }
fi
echo "✓ all checks passed"
