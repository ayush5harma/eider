# Architecture

Eider adds sources (repository JSON), downloads IPAs from them, and installs
each one as an ordinary Mac app on Apple silicon. One Swift package holds the
Mac app, the `eider` CLI, and the libraries the iOS app (`Apps/EiderMobile`)
is built on: EiderCore, EiderSign, EiderInstall and EiderPairing (docs/IOS.md).
The Mac side:

```
Eider.app (Sources/EiderApp)      eider CLI (Sources/eider)
            \                        /
                 EiderKit (Sources/EiderKit)
                          |
                 EiderCore (Sources/EiderCore)
```

EiderCore holds the platform-neutral half (catalog, downloads, update matching,
paths, image cache, browse index) and also builds for iOS (docs/IOS.md).
EiderKit re-exports it (`@_exported import EiderCore`), so the CLI and the Mac
app import EiderKit alone. Directories marked (Core) below live in
`Sources/EiderCore`; the rest in `Sources/EiderKit`.

## Modules (one directory each, one owner each)

| Directory | Holds | Key public names |
|---|---|---|
| `Support/` (Core) | paths, hashing, version, display text, bundle-id check, image cache | `EiderPaths`, `Hashing`, `EiderVersion`, `DisplayText`, `BundleIdentifier`, `ImagePipeline` |
| `Support/` | process runner | `ProcessRunner` |
| `MachO/` | Mach-O reading and editing in pure Swift | thin to arm64, platform rewrite, add load command, change install name, encryption check |
| `Engine/` | IPA to installed app | `Installer`, `InstallOptions`, `InstallEvent`, `InstallFailure` |
| `Library/` | registry of installed apps, uninstall | `InstalledApp`, `LibraryStore`, `Uninstaller` |
| `Operations/` | the flows the CLI and the Mac app share: catalog lookup, download, install, update, uninstall, interface size | `AppOperations`, `OperationEvent`, `OperationFailure` |
| `AppModel/` | the Mac app's state: sidebar sections, activity, settings, Eider's own update | `AppModel`, `ActivityModel`, `AppSettings`, `ReleaseCheck`, `AppUpdater` |
| `AppStore/` | App Store search, and the Telegram bot fetch through `tdl` (docs/APPSTORE.md) | `AppStoreModel`, `StoreSearch`, `TelegramTool`, `DecryptBot` |
| `Catalog/` (Core) | source formats and the source list | `CatalogSource`, `CatalogApp`, `CatalogVersion`, `SourceParser`, `SourceStore` |
| `Downloads/` (Core) | fetching IPAs; a large file from a host that offers ranges comes in parallel parts, each on its own connection (`RangedTransfer`) | `DownloadManager`, `DownloadEvent` |
| `Updates/` (Core) | installed version against catalog version, written against `InstalledRecord` (which `InstalledApp` adopts) so the iOS app can bring its own record type | `UpdateChecker`, `UpdateOffer` (EiderKit names `UpdateOffer<InstalledApp>` `AvailableUpdate`), `AppVersion`, `InstallOrigin` |
| `Browse/` (Core) | the catalog flattened for search | `BrowseIndex`, `BrowseFilter`, `InstallStatus` |
| `Setup/` (Core) | the setup file a Mac copies into the iOS app: parsing, import decisions and the result file (docs/IOS.md, "Setup file") | `SetupInbox`, `SetupImporter`, `SetupTarget`, `SetupResult` |
| `Diagnostics/` | why an installed app did not launch | `LaunchProbe`, `LaunchDiagnosis`, `LaunchClassifier` |

## Rules every module follows

- State lives under `EiderPaths.home`; nothing reads
  `~/Library/Application Support` directly. Tests and scripts set `EIDER_HOME`.
- The install path runs on a Mac with no Xcode and no Command Line Tools.
  Allowed external programs: `/usr/bin/codesign`, `/usr/bin/unzip`,
  `/usr/bin/ditto`, `/usr/bin/open`, `/usr/bin/log`, and `lsregister`; for the
  App Store section, `/usr/bin/tar` (unpacks the `tdl` download) and `tdl`.
  Never `lipo`, `vtool`, `otool`, `install_name_tool`, `clang`, `xcrun` or
  `python3`: on a stock Mac those are stubs that ask to install the tools.
- Shims are compiled once by `Scripts/build-shims.sh` (developer machine or
  CI) and found at run time through `EIDER_SHIMS_DIR`, else beside the
  executable (`../share/eider/shims`), else in the app bundle
  (`Contents/Resources/shims`).
