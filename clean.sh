#!/bin/bash
# Removes regenerable build output inside the project: each app's own script (apps/<app>/clean.sh) knows its output.
#   ./clean.sh mac       the Swift package's .build, the macOS Rust core slice, dist/Chartizer.app
#   ./clean.sh ios       the generated Xcode project, the iOS Rust core slices, dist/Chartizer-iOS*
#   ./clean.sh apple     both, and all of apps/apple/build
#   ./clean.sh linux     apps/linux/target and CI's packaging leftovers
#   ./clean.sh windows   MSBuild's bin and obj in apps/windows/Chartizer
#   ./clean.sh android   Gradle's build folders, app/src/main/jniLibs, the Android Rust targets' output
#   ./clean.sh core      core/target (every Rust target's output, the MCP bridge, the Windows DLL)
#   ./clean.sh all       everything above, and dist
# Prints each folder removed and the space freed. Never touches /Applications, user data (~/Library/…, settings,
# caches), $CHARTIZER_DIST / $CARGO_TARGET_DIR folders elsewhere, or anything outside this repository or tracked by
# git (scripts/clean-lib.sh refuses those).
set -euo pipefail
cd "$(dirname "$0")"
usage() {
  echo "usage: ./clean.sh mac|ios|apple|linux|windows|android|core|all" >&2
  sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//' >&2
}
clean_core() {
  source scripts/clean-lib.sh
  remove core/target
  clean_report core
}
[[ $# -le 1 ]] || { usage; exit 2; }
case ${1:-} in
  mac|ios|apple) exec apps/apple/clean.sh "$1" ;;
  linux|windows|android) exec "apps/$1/clean.sh" ;;
  core) clean_core ;;
  all)
    TALLY=$(mktemp "${TMPDIR:-/tmp}/chartizer-clean.XXXXXX")
    trap 'rm -f "$TALLY"' EXIT
    export CHARTIZER_CLEAN_TALLY=$TALLY
    apps/apple/clean.sh apple
    for app in linux windows android; do "apps/$app/clean.sh"; done
    (clean_core)
    source scripts/clean-lib.sh
    CHARTIZER_CLEAN_TALLY= ; remove dist
    total=$(awk -v k="$CLEAN_FREED" '{ k += $1 } END { print k }' "$TALLY")
    echo "all: freed $(clean_human "$total")"
    ;;
  -h|--help) usage; exit 0 ;;
  *) usage; exit 2 ;;
esac
