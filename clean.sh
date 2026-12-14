#!/bin/bash
# Removes build output (the Swift package's .build and build/rust, the generated iOS project, and everything in dist
# except dist/Chartizer.app, the installed Mac app, which stays). ./build.sh and ./build-ios.sh recreate them.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf apps/apple/.build apps/apple/build apps/apple/ios/ChartizerMobile.xcodeproj
if [ -d dist ]; then
    find dist -mindepth 1 -maxdepth 1 ! -name Chartizer.app -exec rm -rf {} +
fi
echo "Removed apps/apple/.build, apps/apple/build, apps/apple/ios/ChartizerMobile.xcodeproj and dist (except dist/Chartizer.app)"