- The shims are `libipakeychain` (unless `--no-keychain`), `libipagroups`
  (always), and three linked only when some binary in the bundle links the
  framework each one corrects: `libipagles` (OpenGLES), `libipacallkit`
  (CallKit) and `libipacamera` (AVFoundation). `libipagles` answers two
  things the Mac gets wrong for a converted app: run-time lookups of `gl...`
  functions, and CoreVideo turning a pixel buffer into a texture
  (`Scripts/probes/gles-textures`). `libipakeychain` also keeps an app's own
  keys when the keychain refuses them (`Scripts/probes/keychain-keys`).
  `libipagroups`, being the one every app gets, also keeps a share sheet open
  when the app wraps it in a popover of its own, which AppKit otherwise closes
  the moment the system's picker opens (`Scripts/probes/share-sheet`). The
  decision is
  `ShimLinker.shimsToLink`; a dylib path read from an IPA is only compared to
  those fixed framework names, never used to build a path. `libipaquirks`
  applies per-app workarounds for an app's own code under Catalyst from a
  table, `AppQuirks.all`: each row is {bundle id, class, selector, forced BOOL
  return}. It is linked last, only when the IPA's own bundle id (not a
  `--bundle-id` override) has a row, and the installer writes that app's rows
  into the bundle as `EiderQuirks.plist` before signing (replacing, never
  following, whatever the IPA shipped under that name). The shim applies a
  row only when the class and method exist and the method is a BOOL getter
  with no arguments. The first row is YouTube's, whose launch sequence loses
  the race with Catalyst's late first scene and leaves a blank window.
  `libipaneutralised` is the empty stand-in for a keychain-fix tweak.
- The app is signed with a fixed sandbox entitlement set plus one thing read
  from the IPA: `com.apple.security.application-groups`. `AppGroups.read`
  takes it from the main executable's own signature
  (`MachOEntitlements`, pure Swift, before conversion rewrites the binary)
  because apps such as iSH read their group id back from their own signature
  and crash on nil without it. Nothing else of the original entitlements is
  copied: `application-identifier`, the team id and keychain groups belong to
  a developer account, and an ad hoc signature that claims them is killed. Each
  group id must be plain letters, digits, `.`, `-`, `_` (at most 255 bytes, at
  most 32 groups, no `..`), because the groups shim turns it into a path; others
  are dropped with an install warning. `libipagroups` still redirects the
  container, since macOS refuses an ad hoc app the real one, and stores each
  signed group's preferences (NSUserDefaults suites, their persistent domains and the CFPreferences
  functions) under the domain `ipagroups.<group>` in the app's own container:
  launched through LaunchServices, cfprefsd refuses every write to a domain
  named after one of the app's groups, so a sign-in kept there was lost at
  each relaunch.
- Interface size (`InterfaceScale`, `AppPreferences`) is two keys UIKitCore
  reads from the app's own preferences at launch (`updateGlobalUserInterfaceIdiom`,
  macOS 27.3): `iOSMacScaleFactor` replaces Catalyst's 77% iPad scale and
  `UIUserInterfaceIdiomMac` runs the Mac idiom. They are written through
  cfprefsd into `<Containers>/<id>/Data/Library/Preferences/<id>` after
  placement and by `AppOperations.setInterfaceScale` (`eider scale`), never into
  the bundle, so the signature is untouched and a change needs only a relaunch.
  The choice is `InstallOptions.interfaceScale` (absent, nil, for entries written
  before it: the preferences are then left alone), so updates keep it; new
  installs default to Auto at the CLI and in the install sheet. Auto is resolved
  from the main display by a pure function (`InterfaceScale.autoFactor`) when
  applied and again at each launch of Eider.app
  (`refreshAutoInterfaceScales`). Writing before the app's first launch is safe:
  containermanagerd adopts the existing `Data` folder.
- Nothing from an IPA or a source is trusted: https only (http for loopback
  only for a source added by a loopback address and its items, never from a
  remote source, a redirect from https or an `eider://` link; plus file URLs
  for a local source), archive entries may not escape the extraction
  directory (symlinks are never extracted by unzip: they are recreated after,
  relative and without `..`), sizes are capped on bytes written, encrypted
  binaries are refused, and no code from the IPA runs during install.
