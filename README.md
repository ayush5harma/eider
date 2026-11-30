# Eider

Eider adds sources (repository JSON files), downloads the iOS `.ipa` archives
they list, and installs each one as an ordinary Mac app on Apple silicon. It
comes as a command line tool, `eider`, and a SwiftUI app, `Eider.app`.

Documentation for every feature: <https://ayush5harma.github.io/eider/>
(the static site in [site/](site/), published by GitHub Pages).

## Status

Early: version 0.1.15. Apple silicon only, macOS 14 or later. Expect rough
edges; read "What does not work" before installing anything you depend on.

## Install

With Homebrew:

```
brew tap ayush5harma/eider https://github.com/ayush5harma/eider
brew install --cask eider
```

Or download `Eider-0.1.15.zip` from the project's GitHub releases and move
`Eider.app` to `/Applications`. The app bundle carries the CLI at
`Eider.app/Contents/Resources/cli/bin/eider`; the cask links it onto your PATH.

Eider is ad hoc signed, not notarized. The first time you open it, approve it
once in System Settings > Privacy & Security.

## Command line

`eider --help` lists the commands and `eider help <command>` explains each.
Every command takes `--json` (one JSON object per line, the last is the
result). Exit codes: 0 success, 1 usage error, 2 failure.

```
eider source add https://example.com/source.json   # add a source
eider source list                                  # sources you added
eider source refresh                               # fetch them all again
eider source export -o sources.json                # save your list of sources
eider source import sources.json                   # add the sources in a file (- reads stdin)
eider search camera                                # find an app
eider info com.example.app                         # what the sources offer
eider install com.example.app                      # newest version, from a source
eider install com.example.app --version 1.2.0
eider install ~/Downloads/App.ipa                  # a file, or an https address
eider list                                         # installed apps, updates marked
eider update --all                                 # or: eider update <bundle-id>
eider open com.example.app                         # launch and confirm it stays up
eider doctor com.example.app                       # launch; if it dies, say why
eider doctor com.example.app --settle 15           # an app that fails late
eider scale com.example.app 115                    # interface size; no reinstall
eider scale --all auto                             # every installed app on Auto
eider uninstall com.example.app --remove-data      # to the Trash
eider appstore search notes                        # Apple's public listings
eider appstore get com.example.app --install       # a free app, through a Telegram bot
```

Useful `install` options: `--dest <folder>` (default `/Applications`),
`--interface-size <auto|77|85|100|115|mac>` (default `auto`), `--mac-idiom`, `--no-keychain`, `--dylib <file>`, `--name`, `--bundle-id`,
`--remove-extensions`, `--reset` (clear saved data first; the app must be
quit) and `--force`. The argument is treated as a file only when it contains
a slash or ends in `.ipa`; otherwise it is a bundle id.

`open` and `doctor` count an app as running once it has stayed up for 8
seconds (`--settle <seconds>`, which must be less than `--timeout`, default
20). An app that dies sooner gets a diagnosis with a stable code, such as
`launch.uncaught_exception` (an Objective-C exception, with the exception,
its reason and the app binary that threw it), `launch.library_not_loaded` or
`launch.system_policy`. An app that stays up with an empty window, because it
built its first screen before macOS gave it a window, is reported as
`launch.window_not_attached` (this needs the Accessibility permission for the
terminal or for Eider, to read the window); such an app needs a per-app
workaround, so please report it (see "Adding a quirk row" in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)).

Sources can be in the AltStore or the PlayCover format; see
[docs/SOURCES.md](docs/SOURCES.md). Eider ships no sources.

`eider appstore` searches the App Store and, for an app the store lists as
free, asks a third-party Telegram bot for a decrypted IPA from your own
Telegram account; see [docs/APPSTORE.md](docs/APPSTORE.md), which also says
what is not proved yet.

## The app

`Eider.app` is laid out like the Mac App Store and has six places: Library
(a grid of what you installed), Updates (every installed app a source has a
newer version of, with its release notes, Update and Update All; the count
shows on the sidebar and the Dock icon), Browse (the apps your sources offer,
each with a product page: screenshots, What's New, information and version
history), App Store (search Apple's listings and get a free app through a
Telegram bot, after signing in to Telegram once;
[docs/APPSTORE.md](docs/APPSTORE.md)), Activity (downloads and installs, one
ring each) and Sources (add, refresh and remove them). Updates are matched to the entry an app was
installed from, even when the source lists it under another id than the app
has, and sources older than six hours are fetched again in the background
when the app opens. Dropping an `.ipa` on
the window installs it. An `eider://source/<url>` or `eider://install/<url>`
link always asks before it does anything. The app and the CLI share one
engine, `EiderKit`, so they behave the same.

The Library, Updates and Browse sections, drawn by the app's own `--snapshot` mode against a test source:

![Library: an installed app with an update available](docs/images/library.png)

