#!/bin/bash
# Builds Chartizer.app into ./dist. Needs Xcode Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --arch arm64 --disable-index-store
APP=dist/Chartizer.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp .build/release/Chartizer "$APP/Contents/MacOS/Chartizer"
strip -x "$APP/Contents/MacOS/Chartizer" || true
# SwiftPM records the deployment target as the SDK version too, which makes macOS run the app in its compatibility
# look (no Liquid Glass). Record the SDK it was really built with.
SDKV=$(xcrun --show-sdk-version)
vtool -set-build-version macos 14.0 "$SDKV" -replace -output "$APP/Contents/MacOS/Chartizer" "$APP/Contents/MacOS/Chartizer"
cp .build/release/chartizer-mcp "$APP/Contents/MacOS/chartizer-mcp"
strip -x "$APP/Contents/MacOS/chartizer-mcp" || true
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Chartizer</string>
  <key>CFBundleIdentifier</key><string>local.chartizer</string>
  <key>CFBundleExecutable</key><string>Chartizer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force -s - "$APP"
du -sh "$APP"
echo "Built $APP"
