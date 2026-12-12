#!/bin/bash
# Removes build output (.build and dist). ./build.sh recreates them.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf .build dist
echo "Removed .build and dist"
