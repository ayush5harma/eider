# Eider: notes for agents

`CONTRIBUTING.md` says how to build, test and where code goes;
`docs/ARCHITECTURE.md` says how the parts fit. This file records decisions an
agent must not undo.

## Running things

- The command-line tool inside an installed app is
  `Eider.app/Contents/Resources/cli/bin/eider`. `Eider.app/Contents/MacOS/Eider`
  is the Mac app: on a case-insensitive disk a lower-case path to it opens
  another copy of the app on the owner's screen.
- Tests and scripts set `EIDER_HOME`; nothing may touch the real
  `~/Library/Application Support/Eider`.

## Downloads (`Sources/EiderCore/Downloads/`)

- GitHub's release host limits each connection, not the line (measured
  27 Dec 2026: one connection 30 to 45 KB/s, sixteen ranges together up to
  291 KB/s). Large files are therefore fetched in parallel `Range` parts
  (`RangedTransfer.swift`, settings in `RangeTuning`). Do not go back to one
  stream for large files, and measure before raising the part count.
- Every part starts from the original address, so each follows its own
  redirect. A part is accepted only on 206 with a matching `Content-Range` and
  an unchanged validator; a 200 means the host does not serve ranges and the
  file falls back to one stream. A part with no byte for the stall time is cut
  and retried; one of the release host's addresses stalls.
- Resume keeps what each part already has. A changed file (validator mismatch)
  starts clean rather than joining old bytes to new.
- The whole file's SHA-256 is checked once at the end, against the source's
  value. Never mark a download finished before that check, and never skip it
  because the parts each looked right.
- `DownloadsLiveTests` talks to the real host and runs only with
  `EIDER_LIVE_DOWNLOAD=1`. Its one-stream half can be cut by the host; the
  ranged half is the one that must pass.

## Installing on the device (`Sources/EiderInstall/`)

- Serve the IPA from a LAN (`en*`, `bridge*`) address or 127.0.0.1, never a
  tunnel or cellular one, and only blame Local Network for a refused LAN
  address. Signing and the release IPA must cope with read-only files. Why:
  docs/IOS.md, measured 29 Dec 2026.

## iPad layout

- A wide pane gets card grids (columns from `PaneColumns`), chosen by width and
  size class, never by device; a compact one gets the plain, unwrapped list.
- A card has no swipe: its actions are in its touch-and-hold menu.
- A detail line never breaks inside a date. Check portrait and both landscapes
  on a real iPad.

## Releasing

- `Scripts/release.sh <version>` needs a clean tree and the version already in
  `Sources/EiderCore/Support/EiderVersion.swift`, `Apps/EiderMobile/project.yml`
  and the generated iOS project (raise the iOS build number too). It builds the
  three files, rewrites `Casks/eider.rb` and Eider's own source
  (`site/src/apps.json`), and prints the tag and release commands without
  running them.
- The cask and the source carry the hashes of those exact files: upload the
  files the script built, not a rebuild.
- The Mac app and the iOS app update themselves through these releases, so a
  broken downloader strands updating. Run one real download through the new
  build before publishing.

## Data

- Fixtures use placeholder team ids and invented names. No certificate,
  provisioning profile, Apple ID or local path goes into git.
