#!/bin/sh
# Definition-of-done checks (see CLAUDE.md): MCP tools documented in the README, iOS parity gaps.
cd "$(dirname "$0")/.." || exit 1
status=0
tools=$(grep -ho 'AppCommand(name: "[a-z_]*"' Sources/Chartizer/*.swift | sed 's/.*"\(.*\)"/\1/' | sort -u)
missing=""
for t in $tools; do grep -q "\`$t\`" README.md || missing="$missing $t"; done
if [ -n "$missing" ]; then echo "MCP tools not in the README:$missing"; status=1; fi
if [ -f docs/parity.md ]; then
  # The Mac / iOS table: everything above the "New platforms" section (that one tracks the port separately).
  ios=$(sed '/^## New platforms/,$d' docs/parity.md)
  gaps=$(echo "$ios" | grep -c '| ✗ ')
  [ "$gaps" -gt 0 ] && { echo "docs/parity.md: $gaps feature(s) still missing on iOS:"; echo "$ios" | grep '| ✗ ' | cut -d'|' -f2 | sed 's/^ */  - /'; status=1; }
  # Every row has the "Verified on iOS" column (Feature | iOS | Verified on iOS | Notes).
  bad=$(echo "$ios" | grep '^| ' | awk -F'|' 'NF != 6')
  [ -n "$bad" ] && { echo "docs/parity.md rows without the Verified on iOS column:"; echo "$bad" | cut -c1-90 | sed 's/^/  /'; status=1; }
  todo=$(echo "$ios" | grep -c '| not yet |')
  [ "$todo" -gt 0 ] && echo "docs/parity.md: $todo row(s) not yet verified in the running iOS app"
else
  echo "docs/parity.md is missing"; status=1
fi
# Indicators take their colors from the theme palette (Palette in Theme.swift), never literal colors.
lit=$(grep -n '"#[0-9A-Fa-f]\{6\}"' Sources/ChartizerCore/Indicators.swift)
if [ -n "$lit" ]; then echo "Literal colors in indicator code (use Palette):"; echo "$lit" | sed 's/^/  /'; status=1; fi
[ $status = 0 ] && echo "Definition of done: OK"
exit $status
