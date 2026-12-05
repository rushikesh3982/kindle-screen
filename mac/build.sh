#!/bin/sh
# Builds "Kindle Screen.app" into ./build
set -e
cd "$(dirname "$0")"
APP="build/Kindle Screen.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -swift-version 5 -O \
  -import-objc-header Sources/CGVirtualDisplayPrivate.h \
  Sources/VirtualDisplay.swift Sources/Capture.swift Sources/FrameStore.swift \
  Sources/HTTPServer.swift Sources/main.swift \
  -framework AppKit -framework CoreGraphics -framework ScreenCaptureKit \
  -framework Network -framework ImageIO -framework Security -framework ServiceManagement -framework IOKit \
  -o "$APP/Contents/MacOS/KindleScreen"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.kindlescreen</string>
  <key>CFBundleName</key><string>Kindle Screen</string>
  <key>CFBundleDisplayName</key><string>Kindle Screen</string>
  <key>CFBundleExecutable</key><string>KindleScreen</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Kindle Screen shows the Kindle display's contents on your Kindle.</string>
</dict>
</plist>
EOF

# Sign with the local certificate if it exists (keeps the Screen Recording permission across
# rebuilds); otherwise ad-hoc.
ID=$(security find-identity -p codesigning 2>/dev/null | awk '/"Kindle Screen Local Signing"/ {print $2; exit}')
codesign --force --sign "${ID:--}" --identifier local.kindlescreen "$APP"
echo "built: $APP"

# Install into /Applications (pass --no-install to skip).
if [ "$1" != "--no-install" ]; then
  rm -rf "/Applications/Kindle Screen.app"
  ditto "$APP" "/Applications/Kindle Screen.app"
  rm -rf "$APP" # keep only one copy, so Spotlight can't open a second instance
  echo "installed: /Applications/Kindle Screen.app"
fi
