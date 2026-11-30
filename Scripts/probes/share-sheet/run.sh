#!/usr/bin/env bash
# The share-sheet shim, without an app: builds the shims and probe.m for Mac
# Catalyst and checks which presented controllers the shim marks, and that it
# lets go of them when the sheet reports it finished.
#
# What the marks are for was measured in Google Photos 8.2.1 on 2026-12-01
# (macOS 27.3): its Share button opened nothing, because AppKit closed the
# app's own popover when the system's picker opened inside it. With the shim
# the picker stayed until a click outside, three times running. This probe
# covers the shim's decisions; the popovers themselves need a window
# (Scripts/probes/ui-driver: `presents`, `nswindows`).
#
# Usage: Scripts/probes/share-sheet/run.sh [--bare]

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/ipa-share.XXXXXX")
trap 'rm -rf "$W"' EXIT
PASS=0; FAIL=0

ok()  { echo "  PASS  $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }
said() { if grep -qxE "$1" "$W/out"; then ok "$1"; else bad "no line $1"; fi; }

SDK=$(xcrun --sdk macosx --show-sdk-path) || { echo "no macOS SDK (xcode-select --install)"; exit 2; }
PROBE=(xcrun clang -target arm64-apple-ios14.0-macabi -isysroot "$SDK" -iframework "$SDK/System/iOSSupport/System/Library/Frameworks"
       -O1 -Wall -Werror -fobjc-arc -framework UIKit -framework Foundation)

if [ "${1:-}" = "--bare" ]; then
  "${PROBE[@]}" -o "$W/probe" "$HERE/probe.m" || exit 2
  "$W/probe" 2>/dev/null | sed 's/^/        /'
  exit 0
fi

"$ROOT/Scripts/build-shims.sh" "$W/shims" >/dev/null || { echo "could not build the shims"; exit 2; }
"${PROBE[@]}" -L"$W/shims" -lipagroups -Wl,-rpath,"$W/shims" -o "$W/probe" "$HERE/probe.m" || exit 2
# The shim's install name is the app's Frameworks folder: point the probe at the copy just built.
install_name_tool -change @executable_path/Frameworks/libipagroups.dylib @rpath/libipagroups.dylib "$W/probe" 2>/dev/null

# stderr carries UIKit's "view is not in the window hierarchy" lines: nothing here has a window.
"$W/probe" >"$W/out" 2>"$W/err"; STATUS=$?
sed 's/^/        /' "$W/out"
if [ "$STATUS" -eq 0 ]; then ok "the probe finished"; else bad "the probe ended with $STATUS"; tail -5 "$W/err"; fi

said 'wrapper modal=1 size=200x200'
said 'wrapper-finished theirs=1 modal=0 size=0x450'
said 'late modal=1'
said 'late-finished theirs=1 modal=0'
said 'rich modal=1 size=320x450'
said 'plain-popover modal=0 size=300x300'
said 'form-sheet modal=0'
said 'direct modal=0'
said 'direct-finished theirs=1'

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
