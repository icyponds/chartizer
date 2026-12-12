#!/bin/bash
# Removes build output (.build, dist and the generated iOS project). ./build.sh and ./build-ios.sh recreate them.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf .build dist ios/ChartizerMobile.xcodeproj
echo "Removed .build, dist and ios/ChartizerMobile.xcodeproj"
