#!/bin/bash
# Removes the Windows app's build output inside the project: MSBuild's bin and obj in apps/windows/Chartizer, and what
# CI leaves there (shots, the zip). The Rust DLL and the MCP bridge in core/target are the core's: ./clean.sh core.
# Run it as ./clean.sh windows from the repository root. Nothing outside the repository and nothing tracked by git is
# removed (scripts/clean-lib.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/clean-lib.sh
[[ $# == 0 ]] || { echo "usage: ./clean.sh windows" >&2; exit 2; }
W=apps/windows/Chartizer
remove "$W/bin" "$W/obj" "$W/shots" "$W/Chartizer-windows-x64.zip"
clean_report windows
