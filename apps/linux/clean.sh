#!/bin/bash
# Removes the Linux app's build output inside the project: apps/linux/target (cargo) and what the CI packaging steps
# leave in apps/linux (AppDir, pkg, icons, shots, the AppImage, the tarball, linuxdeploy). The MCP bridge's build in
# core/target is the core's: ./clean.sh core. Run it as ./clean.sh linux from the repository root. Nothing outside the
# repository and nothing tracked by git is removed (scripts/clean-lib.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/clean-lib.sh
[[ $# == 0 ]] || { echo "usage: ./clean.sh linux" >&2; exit 2; }
shopt -s nullglob
remove apps/linux/target apps/linux/AppDir apps/linux/pkg apps/linux/icons apps/linux/shots \
  apps/linux/*.AppImage apps/linux/chartizer-linux-x86_64.tar.gz apps/linux/linuxdeploy-plugin-gtk.sh
clean_report linux
