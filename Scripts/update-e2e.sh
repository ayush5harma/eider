#!/usr/bin/env bash
# End-to-end check of the in-app update, judged by effect: an older Eider.app,
# copied into a temporary folder, must replace itself with the newest release
# on GitHub, twice over: once through `eider self-update` (the command inside
# the bundle) and once through the app's own update path with a relaunch
# (`--update-now`, the no-click twin of Check for Updates > Update and
# Relaunch). It needs the network and a published release newer than the copy.
#
# Nothing outside the temporary folder is replaced, the app is opened in the
# background and never activated, and the two old copies the updater moves to
# the Trash are removed from it again at the end.
#
# Usage: Scripts/update-e2e.sh --app <path to an older Eider.app that has the updater>
#        Scripts/update-e2e.sh --from <version>     (downloads that release's zip)

set -uo pipefail

SOURCE_APP=""
case "${1:-}" in
  --app) SOURCE_APP="${2:?--app needs a path}" ;;
  --from) FROM="${2:?--from needs a version}" ;;
  *) echo "usage: $0 --app <Eider.app> | --from <version>"; exit 2 ;;
esac

# The physical path: the process list shows /private/var/..., and the checks
# below find the app's processes by that path.
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/eider-update-e2e.XXXXXX")" && pwd -P)"
PASS=0; FAIL=0
ok()    { echo "  PASS  $*"; PASS=$((PASS + 1)); }
bad()   { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }
check() { local what="$1"; shift; if "$@"; then ok "$what"; else bad "$what"; fi; }
trash_list() { ls -d "$HOME"/.Trash/Eider*.app 2>/dev/null | sort; }
cleanup() {
  pkill -f "$W/gui/Eider.app/Contents/MacOS/Eider" 2>/dev/null
  # Only what appeared in the Trash during this run, and only test copies of Eider.
  comm -13 "$W/trash.before" <(trash_list) 2>/dev/null | while read -r item; do rm -rf "$item"; done
  rm -rf "$W"
}
trash_list > "$W/trash.before"
trap cleanup EXIT

if [ -z "$SOURCE_APP" ]; then
  echo "Downloading Eider $FROM ..."
  curl -fsSL -o "$W/from.zip" "https://github.com/ayush5harma/eider/releases/download/v$FROM/Eider-$FROM.zip" \
    || { echo "could not download Eider $FROM"; exit 2; }
  mkdir "$W/from" && ditto -x -k "$W/from.zip" "$W/from"
  SOURCE_APP="$W/from/Eider.app"
fi
[ -d "$SOURCE_APP" ] || { echo "no app at $SOURCE_APP"; exit 2; }

version_of() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$1/Contents/Info.plist" 2>/dev/null; }
OLD="$(version_of "$SOURCE_APP")"
NEWEST="$(curl -fsSL "https://api.github.com/repos/ayush5harma/eider/releases?per_page=30" \
  | sed -n 's/.*"tag_name": *"v\([0-9][^"]*\)".*/\1/p' | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)"
echo "Copy under test: $OLD. Newest release: ${NEWEST:-unknown}."
[ -n "$NEWEST" ] && [ "$OLD" != "$NEWEST" ] || { echo "the copy is not older than the newest release; nothing to update to"; exit 2; }

echo "1. eider self-update"
mkdir -p "$W/cli" "$W/home-cli"
ditto "$SOURCE_APP" "$W/cli/Eider.app"
CLI="$W/cli/Eider.app/Contents/Resources/cli/bin/eider"
check "the old command reports $OLD" test "$("$CLI" --version)" = "$OLD"
EIDER_HOME="$W/home-cli" "$CLI" self-update --check > "$W/check.txt" 2>&1
check "--check names $NEWEST and changes nothing" sh -c "grep -q 'Eider $NEWEST is available' '$W/check.txt' && [ \"\$('$CLI' --version)\" = '$OLD' ]"
EIDER_HOME="$W/home-cli" "$CLI" self-update > "$W/self-update.txt" 2>&1
check "self-update exits 0" test $? -eq 0
check "the bundle is now $NEWEST" test "$(version_of "$W/cli/Eider.app")" = "$NEWEST"
check "the command inside it reports $NEWEST" test "$("$CLI" --version)" = "$NEWEST"
check "the new bundle's signature verifies" codesign --verify --deep --strict "$W/cli/Eider.app"
check "nothing is left beside the app" test "$(ls -A "$W/cli" | tr '\n' ' ')" = "Eider.app "
check "the download was removed" test -z "$(ls "$W/home-cli/Downloads" 2>/dev/null)"
# Releases up to 0.1.19 have no self-update command to ask.
if "$CLI" --help 2>/dev/null | grep -q "self-update"; then
  EIDER_HOME="$W/home-cli" "$CLI" self-update > "$W/again.txt" 2>&1
  check "a second run says it is the newest" grep -q "is the newest release" "$W/again.txt"
fi

echo "2. the app updates and reopens itself"
mkdir -p "$W/gui" "$W/home-gui"
ditto "$SOURCE_APP" "$W/gui/Eider.app"
EXE="$W/gui/Eider.app/Contents/MacOS/Eider"
open -g -n "$W/gui/Eider.app" --env "EIDER_HOME=$W/home-gui" --args --update-now "$W/status"
for _ in $(seq 1 60); do OLD_PID="$(pgrep -f "$EXE" | head -1)"; [ -n "$OLD_PID" ] && break; sleep 0.25; done
check "the old app started" test -n "${OLD_PID:-}"
for _ in $(seq 1 240); do [ -s "$W/status" ] && break; sleep 0.5; done
check "the app reports the update: $(cat "$W/status" 2>/dev/null)" grep -q "^updated $OLD -> $NEWEST" "$W/status"
check "the bundle is now $NEWEST" test "$(version_of "$W/gui/Eider.app")" = "$NEWEST"
NEW_PID=""
for _ in $(seq 1 80); do
  NEW_PID="$(pgrep -f "$EXE" | grep -v "^${OLD_PID}$" | head -1)"
  [ -n "$NEW_PID" ] && ! kill -0 "$OLD_PID" 2>/dev/null && break
  sleep 0.25
done
check "a new process runs from the same path (pid $NEW_PID, was $OLD_PID)" test -n "$NEW_PID"
check "the old process ended" sh -c "[ -n '${OLD_PID:-}' ] && ! kill -0 '${OLD_PID:-}' 2>/dev/null"
sleep 3
check "the new process is still running after 3 s" sh -c "[ -n '$NEW_PID' ] && kill -0 '$NEW_PID' 2>/dev/null"
check "two old copies went to the Trash" test "$(comm -13 "$W/trash.before" <(trash_list) | wc -l | tr -d ' ')" = "2"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
