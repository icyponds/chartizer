#!/bin/bash
# Removes the Mac and iOS apps' build output inside the project; ./build.sh mac and ./build.sh ios make it again.
# Run it as ./clean.sh mac|ios|apple from the repository root (or apps/apple/clean.sh [mac|ios], both when no argument).
#   mac   the Swift package's .build, the macOS Rust core slice (apps/apple/build/rust/lib/macos, core/target/*-apple-darwin),
#         dist/Chartizer.app
#   ios   the generated Xcode project, the iOS Rust core slices (apps/apple/build/rust/lib/ios*, core/target/*-apple-ios*),
#         dist/Chartizer-iOS.ipa and dist/Chartizer-iOS-sim.app
#   (none) both, and all of apps/apple/build
# The xcframework (apps/apple/build/rust/ChartizerFFI.xcframework) goes with either slice: scripts/build-rust-core.sh
# makes it again from the slices left. Never touches the installed app (/Applications/Chartizer.app), user data or
# anything outside the repository (scripts/clean-lib.sh). $CHARTIZER_DIST builds elsewhere are yours to delete.
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/clean-lib.sh
WHAT=${1:-apple}
case $WHAT in
  mac|ios|apple) ;;
  *) echo "usage: ./clean.sh mac|ios|apple" >&2; exit 2 ;;
esac
RUST=apps/apple/build/rust
if [[ $WHAT == mac || $WHAT == apple ]]; then
  remove apps/apple/.build "$RUST/lib/macos" "$RUST/ChartizerFFI.xcframework" \
    core/target/aarch64-apple-darwin core/target/x86_64-apple-darwin dist/Chartizer.app
fi
if [[ $WHAT == ios || $WHAT == apple ]]; then
  remove apps/apple/ios/ChartizerMobile.xcodeproj "$RUST/lib/ios" "$RUST/lib/ios-simulator" "$RUST/ChartizerFFI.xcframework" \
    core/target/aarch64-apple-ios core/target/aarch64-apple-ios-sim core/target/x86_64-apple-ios \
    dist/Chartizer-iOS.ipa dist/Chartizer-iOS-sim.app
fi
[[ $WHAT == apple ]] && remove apps/apple/build
rmdir dist "$RUST/lib" "$RUST" apps/apple/build 2>/dev/null || true   # only those left empty
clean_report "$WHAT"
