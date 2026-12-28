#!/usr/bin/env bash
# Builds Eider for iOS without signing it and packs it as
# build/release/Eider-iOS-<version>.ipa, the file a release attaches and
# Eider's own source (site/src/apps.json) points at.
#
# Unsigned on purpose: nobody else's signature would run on your device. You
# sign it with your own certificate, in Eider itself (that is how the app
# updates itself, docs/IOS.md), or in any other signing tool.
#
# Usage: Scripts/build-ios-ipa.sh [VERSION]
#   VERSION defaults to EiderVersion.swift; the app must already carry it
#   (MARKETING_VERSION in Apps/EiderMobile/project.yml), or the script stops.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
SOURCE_VERSION="$(sed -n 's/.*static let current = "\([^"]*\)".*/\1/p' Sources/EiderCore/Support/EiderVersion.swift)"
VERSION="${1:-$SOURCE_VERSION}"
BUNDLE_ID=io.github.ayush5harma.EideriOS
OUT="$ROOT/build/release"
IPA="$OUT/Eider-iOS-$VERSION.ipa"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/eider-ios-ipa.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

echo "building Eider for iOS $VERSION, unsigned ..."
xcodebuild \
  -project "$ROOT/Apps/EiderMobile/EiderMobile.xcodeproj" \
  -scheme EiderMobile \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$WORK/derived" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  -quiet build

APP="$WORK/derived/Build/Products/Release-iphoneos/Eider.app"
[ -d "$APP" ] || { echo "error: no app at $APP" >&2; exit 1; }

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist"; }
[ "$(plist CFBundleIdentifier)" = "$BUNDLE_ID" ] || { echo "error: bundle id is $(plist CFBundleIdentifier), not $BUNDLE_ID" >&2; exit 1; }
[ "$(plist CFBundleShortVersionString)" = "$VERSION" ] || {
  echo "error: the app says version $(plist CFBundleShortVersionString), not $VERSION." >&2
  echo "       Set MARKETING_VERSION in Apps/EiderMobile/project.yml and the Xcode project to $VERSION first." >&2
  exit 1
}
# Nothing of the builder's may travel in a public file.
[ ! -e "$APP/embedded.mobileprovision" ] || { echo "error: the build embedded a provisioning profile" >&2; exit 1; }

mkdir -p "$WORK/stage/Payload" "$OUT"
# ditto keeps symlinks and permissions; an IPA is a zip with Payload/ at its root.
ditto "$APP" "$WORK/stage/Payload/Eider.app"
# OpenSSL's xcframework ships its binary read-only (0555). Released builds up to 0.2.2 cannot
# sign an IPA holding such a file, so their update of themselves failed at Sign.
chmod -R u+w "$WORK/stage/Payload"
rm -f "$IPA"
( cd "$WORK/stage" && /usr/bin/zip -qry "$IPA" Payload )

SIZE="$(stat -f %z "$IPA")"
SHA="$(shasum -a 256 "$IPA" | awk '{print $1}')"
echo "ipa     $SHA  $IPA"
echo "version $(plist CFBundleShortVersionString) ($(plist CFBundleVersion)), $SIZE bytes, minimum iOS $(plist MinimumOSVersion)"
