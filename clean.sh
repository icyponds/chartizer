#!/bin/bash
# Removes build output (the Swift package's .build and build/rust, the generated iOS project and dist). ./build.sh and
# ./build-ios.sh recreate them. The installed app (/Applications/Chartizer.app, from ./build.sh --install) isn't touched.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf apps/apple/.build apps/apple/build apps/apple/ios/ChartizerMobile.xcodeproj
rm -rf dist
echo "Removed apps/apple/.build, apps/apple/build, apps/apple/ios/ChartizerMobile.xcodeproj and dist"
