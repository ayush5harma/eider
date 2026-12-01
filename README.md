<div align="center">

<img src="docs/images/app-icon.png" width="128" alt="The Eider app icon">

# Eider

**Install iPhone and iPad apps as ordinary Mac apps on Apple silicon.**

Add a source, browse what it offers, click Install.

[Download](https://github.com/ayush5harma/eider/releases/latest) ·
[Documentation](https://ayush5harma.github.io/eider/) ·
[Report an app that does not work](https://github.com/ayush5harma/eider/issues/new/choose)

[![Latest release](https://img.shields.io/github/v/release/ayush5harma/eider?label=release)](https://github.com/ayush5harma/eider/releases/latest)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)
![Apple silicon, macOS 14 or later](https://img.shields.io/badge/macOS-14%2B%20on%20Apple%20silicon-lightgrey)

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/browse-dark.png">
  <img src="docs/images/browse.png" alt="Eider's Browse section: a source's apps on the left and one app's product page on the right">
</picture>

The screenshots on this page are drawn by the app itself against a test source
of made-up apps.

## What it does

- **Sources.** Add the address of a source, a JSON file that lists apps, in
  the AltStore or PlayCover format. Eider ships none of its own.
- **Browse and install.** Each app gets a product page with screenshots,
  release notes and a version history. Install downloads the `.ipa`, converts
  it and puts a normal app in `/Applications`.
- **Updates.** Eider follows the source each app came from and offers Update
  and Update All, with a badge on the Dock icon.
- **Apps that actually run.** Small helper libraries give each app what an
  unsigned iOS app is missing on a Mac, so sign-ins survive a relaunch, photo
  editors draw and share sheets open. You can also pick how large each app
  draws.
- **Command line.** Everything the app does is also in `eider`, with JSON
  output for scripts.
- **Eider for iOS.** The same sources and browsing on iPhone and iPad, signing
  with your own certificate and installing on the device itself. Built from
  source for now; see [below](#eider-for-ios).

## Install

Eider needs an Apple silicon Mac with macOS 14 or later.

With Homebrew:

```
brew tap ayush5harma/eider https://github.com/ayush5harma/eider
brew install --cask eider
```

Or download `Eider-<version>.zip` from the
[latest release](https://github.com/ayush5harma/eider/releases/latest) and
move `Eider.app` to `/Applications`.

Eider is not notarized by Apple. The first time you open it, macOS will ask
you to approve it once in System Settings > Privacy & Security.

To update later, choose **Help > Check for Updates...** and then **Update and
Relaunch**, or run `eider self-update`. Eider downloads the release's zip from
GitHub, checks it against the checksum GitHub lists, and moves the old version
to the Trash.

## Get started

1. Open Eider and go to **Sources**. Paste the address of a source and click Add.
2. Go to **Browse**, pick an app and click **Install**.
3. Open it from **Library**, Spotlight or the Applications folder, like any
   other app.

You can also drop an `.ipa` file on the window to install it.

The same from a terminal:

```
eider source add https://example.com/source.json
eider search notes
eider install com.example.app
eider open com.example.app
```

Homebrew puts `eider` on your PATH. With the zip it is inside the app, at
`Eider.app/Contents/Resources/cli/bin/eider`.

## Screenshots

| Library | Updates |
| --- | --- |
| ![Library: an installed app with an update available](docs/images/library.png) | ![Updates: a newer version with its source, date and size](docs/images/updates.png) |

| App Store search | |
| --- | --- |
| ![App Store: search results with prices and an installed mark](docs/images/app-store.png) | The App Store section searches Apple's public listings. For a free app it can ask a third-party Telegram bot for a decrypted copy, from your own Telegram account. Read [how it works and what to expect](docs/APPSTORE.md) first. |

Eider for iOS: Browse, an app's page, Sources and Certificates.

![Eider for iOS on an iPhone: Browse, an app's page, Sources and Certificates](docs/images/ios.png)

## Command line

`eider --help` lists the commands and `eider help <command>` explains each one.
Every command takes `--json`.

| Command | What it does |
| --- | --- |
| `eider source add\|list\|remove\|refresh\|import\|export` | Manage your sources |
| `eider search <words>` | Find an app in your sources |
| `eider info <bundle-id>` | What the sources offer for an app, and whether it is installed |
| `eider install <bundle-id \| file.ipa \| https address>` | Install an app |
| `eider list` | Installed apps, with updates marked |
| `eider update <bundle-id>` or `--all` | Update, keeping the app's data |
| `eider open <bundle-id>` | Open an app and confirm it stays running |
| `eider doctor <bundle-id>` | Open an app and, if it quits, say why |
| `eider scale <bundle-id> <size>` | Change how large an app draws, no reinstall |
| `eider uninstall <bundle-id>` | Move an app to the Trash |
| `eider appstore search\|get` | Search the App Store; get a free app through the Telegram bot |
| `eider self-update` | Replace Eider.app with the newest release (`--check` only looks) |

Options, exit codes and the diagnosis codes `doctor` prints are in the
[command line reference](https://ayush5harma.github.io/eider/cli.html).

## Eider for iOS

Eider for iOS brings sources, browsing, downloads, a library and updates to
iPhone and iPad, and adds a **Certificates** section for your own development,
ad hoc or enterprise certificates. It signs an app on the device with one of
them and installs it there, either through a small manifest server you run or
through a fully local pairing mode.

Each release carries `Eider-iOS-<version>.ipa`. It is **unsigned**: sign it
with your own certificate and install it with the signing tool you already
use, or build the app with Xcode. After that Eider keeps itself up to date:
add its own source from the card on the Sources tab
(`https://ayush5harma.github.io/eider/apps.json`, which lists only Eider) and
new versions appear in Updates, signed with your certificate like any other
app. Eider never adds that source by itself.

[docs/IOS.md](docs/IOS.md) says how to build it, what has been proved on real
devices and what has not been measured yet.

## What works and what does not

Eider is early software (version 0.1.x). Many apps work; some do not.

- **Encrypted apps are refused.** An `.ipa` downloaded straight from the App
  Store is encrypted and cannot run this way. Eider decrypts nothing.
- **No push notifications, iCloud or in-app purchases.** These need a
  signature only the app's developer can make.
- **App extensions** (widgets, share extensions) are not supported.
  `--remove-extensions` drops them, which often helps an app that will not
  open.
- **Sign-ins that check the device** can be refused. Google sign-in inside
  some apps is one example.
- **Saved logins are a plain file** in the app's own folder, protected by file
  permissions and not by your login password.
- **Every update re-signs the app,** so macOS may ask again for permissions
  such as Photos, camera or microphone.

If an app does not open, run `eider doctor <bundle-id>` and
[report it](https://github.com/ayush5harma/eider/issues/new/choose). The
[full list of limits and known issues](https://ayush5harma.github.io/eider/faq.html)
is on the site.

## How it works

An iOS app and a Mac app on Apple silicon use the same processor, and macOS
can already run iPad code through Mac Catalyst. Eider:

1. unpacks the `.ipa` and refuses anything unsafe or still encrypted;
2. re-marks every binary in it as a Mac Catalyst binary;
3. links in the helper libraries the app needs (keychain, app groups,
   OpenGL ES, CallKit, camera, share sheets);
4. signs the app for this Mac only, inside the macOS sandbox;
5. moves it into `/Applications` and remembers where it came from, for updates.

Nothing from an `.ipa` runs during install, and no Xcode is needed. More
detail: [Eider on the Mac](https://ayush5harma.github.io/eider/mac.html) and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Safety

- Sources and the apps they list are treated as untrusted: https only,
  archives cannot write outside their folder, a download is checked against
  the SHA-256 its source publishes, and an older copy of an app goes to the
  Trash and is never deleted.
- Eider has no analytics or telemetry. Its state stays on your Mac.
- An installed app runs in the macOS sandbox, but it is still someone else's
  code. Install only from sources you trust.
- Use Eider only with apps you have the right to run. It ships no sources and
  no apps.

The whole model is on the
[security page](https://ayush5harma.github.io/eider/security.html). To report
a vulnerability, see [SECURITY.md](SECURITY.md).

## Build from source

You need an Apple silicon Mac, macOS 14 or later and a Swift toolchain (Xcode
or the Command Line Tools).

```
swift build
swift test
Scripts/build-shims.sh    # the helper libraries, into build/shims
Scripts/make-app.sh       # build/Eider.app
```

`Scripts/engine-e2e.sh`, `Scripts/e2e.sh` and `Scripts/app-smoke.sh` test the
install engine, the command line and the app from end to end, in temporary
folders only. See
[building from source](https://ayush5harma.github.io/eider/build.html).

## Contributing

Bug reports, app compatibility reports and pull requests are welcome. Please
read [CONTRIBUTING.md](CONTRIBUTING.md) and the
[code of conduct](CODE_OF_CONDUCT.md) first. One rule matters more than the
rest: Eider is MIT-licensed, so no code may be copied from GPL or AGPL
projects.

## Credits

Eider stands on the work of others.

**Ideas and prior art**

- [PlayCover](https://github.com/PlayCover/PlayCover) showed that iOS apps
  can run on Apple silicon Macs by re-marking them for Mac Catalyst and
  re-signing them. Eider's install steps and its sandbox entitlement set were
  learned from how PlayCover does it.
- [Feather](https://github.com/khcrysalis/Feather) is the model for sources,
  the Certificates section, the signing options and the look of the iOS app.
- [AltStore](https://altstore.io) defined the source format most sources use.

Eider is not affiliated with any of them, and contains no code from them or
from PlayTools.

**Code Eider includes or links**

| Project | Used for | Licence |
| --- | --- | --- |
| [zsign](https://github.com/zhlynn/zsign) by zhlynn | Signing apps on iPhone and iPad (vendored in `Sources/CZsign`) | MIT |
| [idevice](https://github.com/jkcoxson/idevice) by Jackson Coxson | Talking to the device in pairing mode | MIT |
| [OpenSSL](https://www.openssl.org), packaged by [krzyzanowskim/OpenSSL](https://github.com/krzyzanowskim/OpenSSL) | Reading certificates and signing | Apache-2.0 |
| [swift-certificates](https://github.com/apple/swift-certificates), [swift-asn1](https://github.com/apple/swift-asn1), [swift-crypto](https://github.com/apple/swift-crypto) by Apple | Certificates for the on-device install | Apache-2.0 |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) by Thomas Zoechling | Unpacking and repacking `.ipa` archives | MIT |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) by Apple | The `eider` command | Apache-2.0 |

**Tools and services Eider can use, but does not include**

- [tdl](https://github.com/iyear/tdl) by iyear (AGPL-3.0) is the Telegram
  client behind the App Store section. Eider downloads the unmodified
  release, checks its SHA-256 and runs it as a separate program.
- The Eevee IPA Decrypter bot on Telegram answers the App Store section's
  requests. It is a third-party service that Eider's author does not run.
- [LocalDevVPN](https://apps.apple.com/app/id6755608044) and
  [pymobiledevice3](https://github.com/doronz88/pymobiledevice3) help set up
  pairing mode on iOS.
- The `legacy/` shell installer can build
  [PlayTools](https://github.com/PlayCover/PlayTools) (AGPL-3.0) for game
  controls. Eider itself does not.

Thank you to everyone who maintains these.

## Licence

MIT. See [LICENSE](LICENSE). iPhone, iPad, Mac and App Store are trademarks of
Apple Inc. Eider is an independent project, not affiliated with or endorsed by
Apple.
