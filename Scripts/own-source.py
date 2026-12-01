#!/usr/bin/env python3
"""Records one release of Eider for iOS in Eider's own source.

The source is site/src/apps.json, published by the site as
https://ayush5harma.github.io/eider/apps.json. Eider for iOS offers to add it,
and then finds its own updates in it like any other app's (docs/IOS.md). This
script puts a version first in the list with the size and SHA-256 of the IPA
that Scripts/build-ios-ipa.sh made, pointing at the release asset that
`gh release create` uploads. Running it again for the same version replaces
that entry. Standard library only.

    Scripts/own-source.py --version 0.2.0 --ipa build/release/Eider-iOS-0.2.0.ipa \
        [--notes "What changed"] [--date 2026-12-01]
"""

import argparse
import datetime
import hashlib
import json
import plistlib
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "site" / "src" / "apps.json"
BUNDLE_ID = "io.github.ayush5harma.EideriOS"
RELEASES = "https://github.com/ayush5harma/eider/releases/download"


def info_plist(ipa: Path) -> dict:
    with zipfile.ZipFile(ipa) as archive:
        names = [n for n in archive.namelist() if n.count("/") == 2 and n.endswith(".app/Info.plist")]
        if len(names) != 1:
            sys.exit(f"own-source.py: expected one Payload/<name>.app/Info.plist in {ipa.name}, found {len(names)}")
        return plistlib.loads(archive.read(names[0]))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--version", required=True)
    parser.add_argument("--ipa", required=True, type=Path)
    parser.add_argument("--notes", default="")
    parser.add_argument("--date", default=datetime.date.today().isoformat())
    args = parser.parse_args()

    info = info_plist(args.ipa)
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        sys.exit(f"own-source.py: the IPA is {info.get('CFBundleIdentifier')}, not {BUNDLE_ID}")
    if info.get("CFBundleShortVersionString") != args.version:
        sys.exit(f"own-source.py: the IPA is version {info.get('CFBundleShortVersionString')}, not {args.version}")

    entry = {
        "version": args.version,
        "buildVersion": str(info.get("CFBundleVersion", "1")),
        "date": args.date,
        "localizedDescription": args.notes or f"Eider {args.version}.",
        "downloadURL": f"{RELEASES}/v{args.version}/Eider-iOS-{args.version}.ipa",
        "size": args.ipa.stat().st_size,
        "sha256": hashlib.sha256(args.ipa.read_bytes()).hexdigest(),
        "minOSVersion": str(info.get("MinimumOSVersion", "17.0")),
    }
    source = json.loads(SOURCE.read_text())
    apps = [app for app in source["apps"] if app["bundleIdentifier"] == BUNDLE_ID]
    if len(apps) != 1:
        sys.exit(f"own-source.py: {SOURCE} must list {BUNDLE_ID} exactly once")
    versions = [v for v in apps[0]["versions"] if v["version"] != args.version]
    apps[0]["versions"] = [entry] + versions
    SOURCE.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")
    print(f"updated {SOURCE.relative_to(ROOT)}: {args.version} ({entry['size']} bytes, sha256 {entry['sha256']})")


if __name__ == "__main__":
    main()
