#!/bin/sh
# Definition-of-done checks (see CLAUDE.md): MCP tools documented in the README, iOS parity gaps.
cd "$(dirname "$0")/.." || exit 1
status=0
tools=$(grep -ho 'AppCommand(name: "[a-z_]*"' Sources/Chartizer/*.swift | sed 's/.*"\(.*\)"/\1/' | sort -u)
missing=""
for t in $tools; do grep -q "\`$t\`" README.md || missing="$missing $t"; done
if [ -n "$missing" ]; then echo "MCP tools not in the README:$missing"; status=1; fi
if [ -f docs/parity.md ]; then
  gaps=$(grep -c '| ✗ ' docs/parity.md)
  [ "$gaps" -gt 0 ] && { echo "docs/parity.md: $gaps feature(s) still missing on iOS:"; grep '| ✗ ' docs/parity.md | cut -d'|' -f2 | sed 's/^ */  - /'; status=1; }
else
  echo "docs/parity.md is missing"; status=1
fi
# Indicators take their colors from the theme palette (Palette in Theme.swift), never literal colors.
lit=$(grep -n '"#[0-9A-Fa-f]\{6\}"' Sources/ChartizerCore/Indicators.swift)
if [ -n "$lit" ]; then echo "Literal colors in indicator code (use Palette):"; echo "$lit" | sed 's/^/  /'; status=1; fi
[ $status = 0 ] && echo "Definition of done: OK"
exit $status
