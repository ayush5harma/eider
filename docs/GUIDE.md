# Guide

Detail that the [README](../README.md) leaves out. The
[documentation site](https://ayush5harma.github.io/eider/) covers each part in
full.

## Screenshots

The app draws these itself against a test source of made-up apps.

| Library | Updates |
| --- | --- |
| ![Library: an installed app with an update available](images/library.png) | ![Updates: a newer version with its source, date and size](images/updates.png) |

The App Store section, described in [APPSTORE.md](APPSTORE.md):

![App Store: search results with prices and an installed mark](images/app-store.png)

Eider for iOS: Browse, an app's page, Sources and Certificates.

![Eider for iOS on an iPhone: Browse, an app's page, Sources and Certificates](images/ios.png)

## Commands

`eider --help` lists the commands and `eider help <command>` explains each one.
Every command takes `--json`. Exit codes are 0 for success, 1 for a usage
error and 2 for a failure.

| Command | What it does |
| --- | --- |
| `eider source add\|list\|remove\|refresh\|import\|export` | Manage your sources |
| `eider search [term]` | Find apps in your sources; all of them without a term |
| `eider info <bundle-id>` | What the sources offer for an app, and whether it is installed |
| `eider install <bundle-id \| file.ipa \| https address>` | Install an app |
| `eider list` | Installed apps, with updates marked |
| `eider update <bundle-id>` or `--all` | Update, keeping the app's data |
| `eider open <bundle-id>` | Open an app and confirm it stays running |
| `eider doctor <bundle-id>` | Open an app and, if it quits, say why |
| `eider scale <bundle-id> [size]` | Show or set how large an app draws, without reinstalling |
| `eider uninstall <bundle-id>` | Move an app to the Trash; `--remove-data` moves its data too |
| `eider appstore search\|info\|get\|telegram` | Search the App Store; get a free app through the Telegram bot |
| `eider self-update` | Replace Eider.app with the newest release; `--check` only looks |

Options and diagnosis codes are in the
[command-line reference](https://ayush5harma.github.io/eider/cli.html).

## How an install works

An iOS app and a Mac app on Apple silicon use the same processor, and macOS can
run iPad code through Mac Catalyst. Eider:

1. unpacks the `.ipa`, refusing anything unsafe or still encrypted;
2. marks every binary in it as a Mac Catalyst binary;
3. links in the helper libraries the app needs (keychain, app groups, OpenGL ES,
   CallKit, camera, share sheets, per-app workarounds);
4. signs the app ad hoc, for this Mac only, with a sandbox entitlement set;
5. moves it into `/Applications` and records where it came from, for updates.

Nothing from an `.ipa` runs during install, and no Xcode is needed. See
[Eider on the Mac](https://ayush5harma.github.io/eider/mac.html) and
[ARCHITECTURE.md](ARCHITECTURE.md).

## Safety

- Sources and the apps they list are treated as untrusted: https only (http for
  this Mac itself, for local testing), and archives cannot write outside their
  folder.
- A download is checked against the SHA-256 its source publishes, when it
  publishes one.
- A copy of an app that is replaced goes to the Trash. An app that Eider did not
  install is replaced only with `--force`.

The whole model is on the
[security page](https://ayush5harma.github.io/eider/security.html).

## Network

Eider contacts the sources you add, the download and image addresses they list,
and any address you give it to install. It refreshes sources older than six
hours when the app opens. It asks GitHub about new releases only when you choose
to check. The App Store section also uses Apple's public search service, GitHub
(to download `tdl`) and Telegram.

## Updating and removing Eider

**Help > Check for Updates...** then **Update and Relaunch**, or
`eider self-update`, downloads the release's zip from GitHub, checks it against
the checksum GitHub lists and moves the old version to the Trash. It does not
work for the command-line tarball, which has no app to replace.

To remove Eider, run `brew uninstall --cask eider` or move `Eider.app` to the
Trash. Installed apps stay; remove them first with `eider uninstall` if you want
them gone. `brew uninstall --zap --cask eider` also removes
`~/Library/Application Support/Eider`.
