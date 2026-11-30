#!/usr/bin/env bash
# The keychain shim's key support, without an app: builds the shim and
# probe.c for Mac Catalyst, as the installer builds the shim, and runs the
# probe's steps in separate processes on one scratch HOME, so "read" proves
# the key came back from the file and not from memory.
#
# The probe makes the three calls Watusi's licence login makes (look the key
# up by tag, ask for it in the Secure Enclave, ask for a plain permanent one).
# Without the shim an ad hoc signed binary gets -25300, -34018, -34018
# (measured 2026-12-01; `run.sh --bare` shows it).
#
# A second pass links the pointer-rewriting hook (legacy/test/rebind-hook.c,
# standing in for Watusi's libWatusiToolsSL) beside the shim: the key calls
# must still come back.
#
# Usage: Scripts/probes/keychain-keys/run.sh [--bare]

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/ipa-keys.XXXXXX")
trap 'rm -rf "$W"' EXIT
PASS=0; FAIL=0

ok()  { echo "  PASS  $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL  $*"; FAIL=$((FAIL + 1)); }

SDK=$(xcrun --sdk macosx --show-sdk-path) || { echo "no macOS SDK (xcode-select --install)"; exit 2; }
build() {
  xcrun clang -target arm64-apple-ios14.0-macabi -isysroot "$SDK" -O2 -Wall -Werror \
    -framework CoreFoundation -framework Security "$@" 2>"$W/clang.err" \
    || { echo "build failed:"; cat "$W/clang.err"; exit 2; }
}
# run NAME BINARY: every step in its own process, output in $W/NAME.out
run() {
  mkdir -p "$W/$1-home"
  for step in create read add delete; do
    HOME="$W/$1-home" CFFIXED_USER_HOME="$W/$1-home" "$2" "$step"
  done >"$W/$1.out" 2>&1
  sed 's/^/        /' "$W/$1.out"
}
# said NAME 'line': the probe printed exactly that line
said() { if grep -qxE "$2" "$W/$1.out"; then ok "$1: $2"; else bad "$1: no line $2"; fi; }

if [ "${1:-}" = "--bare" ]; then
  build -o "$W/probe-bare" "$HERE/probe.c"
  run bare "$W/probe-bare"
  exit 0
fi

build -dynamiclib -install_name @rpath/libipakeychain.dylib -o "$W/libipakeychain.dylib" "$ROOT/Shims/ipa-keychain.c"
build -dynamiclib -install_name @rpath/librebindhook.dylib -o "$W/librebindhook.dylib" "$ROOT/legacy/test/rebind-hook.c"
build -L"$W" -lipakeychain -Wl,-rpath,"$W" -o "$W/probe" "$HERE/probe.c"
build -L"$W" -lipakeychain -lrebindhook -Wl,-rpath,"$W" -o "$W/probe-hooked" "$HERE/probe.c"

for pass in shim hooked; do
  [ "$pass" = shim ] && run shim "$W/probe" || run hooked "$W/probe-hooked"
  said $pass 'before found=0 status=-25300'
  said $pass 'enclave made=1 error=0'
  said $pass 'after found=1 status=0 same=1'
  said $pass 'public-lookup found=1 status=0 verifies=1'
  said $pass 'read found=1 status=0 signs=1'
  said $pass 'attributes status=0 dictionary=1 ref=1 tag=1'
  said $pass 'add made=1 status=0 found=1 same=1'
  said $pass 'delete status=0 found=0 after=-25300'
  # The same public key in the process that made it and the one that read it.
  if [ "$(grep -c '^public=04' "$W/$pass.out")" = 2 ] && [ "$(grep '^public=' "$W/$pass.out" | sort -u | wc -l | tr -d ' ')" = 1 ]; then
    ok "$pass: the key read in a second process is the key that was made"
  else
    bad "$pass: the key read back is not the key that was made"
  fi
  if ! grep -rq . "$W/$pass-home" 2>/dev/null; then bad "$pass: nothing was written under HOME"; fi
done

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
