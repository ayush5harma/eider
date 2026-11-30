#!/usr/bin/env bash
# Drives an installed app from inside it (driver.m), with no Screen Recording
# or Accessibility grant.
#
#   ui.sh <bundle id> launch          build the driver, put it in the app's
#                                     container and open the app with it loaded
#   ui.sh <bundle id> <command...>    snap NAME | tree | tap X Y | scroll X Y DY
#                                     | type TEXT | key return | open URL
#   ui.sh <bundle id> dir             where the pictures land
#
# The app must not be running at `launch`: this script never quits an app.

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUNDLE="${1:?bundle id}"; shift
DATA="$HOME/Library/Containers/$BUNDLE/Data"
DIR="$DATA/Library/eider-ui"

case "${1:-}" in
dir) echo "$DIR" ;;
launch)
  APP=$(mdfind "kMDItemCFBundleIdentifier == '$BUNDLE'" 2>/dev/null | grep '^/Applications/' | head -1)
  [ -n "$APP" ] || { echo "no app with bundle id $BUNDLE in /Applications"; exit 2; }
  EXE="$APP/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")"
  if pgrep -f "$EXE" >/dev/null; then echo "$BUNDLE is running: quit it first"; exit 3; fi
  mkdir -p "$DIR"; rm -f "$DIR/cmd" "$DIR/done" "$DIR/out.txt"
  SDK=$(xcrun --sdk macosx --show-sdk-path)
  xcrun clang -target arm64-apple-ios14.0-macabi -isysroot "$SDK" -iframework "$SDK/System/iOSSupport/System/Library/Frameworks" \
    -O1 -Wall -fobjc-arc -dynamiclib -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore \
    -o "$DIR/driver.dylib" "$HERE/driver.m" || exit 2
  codesign -s - -f "$DIR/driver.dylib" 2>/dev/null
  open -g --env "DYLD_INSERT_LIBRARIES=$DIR/driver.dylib${EIDER_UI_INSERT:+:$EIDER_UI_INSERT}" "$APP"
  for _ in $(seq 1 40); do pgrep -f "$EXE" >/dev/null && break; sleep 0.25; done
  pgrep -f "$EXE" | head -1 | sed 's/^/pid /'
  ;;
*)
  [ -d "$DIR" ] || { echo "not launched with the driver"; exit 2; }
  rm -f "$DIR/done" "$DIR/out.txt"
  printf '%s\n' "$*" >"$DIR/cmd.new" && mv "$DIR/cmd.new" "$DIR/cmd"
  for _ in $(seq 1 60); do [ -e "$DIR/done" ] && break; sleep 0.1; done
  [ -e "$DIR/done" ] || { echo "no answer in 6 s (driver not loaded, or the main thread is busy)"; exit 1; }
  cat "$DIR/out.txt"
  ;;
esac
