#!/bin/bash
# Builds "Receipt Checker.app" (works on Intel and Apple Silicon Macs) and a zip for GitHub releases.
# Usage: ./build.sh            -> build/Receipt Checker.app and build/ReceiptChecker.zip
set -euo pipefail
cd "$(dirname "$0")"

VERSION="$(cat VERSION)"
REPO="${RC_REPO:-hughhellings/receipt-checker}"
APP="build/Receipt Checker.app"
TMP="$(mktemp -d)"

rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling version $VERSION…"
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos12" -module-name ReceiptChecker Sources/*.swift -o "$TMP/rc-$arch"
done
lipo -create "$TMP/rc-arm64" "$TMP/rc-x86_64" -output "$APP/Contents/MacOS/ReceiptChecker"

cp -R Resources/web "$APP/Contents/Resources/web"

echo "Drawing the icon…"
swiftc -O tools/make-icon.swift -o "$TMP/make-icon"
"$TMP/make-icon" "$TMP/icon.png"
ICONSET="$TMP/AppIcon.iconset"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Receipt Checker</string>
  <key>CFBundleDisplayName</key><string>Receipt Checker</string>
  <key>CFBundleIdentifier</key><string>io.github.receiptchecker</string>
  <key>CFBundleExecutable</key><string>ReceiptChecker</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.finance</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Private. Your receipts never leave this Mac.</string>
  <key>RCUpdateRepo</key><string>$REPO</string>
</dict>
</plist>
PLIST

# Ad-hoc signature so macOS will run it (no Apple developer account needed).
codesign --force --deep --sign - "$APP"

(cd build && ditto -c -k --keepParent "Receipt Checker.app" ReceiptChecker.zip)
rm -rf "$TMP"
echo "Built $APP (version $VERSION) and build/ReceiptChecker.zip"
