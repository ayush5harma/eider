<div align="center">

<img src="docs/images/app-icon.png" width="128" alt="The Eider app icon">

# Eider

**Install iPhone and iPad apps as Mac apps on Apple silicon.**

[Download](https://github.com/ayush5harma/eider/releases/latest) ·
[Documentation](https://ayush5harma.github.io/eider/) ·
[Report a problem](https://github.com/ayush5harma/eider/issues/new/choose)

[![Latest release](https://img.shields.io/github/v/release/ayush5harma/eider?label=release)](https://github.com/ayush5harma/eider/releases/latest)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)
![Apple silicon, macOS 14 or later](https://img.shields.io/badge/macOS-14%2B%20on%20Apple%20silicon-lightgrey)

</div>

Eider is a Mac app and an `eider` command-line tool. You add a source (a JSON
file that lists apps, in the AltStore or PlayCover format), pick an app, and
Eider converts its `.ipa` into an app in `/Applications`. It also installs from
an `.ipa` file or an https address. The repository includes an iOS companion.

Eider ships no apps and no sources, and it decrypts nothing: an `.ipa` must
already be decrypted. Use it only with apps you have the right to run.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/browse-dark.png">
  <img src="docs/images/browse.png" alt="Eider's Browse section: a source's apps on the left and one app's page on the right">
</picture>

## What it does

- Browses your sources, with screenshots, release notes and version history.
- Installs, updates and uninstalls; updates keep an app's data.
- Keeps saved logins across relaunches, and sets how large each app draws.
- Diagnoses an app that quits after opening.
- Has an App Store section that searches Apple's public listings and, for a
  free app, can ask a third-party Telegram bot for a decrypted copy from your
  own Telegram account. Read [how it works](docs/APPSTORE.md) first.

More screenshots and how an install works are in the [guide](docs/GUIDE.md).

## Install

You need an Apple silicon Mac with macOS 14 or later. Installing apps needs no
Xcode. With Homebrew:

```
brew tap ayush5harma/eider https://github.com/ayush5harma/eider
brew install --cask ayush5harma/eider/eider
```

Homebrew loads a third-party cask when you give its full name. Or download `Eider-<version>.zip` from the
[latest release](https://github.com/ayush5harma/eider/releases/latest) and
move `Eider.app` to `/Applications`.

Eider is not notarized by Apple. The first time you open it, approve it in
System Settings > Privacy & Security.

To update, choose **Help > Check for Updates...** and **Update and Relaunch**,
or run `eider self-update`.

## First use

In the app: open **Sources**, paste a source's address and click **Add**; open
**Browse**, pick an app and click **Install**. You can also drop an `.ipa` on
the window.

From a terminal:

```
eider source add https://example.com/source.json
eider search notes
eider install com.example.app
eider open com.example.app
```

Homebrew puts `eider` on your PATH. In the zip it is at
`Eider.app/Contents/Resources/cli/bin/eider`.

The other commands are `info`, `list`, `update`, `uninstall`, `scale`,
`doctor`, `appstore` and `self-update`; see the
[command table](docs/GUIDE.md#commands). `eider help <command>` explains each
one and `--json` gives machine-readable output.

## Where data lives

| What | Where |
| --- | --- |
| Sources, library of installed apps, settings, downloads, caches, Telegram sign-in | `~/Library/Application Support/Eider` (set `EIDER_HOME` to move it) |
| Installed apps | `/Applications`, or the folder given to `eider install --dest` |
| Each app's own data, including saved logins | `~/Library/Containers/<bundle id>` |

Eider has no analytics or telemetry.

## Limits

- Eider is early software. Many apps work; some do not.
- Encrypted apps, such as an `.ipa` straight from the App Store, are refused.
- Push notifications, iCloud and in-app purchases do not work.
- App extensions (widgets, share extensions) are not supported. Installing
  with `--remove-extensions` often helps an app that will not open.
- Saved logins are a plain file in the app's own folder, protected by file
  permissions, not by your login password.
- An installed app runs in the macOS sandbox, but it is still someone else's
  code. Install only from sources you trust.

See the [known issues](https://ayush5harma.github.io/eider/faq.html) and the
[security model](https://ayush5harma.github.io/eider/security.html).

## Eider for iOS

The companion app in `Apps/EiderMobile` brings sources, downloads and updates
to iPhone and iPad on iOS 17 or later. It signs apps with your own certificate
and provisioning profile and installs them on the same device, through a
manifest server you run on another computer or through a pairing mode. It reads
the same source formats as the Mac app, and you can move your list between them
with export and import.

The release carries an **unsigned** `Eider-iOS-<version>.ipa`: sign it with
your own certificate, or build it with Xcode. The manifest server method has
run on one iPhone; pairing has been run from a Mac against that iPhone, not yet
from the app on it. See [docs/IOS.md](docs/IOS.md).

## Coming from ipa-install-on-mac

The `ipa-install-on-mac` repository is retired and Eider replaces it. The
script as it last was is kept in [`legacy/`](legacy/README.md).

| Before | Now |
| --- | --- |
| `ipa-install-on-mac App.ipa` | `eider install App.ipa` |
| `... --open` | `eider open <bundle-id>` after installing |
| `--dest`, `--force`, `--no-keychain`, `--reset`, `--mac-idiom`, `--dylib` | The same options on `eider install` |

Game controls (`--playtools`, `--configure` and the key mapping options) have
no equivalent. Before reinstalling an app the script installed, read the
[migration notes](docs/MIGRATING.md).

## Build and contribute

With Xcode installed: `swift build`, `swift test`, then `Scripts/make-app.sh`
for `build/Eider.app`. See [CONTRIBUTING.md](CONTRIBUTING.md),
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and the
[code of conduct](CODE_OF_CONDUCT.md). No code may be copied from GPL or AGPL
projects. Report vulnerabilities as [SECURITY.md](SECURITY.md) describes.

## Credits and licence

[PlayCover](https://github.com/PlayCover/PlayCover) showed that iOS apps can
run on Apple silicon Macs this way, [Feather](https://github.com/khcrysalis/Feather)
is the model for sources and certificates, and
[AltStore](https://altstore.io) defined the source format. Eider is not
affiliated with them and contains no code from them or from PlayTools. The
third-party code it does include is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

MIT; see [LICENSE](LICENSE). iPhone, iPad, Mac and App Store are trademarks of
Apple Inc. Eider is not affiliated with or endorsed by Apple.
