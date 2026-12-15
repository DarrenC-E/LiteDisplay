#!/bin/bash
# Build LiteDisplay.app with the Swift toolchain only (no Xcode project).
#   ./build.sh            build into .build/LiteDisplay.app
#   ./build.sh install    also copy to ~/Applications
# Optional: SIGN_ID="My Cert" to sign with a stable identity (keeps the Accessibility grant across rebuilds);
#           BUNDLE_ID=com.example.litedisplay to change the bundle identifier.
set -euo pipefail
cd "$(dirname "$0")"
BUNDLE_ID="${BUNDLE_ID:-io.github.litedisplay}"
APP=".build/LiteDisplay.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/LiteDisplay.icns "$APP/Contents/Resources/"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -o "$APP/Contents/MacOS/LiteDisplay" Sources/main.swift
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>LiteDisplay</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
<key>CFBundleExecutable</key><string>LiteDisplay</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>LiteDisplay</string>
<key>CFBundleShortVersionString</key><string>0.3</string>
<key>CFBundleVersion</key><string>3</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PL
codesign --force --sign "${SIGN_ID:--}" "$APP"
if [ "${1:-}" = "install" ]; then
  mkdir -p ~/Applications; rm -rf ~/Applications/LiteDisplay.app; cp -R "$APP" ~/Applications/
  echo "installed → ~/Applications/LiteDisplay.app"
fi
echo "built $APP"
