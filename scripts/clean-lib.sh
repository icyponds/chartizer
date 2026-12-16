# Shared by the clean scripts (./clean.sh, apps/*/clean.sh): removes build output inside the repository, and only that.
# Source it after cd'ing to the repository root. `remove <path>…` (paths relative to the root; globs are the caller's)
# refuses anything whose resolved path (symlinks followed) isn't strictly inside the root, and anything holding a file
# tracked by git (so a typo can't take sources with it); it prints each path removed with its size. `clean_report`
# prints the total. CHARTIZER_CLEAN_TALLY=<file> adds each script's total to that file (./clean.sh all sums them).
CLEAN_ROOT=$(pwd -P)
CLEAN_FREED=0   # KiB
clean_resolve() {
  if command -v realpath >/dev/null 2>&1; then realpath "$1"
  else (cd -P "$(dirname "$1")" 2>/dev/null && echo "$(pwd -P)/$(basename "$1")"); fi
}
clean_human() {
  awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1f GB", k / 1048576; else if (k >= 1024) printf "%.1f MB", k / 1024; else printf "%d KB", k }'
}
remove() {
  local p real kb
  for p in "$@"; do
    [[ -e "$p" || -L "$p" ]] || continue
    real=$(clean_resolve "$p") || { echo "refused: $p (can't resolve its path)" >&2; continue; }
    if [[ -z "$real" || "$real" == "$CLEAN_ROOT" || "$real" != "$CLEAN_ROOT"/* ]]; then
      echo "refused: $p resolves to $real, not inside the repository ($CLEAN_ROOT)" >&2
      continue
    fi
    if command -v git >/dev/null 2>&1 && git -C "$CLEAN_ROOT" rev-parse --git-dir >/dev/null 2>&1 \
      && [[ -n "$(git -C "$CLEAN_ROOT" ls-files -- "${real#"$CLEAN_ROOT"/}" | head -1)" ]]; then
      echo "refused: $p holds files tracked by git" >&2
      continue
    fi
    kb=$(du -sk "$real" 2>/dev/null | awk '{ print $1 }')
    rm -rf "$real"
    CLEAN_FREED=$((CLEAN_FREED + ${kb:-0}))
    echo "removed $p ($(clean_human "${kb:-0}"))"
  done
}
clean_report() {   # <what>
  echo "$1: freed $(clean_human "$CLEAN_FREED")"
  [[ -n "${CHARTIZER_CLEAN_TALLY:-}" ]] && echo "$CLEAN_FREED" >> "$CHARTIZER_CLEAN_TALLY"
  return 0
}
