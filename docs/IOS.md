# Eider for iOS

The Mac app's sources, browsing, versions, downloads, library and updates, on iPhone and iPad, plus two things only the device needs. A **Certificates** section holds the user's own signing certificates. **Install** signs an IPA with one of them and installs it on the same device.

## Scope

- **Sources.** Add, remove, refresh, import and export, with the same formats, URL policy and 64 MB cap as the Mac app (docs/SOURCES.md).
- **Browse and search.** The same merge rule as the Mac app: same bundle id AND same normalised name. App detail shows the Version History.
- **Downloads.** Resumable, with hashes checked as on the Mac. A file of 4 MB or more from a host that offers byte ranges comes in up to 16 parallel parts.
- **Library.**
  - IPAs the user downloaded or imported, from the Files app, the share sheet or "Open in".
  - The apps Eider signed and installed, each with its origin entry (source URL, bundle id, name) so Updates can follow it.
- **Updates.** Origin entry first, with its later releases when the source lists each under its own name ("Plus 1.1.5", "Plus 1.1.6"), then the same bundle id across sources only when that id has a single name. A tab badge, as on the Mac.
- **Certificates.**
  - Each certificate is one `.p12`, its password and one `.mobileprovision`, added together.
  - Shown: name, team, type (development, ad hoc, enterprise), expiry, whether this device is in the profile, and revocation status (OCSP).
  - The password lives in the Keychain, never in a plist or database.
  - One certificate is the default.
- **Signing options.** The installer options Feather offers, including library injection and an app-group redirect, remembered between installs. See "Signing options" below.
- **Install on this device.** See "Installing" below.
- **Setup file** (since 0.2.3; not yet run on a real device). A Mac that set the iPhone up can hand Eider its sources, certificate, pairing file and the origins of the apps it installed. See "Setup file" below.
- **Wide screens** (0.2.2 and later, as on an iPad). Library, Updates, Sources and Certificates show cards in as many columns as fit; app, source and certificate pages, Settings and the Install sheet use two columns. A card does not swipe: its actions are in the touch-and-hold menu. On iOS 18 and later the five sections are in a sidebar on iPad and a tab bar on iPhone.

Out of scope: Mac-only engine features (Catalyst conversion, the Mac shims, Interface Size, diagnostics of launched apps).

## Signing options

The Install sheet offers the installer options Feather offers and remembers the last ones chosen. Feather's options manager was read for the list of options only (it is GPL); the code is Eider's own.

### In the Install sheet

The sheet keeps the app's own fields (name, bundle id, version) and the certificate, then one summary row per group; each row opens a short form. Every option is a `SigningOptions` field in EiderSign; nil or off leaves the app as it is.

| Group | Option | What EiderSign does |
|---|---|---|
| This app | Name, Bundle ID, Version | `CFBundleDisplayName` + `CFBundleName`; `CFBundleIdentifier`; `CFBundleVersion` + `CFBundleShortVersionString` |
| General | Install Method | Manifest server or pairing (Settings; the setup under it is headed Install on this iPhone, or iPad) |
| | Delete IPA After Install | Removes the IPA from the library once the install succeeded |
| Appearance | Appearance | `UIUserInterfaceStyle` = Automatic, Light or Dark; App Default leaves it |
| | Remove Localized Names | Deletes `CFBundleDisplayName` and `CFBundleName` from every `<lang>.lproj/InfoPlist.strings`, so one name (yours, if set) shows in every language |
| Compatibility | Minimum iOS | `MinimumOSVersion` (numbers and dots, refused otherwise) |
| | Enable File Sharing | `UIFileSharingEnabled`, `UISupportsDocumentBrowser`, `LSSupportsOpeningDocumentsInPlace` |
| | ProMotion | `CADisableMinimumFrameDurationOnPhone` |
| | Game Mode | `GCSupportsGameMode` |
| | iPad Full Screen | `UIRequiresFullScreen` |
| | Remove Supported Devices | Deletes `UISupportedDevices` |
| Injection | Libraries | `.dylib` files and `.framework` folders copied into `Frameworks/`, each with an `LC_LOAD_DYLIB` in the main executable |
| | Load Path | `@executable_path/Frameworks/<name>` (default: works whatever the run paths) or `@rpath/<name>` (warns when the app has no `@executable_path/Frameworks` run path) |
| | Inject into Extensions | Also loads them from each extension, as `@executable_path/../../Frameworks/<name>` |
| | Remove Injected Dylibs | Drops every main-executable load command for a `.dylib` inside the app, except `libswift*`, and deletes the file. A heuristic: an app's own loose `.dylib` looks the same |
| | Redirect App Groups | See below. On by default |
| Advanced | Remove URL Schemes | Deletes `CFBundleURLTypes` |
| | Remove App Extensions | Deletes `PlugIns/` and `Extensions/` |
| | Remove Watch App | Deletes `Watch/`, `WatchKit/`, `com.apple.WatchPlaceholder/` |
| | Remove Files | Relative paths inside the app; absolute paths, `..`, `Info.plist` and the main executable are refused before anything changes |
| | Bundle ID Replacements | Exact nested bundle id -> new id |
| | Name Replacements | Display name -> new name, in every bundle |
| | Entitlements | A plist signed over the profile's entitlements, limited to what the profile grants (below) |