![Updates: the installed app's newer version, with its source, date and size](docs/images/updates.png)

![Browse: a source's apps and an app's product page](docs/images/browse.png)

## How an install works

1. Unpack the archive, refusing unsafe entries, and find the one `Payload/*.app`.
2. Read `Info.plist`; refuse an unsafe bundle id, executable or name.
3. Refuse any binary that is still FairPlay-encrypted.
4. Convert every Mach-O: thin to arm64, rewrite the platform to Mac Catalyst
   (each binary keeps its own SDK version), repoint the Swift UIKit overlay.
5. Edit `Info.plist` (`MinimumOSVersion`, the Mac idiom if asked, name and id).
6. Link the shims below into the main executable.
7. Sign every binary and nested bundle ad hoc, then the app with a sandbox
   entitlement set plus the app's own app-group ids, and verify each signature
   strictly.
8. Stage the app on the destination volume, move any earlier copy to the
   Trash, move the new one in, and record it in `library.json`.
9. Write the interface size into the app's own preferences (below).

### Interface size

An iPad app under Mac Catalyst draws at 77% ("Scale Interface to Match
iPad"), so its 44 pt controls and 11 pt labels come out at 34 pt and 8.5 pt,
smaller than Apple's own apps. UIKit reads two keys from the app's own
preferences at launch: `iOSMacScaleFactor` (a number that replaces the 77%)
and `UIUserInterfaceIdiomMac` (the Mac idiom, 1:1, without touching
`UIDeviceFamily`). Eider writes them into the app's container, so a change
takes a relaunch, not a reinstall, and an update keeps it. The values are
Auto, 77% (UIKit's default), 85%, 100%, 115% and Mac idiom; new installs get
Auto. Auto is 100% on the built-in display: UIKit points then map 1:1 to Mac
points, as Apple's own apps draw, and macOS already sizes those from the
resolution chosen in Displays settings. On an external display, which sits
further away, Auto scales so a point covers the same visual angle as on a
MacBook's built-in display at its default resolution (127 pt/in at 50 cm
against about 65 cm), within 100-125%: 110% on a 27-inch display at "looks
like 2560 x 1440". Eider works Auto out for the main display when it is applied
and again each time Eider opens.

No Xcode or Command Line Tools are needed to install: the install path runs
only `codesign`, `unzip` and `lsregister`. The `legacy/` folder holds the
shell installer this came from and the measurements behind the steps.

### The shims

An ad hoc signature gets no keychain, no app groups, no usable OpenGL and no
CallKit, so small libraries are linked in (built by `Scripts/build-shims.sh`):

- keychain: an emulated keychain stored in the app's container, so a sign-in
  survives a relaunch (`--no-keychain` opts out).
- OpenGL ES: run-time GL lookups are answered by OpenGL ES instead of desktop
  OpenGL, for apps that link OpenGL ES.
- app groups: a writable app-group folder inside the app's own container,
  because macOS denies an ad hoc signed app its real ones.
- CallKit: CallKit keys its clients by an application identifier an ad hoc
  signature cannot carry, so the system refuses the app's call provider and
  crashes when a call is placed. For apps that link CallKit, the app's own
  "use CallKit for this call?" checks answer no, so an app with its own call
  path (WhatsApp) takes it. An app with no such fallback gains nothing.
- camera: for apps that link AVFoundation, a requested frame rate outside what
  the active camera format supports is moved to the nearest supported one
  (iPhone-style variable rates against a fixed 30 fps Mac webcam otherwise
  crash the app at the first video frame).

A bundled "keychain fix" tweak library is replaced by an empty one so it
cannot defeat the keychain shim.

## What does not work

- Encrypted IPAs (App Store downloads) are refused. Eider decrypts nothing;
  the App Store section asks a third-party Telegram bot for a decrypted copy
  of a free app, and that part is not yet proved against the bot.
- Push notifications, iCloud and in-app purchase need a real signature and
  entitlements; under an ad hoc signature they do not work.
- App extensions are outside the shims (`--remove-extensions` drops them,
  which often helps an app that will not sign or open).
- Logins stored by the keychain shim are a plain file under ordinary file
  permissions in the app's container, not behind your login password.
- Game controls through PlayTools exist only in `legacy/`, not in Eider.
- An app built for a newer iOS than it adopted behaves as it would there.
  Some apps break under `--mac-idiom`.

## Security model

- Sources, IPAs, their `Info.plist` files and file names are untrusted: https
  only (http only to this Mac, and only for a source you added by a loopback
  address), checked on every redirect.
- Archive entries may not escape the extraction folder, symlinks are recreated
  only with relative targets without `..`, and the 8 GB cap counts bytes
  actually written.
- Nothing from an IPA runs during install; names are stripped of control and
  bidi characters; bundle ids are validated before they become paths.
- A catalog install must yield the app the source listed, and a bundle already
  at the destination is replaced only if Eider installed it or you pass
  `--force`; the old copy goes to the Trash, never deleted.
- Downloads are checked against a published SHA-256 and the first hash an
  address ever served, and resume only against the same address and version.

Report vulnerabilities as described in [SECURITY.md](SECURITY.md).

## Building and testing

```
swift build
swift test
Scripts/build-shims.sh      # compile the shims into build/shims
Scripts/call-shims.sh       # the CallKit and camera shims, no app or camera needed
Scripts/engine-e2e.sh       # install engine, judged by effect, 28 checks
Scripts/e2e.sh              # source, install, update, doctor, uninstall;
                            # EIDER_E2E_CRASH_CHECKS=1 adds the crash
                            # checks (missing library, throwing tweak), one crash window each
Scripts/make-app.sh         # assemble and ad hoc sign build/Eider.app
```

The end-to-end scripts install only into temporary folders and run `eider`
as on a Mac with no developer tools. See [CONTRIBUTING.md](CONTRIBUTING.md)
and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Credits

Inspired by Feather (sources) and PlayCover (the install mechanism). Eider is
not affiliated with either and contains no code from them or from PlayTools.
MIT licence; see [LICENSE](LICENSE).
