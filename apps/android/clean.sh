#!/bin/bash
# Removes the Android app's build output inside the project: Gradle's build folders and cache (apps/android/build,
# app/build, .gradle), the Rust libraries copied into app/src/main/jniLibs, the Android Rust targets' output in
# core/target and CI's shots. Run it as ./clean.sh android from the repository root. Nothing outside the repository
# and nothing tracked by git is removed (scripts/clean-lib.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/clean-lib.sh
[[ $# == 0 ]] || { echo "usage: ./clean.sh android" >&2; exit 2; }
A=apps/android
remove "$A/build" "$A/app/build" "$A/.gradle" "$A/app/src/main/jniLibs" "$A/shots" \
  core/target/aarch64-linux-android core/target/x86_64-linux-android
clean_report android
