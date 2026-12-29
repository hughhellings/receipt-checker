#!/bin/bash
# Installs (or reinstalls) Receipt Checker into the Applications folder and opens it.
# Run with:  curl -fsSL https://raw.githubusercontent.com/hughhellings/receipt-checker/main/install.sh | bash
set -euo pipefail

REPO="hughhellings/receipt-checker"
URL="https://github.com/$REPO/releases/latest/download/ReceiptChecker.zip"
DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading Receipt Checker…"
curl -fL --progress-bar "$URL" -o "$TMP/ReceiptChecker.zip"
ditto -x -k "$TMP/ReceiptChecker.zip" "$TMP"

if pgrep -f "Receipt Checker.app/Contents/MacOS/ReceiptChecker" >/dev/null; then
  osascript -e 'tell application "Receipt Checker" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do pgrep -f "Receipt Checker.app/Contents/MacOS/ReceiptChecker" >/dev/null || break; sleep 0.5; done
fi
rm -rf "$DEST/Receipt Checker.app"
mv "$TMP/Receipt Checker.app" "$DEST/"
xattr -dr com.apple.quarantine "$DEST/Receipt Checker.app" 2>/dev/null || true

echo "Installed in $DEST. Opening it now…"
open "$DEST/Receipt Checker.app" || { sleep 2; open "$DEST/Receipt Checker.app"; }