- A bundle id is validated by `BundleIdentifier.isValid` wherever it becomes
  a path or a signing input, or names an installed app: an IPA's
  `CFBundleIdentifier`, `--bundle-id`, library.json, and every command whose
  id becomes a path (`uninstall`, `open`, `doctor`, `update`, `scale`). A source's own
  id (`CatalogIdentifier`) is a label for showing and matching only, as other
  clients treat it: it is cleaned by `DisplayText` and capped at 255 bytes,
  never strictly checked, so it must never be used as one. It is only compared
  (with the IPA's id as `expectedBundleID`, and with installed ids for updates),
  names a download file only when it passes the strict check (otherwise a
  digest stands in, `DownloadManager.fileName`), and is never the installed
  app's id. Names and versions pass through `DisplayText` at the model boundary.
- A bundle at the install destination is replaced only if the library recorded
  it or `force` is set, and the old copy goes to the Trash, never deleted.
- Entries sharing a bundle id and a name within a source are merged into one
  `CatalogApp` (`CatalogMerge`, called by `SourceParser.parse` and when
  `SourceStore` loads a copy saved before merging); a bundle id is not an
  app's identity (tweak sources list many apps under one). `SourcedApp.id` is
  "<source url>|<bundle id>", plus "|<name>" where the source lists several
  names under that id (`SourcedApp.entries(of:)`), so it is unique per source;
  `allApps()` suffixes `#2`, `#3` should a hand-edited file still collide.
  `CatalogSource.mergeRule` records the rule a copy was merged under; one with
  another rule (or none) is refetched at launch and by `eider source refresh`. "Newest version" is one rule, `CatalogVersion.ranksAbove`, used
  by the merged order, installs and `UpdateChecker`: numeric versions by number,
  never a hash or label above a number, date only as a late tie-break
  (docs/SOURCES.md).
- Provenance and update matching. A catalog install or update records an
  optional `InstallOrigin` on the library entry: the source's address and the
  entry id and name as the source lists them. The listed id may differ from the IPA's own
  (an entry listed as "com.kdt.l!vecontainer" installs as
  "com.kdt.livecontainer"), so the origin is the only link back to the entry.
  The strings are data, compared with the catalog and never made into a path.
  The key is absent in entries written before it, and those load unchanged
  (an origin without a name matches the id's only entry, or the entry named like
  the installed app);
  a file or plain-address install has none. `UpdateChecker` takes, per
  installed app, the origin's entry if that source is still added and still
  lists it (id and name) with that entry's other releases (below); otherwise, for an old entry, the entries with its
  bundle id in the source it recorded; otherwise the entries with its bundle id
  in any source that lists one name under that id (where several apps share an
  id, which of them this is cannot be told, so nothing is offered).
  A known origin is never widened to other sources. The offer is the
  candidate version that `ranksAbove` the rest, only if it is newer than the
  installed version (`AppVersion.isNewer`), and it names the source and entry
  it comes from.
  A tweak source lists each release of a tweak as its own entry with the tweak's
  version in the name, and keeps the old ones ("Facebook (Plus 1.1.5)" and
  "(Plus 1.1.6)", both app version 591.0.0). `ReleaseName` therefore splits a
  name into a family and its release numbers: dotted numbers go, with the empty
  brackets they leave; everything else stays, so "NFB" and "NFB+TWI", "no
  plugins" and not, "iOS 15" and "iOS 16", a beta and a release are different
  families. Two dotted numbers stay too: a platform's ("iOS SDK 16.5") and the
  app's own version beside the tweak's ("(5.2.2) Downgraded to 20.21.6"), which
  says which build of one release this is. Within the origin's family the
  highest app version wins, then the highest release in the name (compared
  number by number, only between names with the same count of them), then the
  date, then the first listed. At the installed app version a higher release in
  the name is an update by itself (`UpdateOffer.isSameAppVersion`; `fromText`
  and `toText` then show the names' numbers); a lower app version is never one.
  The install records the offered entry's name as the new origin. The merge in
  `CatalogMerge` keeps exact names, because each release is a row a person can
  pick and its versions would read "591.0.0" several times; the any-source
  fallback keeps them because it guesses from the bundle id alone, and a looser
  reading would make that guess in more sources.
  `AppOperations.update` installs exactly that version from
  there, keeps the installed options and data, and passes the installed id as
  `replacingBundleID`: an IPA whose final id differs stops before placement,
  so an update can replace the app it was asked to or nothing, never add a
  second one. The CLI (`eider list`, `eider update [--all]`) and the app use
  the same matcher. The app works the list out off the main actor at each
  reload, fetches sources older than six hours in the background at launch,
  runs Update All one app at a time through Activity, and shows the count on
  the Updates sidebar item and the Dock tile (`DockBadge`).
- Catalog parsing is hot (one source in use lists 17,430 entries): dates in the
  common shapes are read by hand (`InternetDate`) before any formatter,
  warning text is built only when a warning is written, and printable ASCII
  skips the Unicode filter. `SourceStore` writes `sources.json` compact and
  keeps the flattened catalog (`allApps()`) until the list changes.
- Errors carry a stable code and a sentence a person can act on. Progress is
  a stream of typed events; the CLI prints them or emits JSON lines, the app
  draws them.
- A launch is judged "running" only after the process has stayed up for
  `LaunchProbe.defaultSettle` (8 s; `--settle` on `open` and `doctor`). The
  `LaunchDiagnosis.Code` strings are a stable contract: add, never rename.
  `LaunchClassifier` is a pure function over log and crash-report lines and
  checks `uncaught_exception` first (an exception line proves the app ran past
  dyld and code signing); it is given the Mach-O file names in the bundle so
  the summary can name the binary whose frame threw. A process that stays up
  is checked once more: if its window holds nothing but its title bar and
  container groups (an alert sheet or a toolbar counts as content)
  (`WindowContent`, through the Accessibility API, so only with that
  permission) and its log shows UIKit's "whose view is not in the window
  hierarchy", the answer is `window_not_attached`, with the app left running.
  Either signal alone is common in apps that work (a game draws into one view
  with no accessible content; the warning is often harmless), so both are
  required, and the window is read first so a window with content never pays
  for a log query.
- No code is copied from Feather, PlayCover or PlayTools (GPL and AGPL); this
  repository is MIT.

## Adding a quirk row

An app that misbehaves because of its own code, and whose fix is one BOOL
getter answering YES or NO (a server-side feature switch, typically), needs
one row in `AppQuirks.all` (Sources/EiderKit/Engine/AppQuirks.swift), no
shim change:

1. Find the getter: the class and selector, from the app's own binary
   (`class-dump`, or the selectors near the symptom in a crash or log line).
   It must be an instance method returning BOOL with no arguments.
2. Prove it by effect on a scratch install: force the getter in a debugger or
   with a throwaway row, open the app through `open`, and compare what it
   shows (`eider doctor`, or what its window holds through the Accessibility
   API; System Events' "entire contents" answered 0 for every Catalyst window
   on macOS 27.3) with and without the row.
3. Add the row with `why`: what goes wrong without it and what was measured,
   with the app version and the date. `AppQuirksTests` checks its shape.
4. Reinstall the app: rows are written at install time, so an installed copy
   picks up a new row only through a reinstall or an update.

`eider doctor` reports `window_not_attached` for the most common case seen so
far, a window left empty by a launch sequence that ran before Catalyst's late
first scene; that diagnosis asks the user to report the app so a row can be
added. There is no generic remedy: which controller belongs in the window is
the app's own private state, and attaching a guessed one could break an app
that works, so none is offered even behind an option.

## Updating Eider itself

- **Mac.** `ReleaseCheck` (EiderKit) reads the project's release list from
  GitHub and, for a newer version, the release's `Eider-<version>.zip` with
  the SHA-256 GitHub lists for it. `AppUpdater` downloads it through
  `DownloadManager`, checks the checksum, unpacks it beside the running bundle
  with `ditto`, requires exactly one `Eider.app` with Eider's bundle id, the
  expected version and a signature `codesign --verify --deep --strict`
  accepts, moves the old bundle to the Trash and renames the new one into
  place; a failed rename puts the old one back. The app relaunches itself
  (`AppRelauncher`); `eider self-update` does the same for the bundle the
  command is inside. Eider is ad hoc signed, so there is no developer identity
  to pin: the trust is what GitHub lists for the release, the same as
  downloading the zip by hand. `Scripts/update-e2e.sh` proves the whole path
  against the real release list with an older copy in a temporary folder.
- **iOS.** `SelfUpdate` (EiderCore) names Eider's own source
  (`site/src/apps.json`, published as `apps.json` on the site) and its one
  entry. The running app joins the update check as an in-memory installed
  record with that origin, so an update is an ordinary offer in Updates and is
  signed under the running bundle id. See docs/IOS.md, "Updating Eider itself".
- **Releases.** `Scripts/release.sh` builds the Mac zip, the command line
  tarball and the unsigned `Eider-iOS-<version>.ipa`
  (`Scripts/build-ios-ipa.sh`), and records the IPA in `site/src/apps.json`
  (`Scripts/own-source.py`). The Mac and iOS apps share one version number.

## Reference implementation

`legacy/` (`bin/`, `lib/`, `test/`) is the shell installer this project grew from
(`ipa-install-on-mac`). It stays until the Swift engine passes the same
end-to-end checks, and is the specification for anything not written here.
