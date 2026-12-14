#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="ScreenshotRenamer.app"
BIN="ScreenshotRenamer"
SRC="ScreenshotRenamer.swift"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "❌ swiftc not found."
  echo "   Install Apple's Command Line Tools first, then re-run this script:"
  echo "     xcode-select --install"
  exit 1
fi

echo "🔨 Compiling $SRC ..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"

swiftc -O "$SRC" -o "$APP/Contents/MacOS/$BIN" -framework Cocoa -framework Vision

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ScreenshotRenamer</string>
  <key>CFBundleDisplayName</key><string>Screenshot Renamer</string>
  <key>CFBundleIdentifier</key><string>me.jamestobias.screenshotrenamer</string>
  <key>CFBundleVersion</key><string>1.0</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>ScreenshotRenamer</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>Built locally</string>
</dict>
</plist>
PLIST

echo "✅ Built $APP"
echo ""
echo "Next steps:"
echo "  • Launch it now:   open \"$APP\""
echo "  • Move it to your Applications folder if you like."
echo "  • To auto-start at login: System Settings → General → Login Items → + → pick ScreenshotRenamer.app"
