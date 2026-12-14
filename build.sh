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

swiftc -O "$SRC" -o "$APP/Contents/MacOS/$BIN" -framework Cocoa -framework Vision -framework ServiceManagement

# App icon: drop a 1024x1024 AppIcon.png next to this script and it's turned into
# AppIcon.icns automatically. Without it the app just uses the generic icon.
if [ -f AppIcon.png ]; then
  echo "🎨 Building app icon from AppIcon.png ..."
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -s format png -z $s $s AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -s format png -z $((s*2)) $((s*2)) AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  rm -rf "$(dirname "$ICONSET")"
fi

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
  <key>CFBundleIconFile</key><string>AppIcon</string>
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
echo "  • Install/replace (use ditto, not mv):"
echo "      killall ScreenshotRenamer 2>/dev/null; ditto \"$APP\" /Applications/$APP && open /Applications/$APP"
echo "  • It turns on Start at Login by itself the first time it runs (toggle it in the menu-bar menu)."
