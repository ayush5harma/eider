#!/usr/bin/env bash
# The OpenGL ES shim's pixel-buffer textures, without an app: builds
# libipagles and probe.m for Mac Catalyst, as the installer builds the shim,
# and checks every kind of buffer an app hands to
# CVOpenGLESTextureCacheCreateTextureFromImage, then one full use of a texture.
#
# Without the shim every case answers -6683 on the Mac (measured 2026-12-01,
# macOS 27.3; `run.sh --bare` shows it), which left Google Photos' editor
# with a photo and no tools.
#
# Usage: Scripts/probes/gles-textures/run.sh [--bare]

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/ipa-gles.XXXXXX")
trap 'rm -rf "$W"' EXIT
PASS=0; FAIL=0

ok()  { echo "  PASS  $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }
said() { if grep -qxE "$1" "$W/out"; then ok "$1"; else bad "no line $1"; fi; }

SDK=$(xcrun --sdk macosx --show-sdk-path) || { echo "no macOS SDK (xcode-select --install)"; exit 2; }
PROBE=(xcrun clang -target arm64-apple-ios14.0-macabi -isysroot "$SDK" -O1 -Wall -Werror -framework Foundation -framework CoreVideo)

if [ "${1:-}" = "--bare" ]; then
  "${PROBE[@]}" -o "$W/probe" "$HERE/probe.m" || exit 2
  "$W/probe" 2>/dev/null | sed 's/^/        /'
  exit 0
fi

"$ROOT/Scripts/build-shims.sh" "$W/shims" >/dev/null || { echo "could not build the shims"; exit 2; }
"${PROBE[@]}" -L"$W/shims" -lipagles -Wl,-rpath,"$W/shims" -o "$W/probe" "$HERE/probe.m" || exit 2
# The shim's install name is the app's Frameworks folder: point the probe at the copy just built.
install_name_tool -change @executable_path/Frameworks/libipagles.dylib @rpath/libipagles.dylib "$W/probe" 2>/dev/null

# stderr carries the driver's own "Failed to create IOSurface image" lines for
# the cases CoreVideo refuses before the shim answers.
"$W/probe" >"$W/out" 2>"$W/err"; STATUS=$?
sed 's/^/        /' "$W/out"
if [ "$STATUS" -eq 0 ]; then ok "the probe finished"; else bad "the probe ended with $STATUS"; fi

for kind in es2-bgra es2-video-luma es2-video-chroma es3-bgra es3-half-float es3-video-luma es3-video-chroma; do
  said "$kind rc=0 made=1 glerr=0"
done
said 'no-surface rc=-6683 made=0 glerr=0'
said 'use rc=0 target=0xde1 flipped=1 lower-left=0,1 upper-left=0,0 callers-binding-kept=1 glerr=0'
said 'cpu-to-gl framebuffer=0x8cd5 rgba=332211ff'
said 'gl-to-cpu bgra=ff4080ff'
said 'released texture-gone=1 glerr=0'
said 'caches-released kept-freed=9'

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
