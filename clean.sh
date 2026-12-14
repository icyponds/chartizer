#!/bin/bash
# Removes build output (the Swift package's .build and build/rust, dist and the generated iOS project). ./build.sh and ./build-ios.sh recreate them.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf apps/apple/.build apps/apple/build dist apps/apple/ios/ChartizerMobile.xcodeproj
echo "Removed apps/apple/.build, apps/apple/build, dist and apps/apple/ios/ChartizerMobile.xcodeproj"