**Identifier rewriting.** With a new bundle id, every nested app and extension whose id is the old one followed by a dot gets the new prefix (`com.old.app.widget` -> `com.new.app.widget`), and so do `WKCompanionAppBundleIdentifier` and `NSExtension.NSExtensionAttributes.WKAppBundleIdentifier`. EiderSign makes all Info.plist changes itself and hands zsign none: zsign's rename replaces the old id anywhere inside a nested one, which applied a new id containing the old one twice (`com.a` -> `com.a.b` gave `com.a.b.b.widget`). An explicit profile is checked against the final ids of the bundles that survive the removals, so an app signs with a profile for its own id once its extensions are removed.

**Custom entitlements.** iOS kills an app whose signature claims what its profile does not grant, so the file can only choose within the profile: keys the profile lacks are dropped, a capability the profile turns off stays off (asking for `false` is always allowed), strings and arrays keep only values matching the profile's patterns (`TEAM.*`), and `application-identifier` and the team id stay the profile's. The sheet warns about keys the selected profile does not list; signing names everything it dropped under Progress.

**Every extension gets the signing profile.** zsign with one identity replaces only the main app's `embedded.mobileprovision`. iSH 1.3.3's file provider kept its TestFlight profile and iOS refused the install: "Failed to install embedded profile for app.ish.iSH.FileProvider: 0xe800801f (Attempted to install a Beta profile without the proper entitlement.)" (measured 2026-11-28). EiderSign now writes the profile into every app and extension, as Xcode does.

Not implemented: Feather's "PPQ protection" (random bundle-id suffixes to dodge Apple's revocation checks), which exists to evade Apple's certificate-abuse detection. Feather's bundled tweak loaders (rewriting a tweak's CydiaSubstrate dependency to a bundled ElleKit) are not either; a library that needs a loader must bring it.

### App groups

A wildcard profile (`TEAM.*`) cannot grant `com.apple.security.application-groups`, and nobody can get a profile for another team's group, so a re-signed app is signed without its groups. `containerURLForSecurityApplicationGroupIdentifier:` then answers nil and apps that use the answer unchecked die. Measured 2026-11-28 on the iPhone 17 Pro, iOS 27: iSH 1.3.3 signed with the owner's wildcard development profile ended at launch with `NSInvalidArgumentException: -[NSFileManager createDirectoryAtURL:...]: URL is nil`, signal 5.

**Redirect App Groups** (on by default) acts only when the app's own signature, or an extension's, declares groups the entitlements being signed do not grant (EiderSign reads them from the code signature). It then injects `libEiderGroups.dylib` into the app and every extension and records the groups under `EiderAppGroups` in each injected bundle's Info.plist. The library (`Shims/ipa-groups-ios.m`, the iOS counterpart of the Mac's `ipa-groups.m`):

