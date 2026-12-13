#!/bin/bash
# Builds the iOS app as an unsigned .ipa for sideloading: dist/Chartizer-iOS.ipa.
# Needs Xcode (with the iOS platform) and XcodeGen (brew install xcodegen). Sign it when you install it
# (AltStore, SideStore, Sideloadly or Xcode; see README, "iPhone and iPad").
#   ./build-ios.sh          device build → dist/Chartizer-iOS.ipa
#   ./build-ios.sh sim      simulator build → dist/Chartizer-iOS-sim.app (xcrun simctl install booted …)
# The Rust core (required) is built by the project's "Rust core" build phase (scripts/build-rust-core.sh, needs
# rustup with the iOS targets).
set -euo pipefail
cd "$(dirname "$0")"
DD=$(mktemp -d /tmp/chartizer-ios.XXXXXX)          # DerivedData, deleted when done to keep the disk small
trap 'rm -rf "$DD"' EXIT
(cd ios && xcodegen generate --quiet)
mkdir -p dist
if [[ "${CHARTIZER_RUST_CORE:-}" == "0" ]]; then
  echo "error: CHARTIZER_RUST_CORE=0 (the Swift-only app) is gone: the app needs the Rust core." >&2
  exit 1
fi
if [[ "${1:-}" == "sim" ]]; then
  xcodebuild -quiet -project ios/ChartizerMobile.xcodeproj -scheme Chartizer -configuration Release \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" build
  rm -rf dist/Chartizer-iOS-sim.app
  cp -R "$DD/Build/Products/Release-iphonesimulator/Chartizer.app" dist/Chartizer-iOS-sim.app
  echo "Built dist/Chartizer-iOS-sim.app"
  exit 0
fi
xcodebuild -quiet -project ios/ChartizerMobile.xcodeproj -scheme Chartizer -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
STAGE="$DD/ipa"
mkdir -p "$STAGE/Payload"
cp -R "$DD/Build/Products/Release-iphoneos/Chartizer.app" "$STAGE/Payload/"
rm -f dist/Chartizer-iOS.ipa
(cd "$STAGE" && zip -qr -y "$OLDPWD/dist/Chartizer-iOS.ipa" Payload)
du -h dist/Chartizer-iOS.ipa
echo "Built dist/Chartizer-iOS.ipa (unsigned)"
