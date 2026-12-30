#!/bin/bash
# Builds Defrost.app into build/. With --install it also replaces ~/Applications/Defrost.app and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Defrost
BIN="$(swift build -c release --show-bin-path)/Defrost"
APP="build/Defrost.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Defrost"
if [ ! -f build/Defrost.icns ] || [ scripts/icon.swift -nt build/Defrost.icns ]; then
  swift scripts/icon.swift build/Defrost.iconset
  iconutil -c icns build/Defrost.iconset -o build/Defrost.icns
fi
cp build/Defrost.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.defrost</string>
  <key>CFBundleName</key><string>Defrost</string>
  <key>CFBundleExecutable</key><string>Defrost</string>
  <key>CFBundleIconFile</key><string>Defrost</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.8</string>
  <key>CFBundleVersion</key><string>12</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Defrost lists the tabs of this browser and closes the ones you tick.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Defrost looks for old installers and big files you no longer use.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Defrost looks for big files you no longer use.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Defrost looks for old installers and big files you no longer use.</string>
</dict></plist>
PLIST
# Signed for the Mac that builds it. There is no developer certificate, so a copy sent to another Mac is blocked there.
codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
if [ "${1:-}" = "--install" ]; then
  DEST="$HOME/Applications/Defrost.app"
  # Ask the running copy to quit first, so that it resumes anything it has paused.
  if pgrep -x Defrost >/dev/null; then osascript -e 'tell application id "local.defrost" to quit' >/dev/null 2>&1 || true; for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Defrost >/dev/null || break; sleep 0.5; done; fi
  mkdir -p "$HOME/Applications"; rm -rf "$DEST"; cp -R "$APP" "$DEST"
  # macOS can refuse for a moment while the old copy is still closing.
  for i in 1 2 3 4 5; do open "$DEST" 2>/dev/null && break; [ $i = 5 ] && { echo "Installed $DEST, but it did not open"; exit 1; }; sleep 1; done
  echo "Installed and opened $DEST"
fi
