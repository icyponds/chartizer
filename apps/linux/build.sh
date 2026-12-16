#!/bin/bash
# Builds the Linux app (GTK 4 / libadwaita over the Rust core) the way CI does (.github/workflows/linux.yml):
#   cargo build --release in apps/linux          → apps/linux/target/release/chartizer
#   cargo build --release -p chartizer-mcp in core → core/target/release/chartizer-mcp (the MCP bridge shipped beside it)
# ($CARGO_TARGET_DIR instead of each target folder when set). Run it as ./build.sh linux from the repository root (or
# apps/linux/build.sh directly).
#   ./build.sh linux           the build above (on Linux)
#   ./build.sh linux --check   cargo check of the app only (also on a Mac with Homebrew's gtk4 and libadwaita)
# Needs Rust (rustup, https://rustup.rs), pkg-config and GTK 4 + libadwaita development files (Debian / Ubuntu:
# apt install libgtk-4-dev libadwaita-1-dev; Fedora: dnf install gtk4-devel libadwaita-devel).
set -euo pipefail
cd "$(dirname "$0")/../.."
CHECK=0
case "${1:-}" in
  --check) CHECK=1 ;;
  "") ;;
  *) echo "usage: ./build.sh linux [--check]" >&2; exit 2 ;;
esac
if [[ $CHECK == 0 && "$(uname -s)" != Linux ]]; then
  echo "error: the Linux build needs Linux with Rust, GTK 4 and libadwaita (CI: ubuntu-24.04 with libgtk-4-dev and" >&2
  echo "error: libadwaita-1-dev): run it on Linux. Here, ./build.sh linux --check type-checks the app if gtk4 and" >&2
  echo "error: libadwaita are installed (brew install gtk4 libadwaita)." >&2
  exit 1
fi
missing=()
command -v cargo >/dev/null 2>&1 || missing+=("Rust (rustup, https://rustup.rs)")
if ! command -v pkg-config >/dev/null 2>&1; then
  missing+=("pkg-config")
else
  pkg-config --exists 'gtk4 >= 4.12' || missing+=("GTK 4.12+ development files (libgtk-4-dev / gtk4-devel / brew gtk4)")
  pkg-config --exists 'libadwaita-1 >= 1.5' || missing+=("libadwaita 1.5+ development files (libadwaita-1-dev / libadwaita-devel / brew libadwaita)")
fi
if [[ ${#missing[@]} -gt 0 ]]; then
  echo "error: the Linux build needs:" >&2
  printf 'error:   %s\n' "${missing[@]}" >&2
  exit 1
fi
if [[ $CHECK == 1 ]]; then
  (cd apps/linux && cargo check)
  echo "Checked apps/linux"
  exit 0
fi
(cd apps/linux && cargo build --release)
(cd core && cargo build --release -p chartizer-mcp)
echo "Built ${CARGO_TARGET_DIR:-apps/linux/target}/release/chartizer and ${CARGO_TARGET_DIR:-core/target}/release/chartizer-mcp"
