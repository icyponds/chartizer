#!/bin/bash
# Waits until the app started with the extra ci_ready=<tag> logs "ready <tag>" (Ci.kt: its data loaded, its debug hooks
# done, then quiet for a moment), at most <seconds> (default 60); then the screenshot can be taken. Exit 1 if it never did.
# Usage: apps/android/ci/wait-ready.sh <tag> [seconds]
tag=$1; limit=${2:-60}; start=$SECONDS
while [ $((SECONDS - start)) -lt "$limit" ]; do
  if timeout 10 adb logcat -d -s ChartizerCI:I 2>/dev/null | grep -qwF "ready $tag"; then
    echo "  ready after $((SECONDS - start)) s"
    exit 0
  fi
  sleep 0.3
done
echo "  not ready after $limit s"
exit 1
