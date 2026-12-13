#!/bin/bash
# Builds the Rust core's C ABI (core/chartizer-ffi) as a static library for the Mac and iOS apps and packages it as
# build/rust/ChartizerFFI.xcframework (gitignored), with the hand-written header in core/chartizer-ffi/include.
# build.sh / build-ios.sh run it when CHARTIZER_RUST_CORE=1 (off by default: the apps then don't link it at all).
#   scripts/build-rust-core.sh          every slice: macOS (arm64 + x86_64), iOS device (arm64), simulator (arm64 + x86_64)
#   scripts/build-rust-core.sh macos    the macOS slice only;   scripts/build-rust-core.sh ios   the two iOS slices
# Needs rustup with the targets: rustup target add aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios
#   aarch64-apple-ios-sim x86_64-apple-ios. Cargo's output goes to core/target (or $CARGO_TARGET_DIR).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
WHAT=${1:-all}
OUT=build/rust
INC=core/chartizer-ffi/include
TARGET_DIR=${CARGO_TARGET_DIR:-$ROOT/core/target}

# The header is hand-written (no cbindgen needed): every exported function must be declared in it.
missing=0
for f in $(grep -ho 'pub extern "C" fn [a-z_0-9]*' core/chartizer-ffi/src/*.rs | awk '{print $5}'); do
  grep -q "[ *]$f(" "$INC/chartizer_ffi.h" || { echo "$INC/chartizer_ffi.h: $f is missing" >&2; missing=1; }
done
[ $missing = 0 ] || exit 1

build() {   # target → its static library's path
  local t=$1
  case $t in
    *-apple-darwin) export MACOSX_DEPLOYMENT_TARGET=14.0 ;;
    *-apple-ios*) export IPHONEOS_DEPLOYMENT_TARGET=17.0 ;;
  esac
  (cd core && cargo rustc -q -p chartizer-ffi --lib --release --target "$t" --crate-type staticlib) >&2
  echo "$TARGET_DIR/$t/release/libchartizer_ffi.a"
}

slice() {   # name, targets… → $OUT/lib/<name>/libchartizer_ffi.a (one fat library per platform)
  local name=$1; shift
  local libs=()
  for t in "$@"; do libs+=("$(build "$t")"); done
  mkdir -p "$OUT/lib/$name"
  lipo -create "${libs[@]}" -output "$OUT/lib/$name/libchartizer_ffi.a"
  strip -S -x "$OUT/lib/$name/libchartizer_ffi.a" 2>/dev/null || true
}

case $WHAT in
  macos) slice macos aarch64-apple-darwin x86_64-apple-darwin ;;
  ios) slice ios aarch64-apple-ios; slice ios-simulator aarch64-apple-ios-sim x86_64-apple-ios ;;
  all) slice macos aarch64-apple-darwin x86_64-apple-darwin
       slice ios aarch64-apple-ios; slice ios-simulator aarch64-apple-ios-sim x86_64-apple-ios ;;
  *) echo "usage: $0 [all|macos|ios]" >&2; exit 2 ;;
esac

# The xcframework holds every slice built so far (SwiftPM reads its macOS slice, Xcode the iOS ones).
args=()
for name in macos ios ios-simulator; do
  if [ -f "$OUT/lib/$name/libchartizer_ffi.a" ]; then args+=(-library "$OUT/lib/$name/libchartizer_ffi.a" -headers "$INC"); fi
done
rm -rf "$OUT/ChartizerFFI.xcframework"
xcodebuild -create-xcframework "${args[@]}" -output "$OUT/ChartizerFFI.xcframework" >/dev/null
echo "Built $OUT/ChartizerFFI.xcframework ($(ls "$OUT/ChartizerFFI.xcframework" | grep -v Info.plist | tr '\n' ' '))"