- answers a nil container URL with `<home>/Library/Group Containers/<group>` in the app's own container, created on first use;
- renames those groups' preference domains (`NSUserDefaults` suites, the `CFPreferences` app-id functions) to `ipagroups.<group>`, so they are ordinary suites in the app's container;
- answers the two ways apps read their group ids from their own signature with the recorded groups: a `__TEXT,__entitlements` section request (the simulator's layout; the answer is the signed entitlements plus the groups) and `SecTaskCopyValueForEntitlement`. iSH needs the first: with only the container redirect it still asked for a nil group, because it reads that section, then its signature in memory.

Each process keeps its own copy of each group's data; nothing is shared with any other app, and an extension does not share with its app.

It is built by the `EiderGroups` target of `Apps/EiderMobile` (arm64, iOS 17) and embedded unlinked as `Eider.app/Frameworks/libEiderGroups.dylib`; Eider itself never loads it.

**Proved on 2026-11-28** with that exact build: iSH 1.3.3 (its own GitHub release, `builds/813/iSH.ipa`) signed on the Mac by EiderSign with a wildcard development certificate and the redirect, installed with `xcrun devicectl device install app`, launched with `devicectl device process launch`, stayed running with the same pid for 12 s in `devicectl device info processes`, and unpacked its root file system (556 files) into `Library/Group Containers/group.app.ish.iSH` of its own container. The same IPA signed without the redirect was not running 2 s after launch. To repeat it:

```
EIDER_SIGN_REAL_APP=/tmp/iSH.app \
EIDER_SIGN_REAL_P12=<p12> EIDER_SIGN_REAL_PASSWORD_FILE=<file holding the password> \
EIDER_SIGN_REAL_PROFILE=<mobileprovision> \
EIDER_SIGN_REAL_GROUPS_LIBRARY=<Eider.app>/Frameworks/libEiderGroups.dylib \
swift test --filter RealAppSigningTests
```

### Remembered choices

Whatever is chosen when Install is tapped becomes the next install's starting point: every toggle, appearance, minimum iOS, injections and their settings, the app-group redirect, removals and replacements, the entitlements file, delete-after-install and the certificate. The install method is the app-wide setting it already was. Name, bundle id and version are remembered per app, under the bundle id the app shipped with (an imported IPA learns it at its first install). Update All uses the same memory. They are `SigningPreferences` (EiderSign), stored as one JSON value in UserDefaults; each key decodes on its own, so a save from an older version keeps what it can. Injected libraries and entitlements files are copied into the app's home (`Injections/`, `Entitlements/`), so a remembered choice outlives the file it was picked from.

**Settings > Signing Defaults** shows the same five groups bound to the remembered values, the certificate, and the per-app overrides (swipe to forget one). Reset to Defaults returns every option to how Eider ships and keeps the certificate and the per-app overrides.

The Mac app's install options sheet remembers its last confirmed interface size, Mac idiom, keychain shim, removing extensions and extra dylibs in `settings.json` under `EIDER_HOME` (`AppSettings.lastInstallOptions`); not the name or bundle id (they belong to one app) and not Reset Data. Use Defaults in the sheet forgets them.

### Accessibility identifiers

- Install sheet: `install.certificate`, `install.addCertificate`, `install.displayName`, `install.bundleID`, `install.version`, `install.dismiss`, `installButton`, `installProgress`, `installDetail`, `installSigningNote`, `install.goHome`, `installFailure`, and one row per group `signingSection.general|appearance|compatibility|injection|advanced`.
- Group forms: `signing.installMethod`, `signing.deleteIPAAfterInstall`, `signing.appearance`, `signing.removeLocalizedDisplayNames`, `signing.minimumOSVersion`, `signing.enableFileSharing`, `signing.enableProMotion`, `signing.enableGameMode`, `signing.requiresFullScreen`, `signing.removeSupportedDevices`, `signing.addInjection`, `signing.injection.<file>`, `signing.injectionPath`, `signing.injectIntoExtensions`, `signing.removeInjectedLibraries`, `signing.redirectAppGroups`, `signing.removeURLSchemes`, `signing.removeExtensions`, `signing.removeWatchApp`, `signing.removeFilePath`, `signing.addRemoveFile`, `signing.bundleIDReplacement.from|to|add`, `signing.nameReplacement.from|to|add`, `signing.entitlementsFile`, `signing.entitlementsWarning`, `signing.removeEntitlements`, `signing.chooseEntitlements`.
- Eider's own source: `sources.addEiderSource`, `sources.dismissEiderOffer`, `updates.addEiderSource`, `settings.addEiderSource`, `settings.updateEider`.
- Settings: `settings.signingDefaults`; Signing Defaults: `signingDefaults.certificate`, `signingDefaults.app.<bundle id>`, `signingDefaults.reset`, `signingDefaults.confirmReset`.
- Mac sheet: `installOptions.interfaceSize`, `installOptions.macIdiom`, `installOptions.keychainShim`, `installOptions.displayName`, `installOptions.bundleID`, `installOptions.removeExtensions`, `installOptions.resetData`, `installOptions.chooseLocation`, `installOptions.useDefaults`.

## Modules

All in this repository's Package.swift. iOS 17 is the minimum. Liquid Glass is used on iOS 26 and later, with fallbacks.

| Target | Platforms | What it holds |
|---|---|---|
| `EiderCore` | macOS, iOS | Platform-neutral code moved out of EiderKit: Catalog, Downloads, update matching, version compare, paths, image cache, BrowseIndex/BrowseFilter, SourceListIO, plus the setup file (`Setup/`) and the self-update constants (`SelfUpdate`). EiderKit depends on it and re-exports it, so the Mac code keeps compiling unchanged. |
| `EiderSign` | macOS, iOS | Signing: the vendored zsign C++ sources (MIT, zhlynn/zsign) built as a C++ target against OpenSSL (krzyzanowskim/OpenSSL, binary xcframework), behind a small Swift API. Also certificate import and inspection (p12, mobileprovision, OCSP). |
| `EiderInstall` | macOS, iOS | Unpack and repack IPAs (ZIPFoundation, MIT), the device's own HTTPS server for the IPA, the manifest server URL, and the itms-services hand-off. |
| `EiderPairing` | macOS, iOS | Pairing mode: install through the iPhone's own installation service over RemotePairing and LocalDevVPN, on `IDeviceFFI` (idevice, MIT, a binary release asset). See "Pairing mode". |
| `Apps/EiderMobile` | iOS | The SwiftUI app: an Xcode project that depends on the three libraries above. |

EiderKit, the `eider` CLI and the Mac app stay macOS-only.

## Installing on the device itself

What we know as of 2026-11-28 (iOS 27.3 on the test iPhone):

- iOS installs an app from an `itms-services://?action=download-manifest&url=<https manifest>` link.
- Feather's fully local mode served the manifest from the device over HTTPS. It used a public wildcard certificate for a domain that resolves to 127.0.0.1 (backloop.dev). That certificate was revoked for key compromise, because its private key was published, and the service closed on 2026-09-04. **Eider does not ship or download anyone's published private key.**
- Feather's semi-local mode depends on a third-party manifest service, and its pairing-file mode needs a computer-made pairing file plus a VPN app. Both have open bug reports on iOS 27.

**Proved on 2026-11-28** on the iPhone 17 Pro, iOS 27.3: an itms-services install succeeds when the HTTPS server's certificate chains to a root the user installed as a profile and turned on in Certificate Trust Settings, even with that root name-constrained (critical nameConstraints permitting only an IP /32, `127.0.0.1/32` and `DNS:localhost`). That run served the manifest and IPA from the Mac at its LAN address 192.168.1.117; the phone fetched the manifest, then HEAD and GET of the IPA over that HTTPS, and the app installed.

**Measured on 2026-11-28, same iPhone: appstored refuses a loopback manifest URL** before it connects at all. The device syslog:

```
appstored: [48A7887] Manifest for UPP: https://127.0.0.1:62744/<token>/manifest.plist clientID: itunesstored
appstored: <ERROR> [48A7887] The manifest URL isn't external: https://127.0.0.1:62744/<token>/manifest.plist
appstored: <ERROR> Could not load download manifest with underlying error: Error Domain=ASDErrorDomain Code=850 "Invalid manifest URL" ... "The manifest URL isn't external"
appstored: alert "Cannot connect to 127.0.0.1"
```

**Measured later on 2026-11-28, same iPhone: the manifest must come from another host; the IPA may come from the iPhone.**

- appstored refuses a manifest served by the iPhone at its own Wi-Fi address too, not only at loopback: `https://192.168.1.50:<port>/...` got the same "The manifest URL isn't external" (ASDErrorDomain 850), shown as "Cannot connect to 192.168.1.50".
- It accepts a manifest from another host whose asset URL points back at the iPhone. The Mac served `https://192.168.1.117:8443/manifest-ext.plist` (certificate from a root the user trusted) with asset url `https://192.168.1.50:61901/<token>/app.ipa`; Eider's server on the iPhone served the IPA at its Wi-Fi address (a connection from the iPhone to itself, which the server accepts), and iTorrent 2.2.0, signed on the phone by Eider with the owner's certificate, installed and launched.

So the rule is: the manifest URL must be external to the device; the asset URL in it need not be. Feather moved to an external manifest host for the same reason. Eider serves only the IPA, from one of the iPhone's own addresses, answered only to the iPhone itself, and takes the manifest from a **manifest server** the owner runs on another computer.

**Measured on 2026-12-29, same iPhone, on mobile data with no Wi-Fi.** Eider 0.2.0 picked the only private address the phone had, `10.7.1.1` on `utun8`, the tunnel of a loopback VPN (LocalDevVPN's extension was running). The listener saw one connection, same source port, arrive once a second; the handshake never completed, and the app said Local Network was off:

```
Eider: accepted connection from 10.7.1.1:62044 to 10.7.1.1        (7 times in 6 s)
Eider: probe of 10.7.1.1 failed (unreachable): NSURLErrorDomain Code=-1001 "The request timed out."
```

appstored takes the IPA from loopback. A third-party report that loopback asset URLs may stall on iOS 27.2 did not reproduce:

```
appstored: Importing manifest asset: <UPPManifestAsset> { kind = software-package, URL = https://127.0.0.1:<port>/<token>/app.ipa }
appstored: Running HEAD operation to get size for URL: https://127.0.0.1:<port>/<token>/app.ipa
appstored: Will download package using request: https://127.0.0.1:<port>/<token>/app.ipa
appstored: Received response: ... { Status Code: 200 }
installd:  Install successful for (Customer:dev.fastsign.app)
```

With the fix the same phone logs `not serving from 10.7.1.1 on utun8: not a local network interface` and `serving from 127.0.0.1 on lo0, trusted: true`. iOS applies its cellular download limit to these downloads although they never leave the phone ("download size is within cellular limit"); an app over that limit has not been tried.

### The manifest server

An HTTPS endpoint on another host, set once in Settings > Install on this iPhone as a base URL such as `https://<host>/eider/manifest/<secret>.plist`. The path carries a secret, so the app keeps the URL in the Keychain (this device only, after first unlock) and shows it masked (`https://<host>:<port>/••••.plist`), with Paste, Save, Edit and Clear. Eider refuses a base that is not https, has a fragment, or names this iPhone (loopback, `localhost` or one of its own addresses), since appstored would refuse it.

For each install Eider opens

```
itms-services://?action=download-manifest&url=<percent-encoded manifest URL>
manifest URL = <base>?bundle=<id>&version=<v>&title=<t>&url=<ipa url>
ipa url      = https://<wifi ip or 127.0.0.1>:<port>/<32 lowercase hex token>/app.ipa
```

with each query value percent-encoded (RFC 3986 unreserved characters only), and `&` instead of `?` when the base already has a query. The manifest server answers with the usual manifest plist (`InstallManifest` in `ManifestServer.swift`): one item, one `software-package` asset whose url is `url`, and metadata `bundle-identifier`, `bundle-version`, `kind` = `software`, `title`. It needs no copy of the IPA. Its certificate must be trusted by the iPhone (a public one, or a root the user installed and trusted). A manifest server that refuses anything but an IPA URL of exactly that shape, on a private or loopback address, is fine: Eider's own URLs always have it. It must accept `127.0.0.1`, which is what a phone without Wi-Fi sends: a server that answers the check with 200 is asked again with a loopback IPA URL, and if it refuses, a phone without Wi-Fi shows "Connect to Wi-Fi" with that reason.

Readiness asks the manifest server first: a GET of the base with a made-up but valid-looking query (`bundle=dev.eider.reachability-check`, an IPA URL of the right shape). 200 or 400 counts as answering; any other status (a wrong secret gives 404 on most servers) or no connection is "Manifest Server Not Answering".

One trap: OpenSSL treats a leaf whose subject CN looks like a host or IP as a DNS name and fails the name constraints ("permitted subtree violation"). The leaf's CN is therefore "Eider local server", and the names go only in subjectAltName.

Eider's method, built in `EiderInstall`:

1. **Root.** On first use `LocalRootAuthority` creates a P-256 key in the Keychain (this device only, never exported) and a self-signed root, subject "Eider Local Install (<8 hex chars>)": CA:TRUE pathlen 0 critical, keyUsage keyCertSign + cRLSign, critical nameConstraints permitting only IP `127.0.0.1/32`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10` and DNS `localhost`. Even a leaked key could not vouch for a public site. A root without the private ranges (made before 2026-11-28 for loopback only) counts as not set up (`hasOutdatedRoot()` tells the app), and the next profile download replaces it.
2. **Trust, once.** `LocalInstaller.openProfileInstall()` serves the root as an unsigned `.mobileconfig` (`com.apple.security.root`, display name "Eider Local Install") from a plain-HTTP loopback listener at `http://127.0.0.1:<port>/root.mobileconfig`, since Safari must fetch it before the root is trusted (Safari taking a loopback profile URL is not yet verified on the device). The user installs the profile and turns on full trust in Settings > General > About > Certificate Trust Settings. `status()` reports `.notSetUp`, `.needsTrust`, `.localNetworkOff` (a LAN address was refused for want of Local Network permission and loopback did not answer either), `.unreachable` (no address answered) or `.ready` (the app adds the manifest server's three states in front: none set, not answering, or refusing 127.0.0.1 when there is no other address; and it shows a root made for loopback only as "Install the Certificate Again"); `.ready` means a URLSession with the default system trust (no delegate) reached the app's own HTTPS server at the address an install would use, with the trust appstored uses. The probe is also what raises iOS's Local Network prompt (`NSLocalNetworkUsageDescription`), during setup rather than mid-install.
3. **Server certificate.** A leaf issued by the root: CN "Eider local server", SAN IP `127.0.0.1`, the current LAN addresses and DNS `localhost`, EKU serverAuth, 300 days (iOS refuses more than 825 for a user-trusted root), re-issued when under 30 days remain, the root changed, or one of those addresses is not in its SAN. It and its key sit in the Keychain and are used as a `SecIdentity` by Network.framework TLS.
4. **Install.** `LocalInstaller.install(ipa:bundleID:version:title:manifestBase:)`:
   - picks the address by probing `LocalNetwork.installAddresses()` in order and taking the first that answers: en0 (Wi-Fi), then the hotspot bridge (172.20.10.x) and other `en` interfaces (up, IPv4, private range), then `127.0.0.1`. Tunnels (`utun`, `ipsec`) and the carrier's interface are never candidates, private address or not: loopback reaches the phone without them. A probe gets 3 s. A trusted answer wins over an untrusted one. Local Network permission is blamed only when a LAN address failed with "not connected to the internet" (how URLSession reports a denial; a denial has not been measured on this phone) and nothing else answered;
   - serves only `/<token>/app.ipa` (GET, HEAD, single byte ranges) from an `NWListener` bound to that address (for loopback, to the loopback interface too), on a random port, with a random 128-bit token per install; anything else, the old `/<token>/manifest.plist` included, is a 404. Every connection whose remote address is not loopback or one of the iPhone's own interface addresses (getifaddrs, per connection) is cancelled before a byte is read, so nothing else on the Wi-Fi gets an answer;
   - opens the itms-services link to the manifest server's URL for that IPA (above);
   - keeps the app alive with a background task, reports progress ("manifest fetched" when iOS first asks for the IPA, since the manifest is no longer Eider's to see), and reports "handed to iOS" once every byte of the IPA was served; the server stops 10 s later, or after 15 minutes without that;
   - logs each accepted and refused connection and each request to the unified log (subsystem `io.github.ayush5harma.EideriOS`, category `install`; the token stays private), so the device syslog shows the flow.
5. **Signing in between.** `LocalInstaller.prepareSignedIPA(from:sign:)` unpacks the IPA, calls the signer on `Payload/<name>.app` and repacks it uncompressed, keeping permissions and symlinks. Entries with absolute paths, `..` or symlinks out of the work directory are refused. A 99.8 MB IPA packed in 0.39 s and unpacked in 0.5 s on the Mac (debug build, 2026-11-28; `EIDER_TIMING=1 swift test --filter IPAArchiveTimingTests`); the device is not measured yet.

The parts are tested on the Mac (`swift test --filter EiderInstall`), where the Mac's own LAN address stands in for the iPhone's and the test plays the manifest server's part from the URL's query; a connection from another machine is simulated by telling the server that only loopback is its own. The whole flow with the manifest server set inside the app ran on the iPhone on 2026-12-29 (FastSign 1.3.3, then Eider over itself).

The app's setup lists three steps in order: 1) add the manifest server, 2) install Eider's certificate (the profile), 3) trust it; then Check Again. Ready means all three are in place.

It opens Settings through the Settings URL scheme (Eider is sideloaded; `openSettingsURLString` only opens Eider's own page), trying candidates in order, stopping at the first `open` that returns true and logging which. Measured on iOS 27.3, 2026-11-28, by opening each URL in Settings:

| URL | Lands on |
|---|---|
| `prefs:root=General&path=About/CERT_TRUST_SETTINGS` | Certificate Trust Settings |
| `settings-navigation://com.apple.Settings.General/About/CERT_TRUST_SETTINGS` | Certificate Trust Settings |
| `App-prefs:root=General&path=About/CERT_TRUST_SETTINGS` | the Apps page (wrong) |
| `App-prefs:General&path=About/CERT_TRUST_SETTINGS` | the Apps page (wrong) |
| `App-prefs:` | the Settings root, "Profile Downloaded" at the top after Safari downloaded a profile |

So the trust step tries `prefs:root=General&path=About/CERT_TRUST_SETTINGS`, then `settings-navigation://com.apple.Settings.General/About/CERT_TRUST_SETTINGS`, then `App-prefs:`; the profile step tries `App-prefs:`, then `prefs:root=General&path=ManagedConfigurationList` (not measured). The written path stays beside each button in case a later iOS moves a page.

From the app, iOS 27.3 did not open the trust page: the link landed on the last Settings page viewed (VPN & Device Management on an iPad). So that button reads "Open Settings", and step 3 says where to go: General > About > Certificate Trust Settings.

## Pairing mode

A second, fully local way to install, asked for on 2026-11-28 ("like Feather's idevice mode"): no manifest server, no certificate profile. Eider talks to the iPhone's own installation service, the one Xcode and Finder use, through a loopback VPN on the phone.

### How it works

1. **LocalDevVPN** (App Store id 6755608044) runs a VPN on the iPhone that routes `10.7.0.1` back to the phone itself, so an app on the phone can open a TCP connection to the phone's own RemotePairing service at `10.7.0.1:49152`. That is the service a Mac uses over Wi-Fi on iOS 17.4 and later.
2. **Pair-verify** with an RP pairing file proves Eider holds a key the phone already trusts. Eider never runs pair-setup: idevice's own `tunnel_create_rppairing` falls back to pair-setup when verification fails, and pair-setup shows a Trust dialog on the phone, so Eider's library does pair-verify only and reports a rejected file as an error.
3. **Tunnel and RSD.** The phone opens a TLS-PSK tunnel keyed by the pairing; idevice's user-space TCP stack runs inside it, and the RSD handshake lists the services (85 on iOS 27.3).
4. **Install.** AFC (`com.apple.afc.shim.remote`) uploads the signed IPA to `PublicStaging/<bundle id>.ipa`, then installation_proxy (`com.apple.mobile.installation_proxy.shim.remote`) installs it with `CFBundleIdentifier` in its options, reporting percent complete. The staged file is removed afterwards if installd left it.

The parts live in two places:

- `Native/IDeviceFFI`: a small Rust static library over idevice (jkcoxson/idevice, MIT), pinned at `c8fff6d` (2026-11-22, which follows the 2026-11-16 fix for iOS 27.2+ requiring one RSD UUID per tunnel), with only the features it uses: `remote_pairing`, `tunnel_tcp_stack`, `rsd`, `afc`, `installation_proxy` and `ring`. Its C API (`include/eider_idevice.h`) is `eider_idevice_check`, `eider_idevice_install` and `eider_idevice_uninstall`. Each call opens its own tunnel and runs on a thread with a 16 MB stack: on a GCD worker thread (512 KB) the first check overflowed the stack guard. Every step has an upper bound, because idevice's installation_proxy waits on a read and the tunnel's TCP stack only gives up on unacknowledged writes, so a phone that sleeps mid-install would otherwise block the call for good. The TCP connect is bounded by the caller's timeout (then "unreachable"), pairing, tunnel and RSD by the same amount again (then "timed out"), the upload by 60 s plus 1 s per 256 KiB, the install by 300 s plus 1 s per MiB, and the uninstall by 120 s. Errors are classified by the step that failed: only a failed TCP connect is "unreachable", and only a pair-verify failure or an explicit rejection is "pairing rejected". tracing is compiled out (`max_level_off`), because idevice debug-logs the whole RP pairing dictionary, private key included, when it parses one.
- `Scripts/build-idevice.sh` builds it for iOS, the iOS simulator and the Mac and makes `IDeviceFFI.xcframework`. The zip is the `idevice-c8fff6d-2` pre-release asset (build 2; `idevice-c8fff6d` was the first build, before the review fixes), with idevice's LICENSE beside it and inside it, and Package.swift names it by URL and checksum. `eider_idevice_version()` names the Eider commit it was built from. Stripped static libraries, 2026-11-28: ios-arm64 2,121,232 bytes, ios-arm64-simulator 2,109,056, macos-arm64 2,119,472; the zip is 2,766,233 bytes.
- `EiderPairing` (Swift, macOS and iOS): `RemotePairingFile`, `PairingInstaller` (an actor with `check()`, `verify()` (the same check, throwing the typed error), `install(ipa:bundleID:progress:)` and `uninstall(bundleID:)`, host `10.7.0.1` and port 49152 by default; check() runs on its own queue, so it never waits behind an install), `PairingReachability`, `PairingInstallProgress` and `PairingInstallError`, whose messages are written for the user.

### What the user needs

- **An RP pairing file** for this iPhone, made on a computer the iPhone has paired with, and imported into Eider ("Import Pairing File" in the setup, or a copy into Eider's `Documents/Pairing` folder, for example with `devicectl`; Eider moves it into the Keychain and deletes the copy). The format is idevice's: a property list with `public_key` and `private_key` (32-byte Ed25519 keys), `identifier`, and optionally `alt_irk`. Eider checks the keys belong together.
  - A **lockdown** pairing file (idevicepair, Jitterbug, a Mac's lockdown records: `HostID`, certificates) is refused by name; Feather #733/#739 and StikDebug #446/#471 trace their pairing errors to exactly that mix-up.
  - A **pymobiledevice3** record (`~/.pymobiledevice3/remote_<udid>.plist`) has the keys but no identifier: pymobiledevice3 derives it from the pairing computer's hostname (uppercase UUIDv3 in the DNS namespace). The phone cannot know that hostname, so Eider refuses the record and says how to convert it: `Scripts/rppairing-from-pymobiledevice3.sh <record> <out> [hostname]` on that computer.
- **LocalDevVPN** from the App Store (id 6755608044), switched on while installing. The setup's "Turn On LocalDevVPN" button opens it, and it switches the VPN on and returns to Eider. With it off, `check()` reports "unreachable" (the setup shows "VPN Off") and the install error says to turn it on.
- The app must be signed for the device (as for the manifest-server mode); pairing mode only replaces the delivery.

Pairing material grants full access to the device: the app keeps the file in the Keychain (this device only), never logs it, and the library's messages never contain key bytes. On the Mac the test copy lives in `~/.cache/eider-dev/pairing/` (700, files 600), never in the repository.

### Measured

On 2026-11-28, from the Mac over Wi-Fi to an iPhone 17 Pro (iOS 27.3) at `192.168.1.50:49152`, with an RP pairing file converted from the pymobiledevice3 record made on 2026-11-22 (so the conversion is proved), `PairingDeviceTests` through the published build 2 xcframework:

```
check: ready in 0.60 s
check with an unknown pairing file: refused("the iPhone did not accept this pairing file (pair-verify failed)")
install: 1.09 s, 16 progress events, first connecting, last upload uploading(sent: 21806, total: 21806)
devicectl after install: installed=true
uninstall: 0.68 s
devicectl after uninstall: installed=false
```

Build 1 gave the same result (check 0.32 s, install 1.26 s, uninstall 0.70 s). One run in between got `unreachable("no answer from 192.168.1.50:49152 within 5000 ms")` while the phone was idle. A ping woke it, and the next run passed. Over Wi-Fi from another computer, a dozing phone can look unreachable; through LocalDevVPN on the phone itself the app is awake, so this should not apply, but that is not measured.

Not yet run: the same flow from the app on the iPhone through LocalDevVPN (10.7.0.1), a large IPA (upload speed through the VPN is unmeasured), and a timeout on the device itself (the bounds are tested offline against a loopback socket that accepts and stays silent).

## Setup file

After a Mac has installed Eider and other apps on a freshly erased iPhone, it copies `EiderSetup.json` into Eider's Documents (top level), so that Eider already has the sources and the certificate, and Updates follows the apps the Mac installed. Eider looks for the file at launch and every time it becomes active, imports it, deletes it, writes `EiderSetup.result.json` in the same place for the Mac to read back, and shows an alert saying what arrived. An Eider that is already in front does not look again until it is relaunched or comes back to the front.

```json
{
  "format": "eider-setup",
  "version": 1,
  "sources": ["https://example.com/source.json"],
  "certificates": [
    { "p12": "<base64 of the .p12>", "password": "<p12 password>", "provision": "<base64 of the .mobileprovision>", "default": true }
  ],
  "pairingFile": "<base64 of an RP pairing file>",
  "origins": [
    { "bundleIdentifier": "com.example.app", "name": "Example", "sourceURL": "https://example.com/source.json", "version": "1.2.3" }
  ]
}
```

Every section is optional and unknown keys are ignored. A `format` other than `eider-setup` or a `version` other than 1 imports nothing. Importing the same file twice leaves the same state.

- **sources** are added as the Sources tab adds them: https only, fetched and parsed. One already added is `present`, without a fetch.
- **certificates** go into the same store as the Certificates tab's: the signer opens the .p12 with the password and checks it against the profile, and the password goes into the Keychain. An entry with the same certificate name, certificate expiry and profile UUID as a stored one is `present` and not stored again (the .p12's bytes differ at every export). `default: true` makes it the default.
- **pairingFile** is validated and stored as the pairing setup screen does it. It does not change the install method, which stays what Settings says.
- **origins** describe apps Eider did not install. Each becomes a record like the ones Eider keeps for its own installs, listed in Library, with no certificate and no build number. A record with the same bundle id is updated, not added again; if its source and listed name agree with the file, the listed id it knows is kept (see "Provenance and update matching" in docs/ARCHITECTURE.md). An origin naming Eider's own bundle id is `present` and records nothing: Eider follows itself through its own source.

For Updates to follow an origin, `version` is the installed `CFBundleShortVersionString` (a source's newer version is offered, an equal one is not), `bundleIdentifier` is the installed id and `name` the name the source lists the app under. `sourceURL` should be that of a source in the list, written the same way; while it is not, or does not list the app under that id and name (or another release of that name), the usual fallback applies (any source listing a single name under the bundle id). An app installed under an id its source does not list is not matched.

```json
{
  "format": "eider-setup-result",
  "version": 1,
  "importedAt": "2026-12-25T10:00:00Z",
  "ok": true,
  "error": null,
  "sources":      { "added": ["url"], "present": ["url"], "failed": [ { "item": "url", "reason": "text" } ] },
  "certificates": { "added": ["certificate name"], "present": ["certificate name"], "failed": [ { "item": "index 0", "reason": "text" } ] },
  "pairing":      "imported | present | absent | failed: reason",
  "origins":      { "added": ["bundle id"], "present": ["bundle id"], "failed": [ { "item": "bundle id", "reason": "text" } ] }
}
```

`ok` is true only when nothing failed. `error` is set when the whole file was refused. An entry that cannot be read is named by its position (`index 0`), and a section that is not a list by its name. The result of an earlier import is removed as soon as a new file is taken, so a result that is there belongs to the last file.

**Security.** The file holds a private key, its password and possibly a pairing file, so:

- It is read into memory and deleted before anything is done with it, whether or not the import then succeeds. While it is in Documents it is visible in the Files app and can be in a backup.
- A file over 4 MB or a symbolic link is deleted and refused.
- Nothing from it is logged, and the result holds no secret.
- Whoever can write into Eider's Documents (a paired computer, or the person through the Files app) can add sources, a certificate and a pairing file without being asked. Eider takes it as the owner's own doing. An `eider://` link does not reach this path, and a file opened into Eider from another app lands in `Documents/Inbox`, which is not looked at.

The Mac should copy the file while Eider is not running, or under another name followed by a rename, so that Eider cannot take a half-written one; then launch Eider. The setup file is in releases since 0.2.3. It has run only in the automated tests (`swift test --filter SetupImportTests`), not on a real iPhone or iPad.

## Updating Eider itself

Eider for iOS updates through its own source, the way Feather offers its own repository.

- **The source.** `https://ayush5harma.github.io/eider/apps.json`, an AltStore source that lists only Eider for iOS (bundle id `io.github.ayush5harma.EideriOS`, name "Eider"). Each version's download is an unsigned IPA on the project's GitHub releases, `Eider-iOS-<version>.ipa`. The address, id and name are constants in `SelfUpdate` (EiderCore).
- **Never added silently.** Eider ships with no sources, so three places offer it and the person taps: the "Get Eider Updates" card at the top of Sources (Add Source, or Not Now, which is remembered in UserDefaults so the card does not return), the row under Version in Settings > About ("Add Eider's Source", then "Up to Date" or "Update to <version>"), and the Updates empty state.
- **How the check works.** The running app is one more installed app for the update check only: an in-memory record with the running bundle id, `Bundle.main`'s version and build, and an origin naming Eider's source and entry. It is not stored in the library and not shown in Library, and a library record under the running id gives way to it. The origin is what lets the entry match when the person signed Eider under a bundle id of their own. UpdateChecker falls back to any source listing the same bundle id when the origin's source is absent; for Eider itself that offer is dropped unless it comes from Eider's own source, so another source cannot replace the app. With the source not added there is no offer.
- **Installing.** Updates shows "Eider" with `<current> → <new>` and a caption: with a manifest server, to go to the Home Screen after the download; with pairing, that Eider closes while the new version installs. Update, and Update All, sign the unsigned IPA with the person's own certificate under the running bundle id (the Install sheet is opened with `replacing:` set, as for any update). Update All runs Eider's own update last. With a manifest server iOS installs it only after the person leaves the app (below), and the Install sheet says so. `didInstall` does not record an install under the running id.
- **Debug builds.** `EIDER_SELF_SOURCE` stands a loopback fixture in for the official address, since that address does not exist until the source is published. Release builds ignore it. See the ScreenshotDriver header.
- **What iOS does, measured on 2026-12-29** (Eider over itself, on mobile data through loopback, a build made from source and imported as an IPA; the download from the published source has not been run on a device). Eider is the server of the IPA that replaces it:
  - iOS asks to terminate the app when it installs the placeholder, before the download; the running Eider was not killed and served the whole IPA.
  - The install then waits: `phase = Pending Install` for as long as Eider stayed in front (over a minute). About 1 s after Home was pressed, installd replaced it (`Made container live for io.github.ayush5harma.EideriOS`), and the data container, with its sources and certificates, stayed.
- **The signing is done by the Eider being replaced.** Up to 0.2.2 it could not sign Eider's own IPA: OpenSSL's xcframework ships its binary read-only (0555), zsign maps executables read-write, and the Sign step failed with `Can't parse BundleExecute file! .../OpenSSL.framework/OpenSSL`. EiderSign now makes the bundle writable first, and `Scripts/build-ios-ipa.sh` ships the file writable so that those older builds can sign the next release. They still need a Wi-Fi or other private address to serve it from, with Local Network on.

## Testing

- **Mac:** `swift build`, then `swift test --filter EiderSign` and `swift test --filter EiderInstall`. Run zsign's output through `codesign -dvvv` and `codesign --verify` as a structural check. `RealAppSigningTests` signs a real app for a device proof and skips unless its environment is set ("App groups" above).
- **Xcode project:** after adding or removing files under `Apps/EiderMobile`, regenerate it from a checkout folder named `eider` (XcodeGen names the package group after it, and every id derived from it changes otherwise): `nix run nixpkgs#xcodegen -- generate --spec Apps/EiderMobile/project.yml`. From a worktree, run it through a symlink named `eider` to the worktree.
- **iOS libraries:** `xcodebuild -scheme EiderInstall -destination 'generic/platform=iOS' build`. The same works for EiderCore, EiderSign and EiderPairing.
- **Pairing mode:** `swift test --filter EiderPairing` runs the pairing-file and offline installer tests. `EIDER_PAIRING_FILE=<rp file> EIDER_PAIRING_HOST=<phone Wi-Fi IP> EIDER_PAIRING_UDID=<udid> swift test --filter PairingDeviceTests` also installs and uninstalls `/tmp/eider-probe/probe.ipa` (`EIDER_PAIRING_IPA`, `EIDER_PAIRING_BUNDLE_ID` to change it) and cross-checks with `xcrun devicectl device info apps`. A new idevice pin means `Scripts/build-idevice.sh`, a new `idevice-<short commit>` pre-release and the url and checksum in Package.swift.
- **Device:** an iPhone 17 Pro, iOS 27.3, Developer Mode on.
  - Signing on the Mac uses a development certificate and a wildcard development profile that includes this device.
  - Never commit a certificate, profile, p12 or password. Keep test copies outside the repository.
- **Test apps:** open-source apps from their own releases only, never cracked or paid apps.

## Rules

- **Licences:** no code from Feather, PlayCover or PlayTools (GPL/AGPL); Feather may be read for approach only. zsign (MIT) is vendored with its LICENSE and a note of the upstream commit. idevice (MIT) ships only as the IDeviceFFI binary, with its LICENSE in the xcframework and beside the release asset; no Feather or StikDebug code is used for pairing mode.
- **Style:** no emojis in code, comments or docs. Comments say why and what was measured.
