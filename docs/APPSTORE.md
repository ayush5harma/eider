# App Store downloads

The owner's request (2026-11-30): "add section in eider to download ios apps from appstore refer https://github.com/majd/ipatool". Decided the same day: a native Swift port of ipatool's protocol; App Store IPAs are kept as downloaded and never decrypted or re-signed; and, later that day, the section lives in the Mac app, not Eider for iOS.

The client is the `EiderAppStore` SwiftPM target: `AppStoreClient` behind the `AppStoreService` protocol (`Sources/EiderAppStore/AppStoreService.swift`). It is Foundation code with ZIPFoundation, built for macOS and iOS; the Mac is the target. `Sources/EiderAppStore/UPSTREAM.md` maps it to ipatool's files.

## The state of things (2026-11-30)

Since November 2026 Apple answers App Store sign-in only when the request carries a FairPlay "SAP" action signature over its body and anisette/AMD headers, and answers downloads only with an AMD proof (ipatool issue #642, fixed in ipatool 2.8.0 on 2026-11-08). ipatool makes them by running AppleMediaServices, ADI and FairPlay from a macOS 27 restore image under the Unicorn CPU emulator. Eider does not port that: it would mean shipping and running Apple's binaries.

So Eider for Mac splits the work:

- **Browsing is native.** `AppStoreClient` searches and looks apps up over plain HTTPS. No account, no proof, nothing to install.
- **Signing in and downloading drive ipatool** (`Sources/EiderAppStore/IPATool.swift`, `IPATool+Driver.swift`), the copy the user installed with `brew install majd/repo/ipatool`. Eider ships no ipatool and no Apple code.

`AppStoreClient`'s own sign-in, licence, version and download flows are kept, and still throw `AppStoreError.deviceProofRequired` when Apple asks for a proof; the app and CLI do not call them.

## Why ipatool

Before choosing, we tested whether this Mac's own frameworks would make the proofs for Eider (macOS 27.3, 2026-11-30, from an ordinary unentitled process):

- **The SAP signature: yes.** AppleMediaServices' `AMSMescalFairPlay` completed Apple's setup handshake (the `sign-sap-setup-cert` certificate, one exchange with `sign-sap-setup`) and signed data, giving a 501-byte `X-Apple-ActionSignature`.
- **The AMD proof: no.** `AMSAnisette` (type 2) gets it from the `adid` daemon, which refuses a caller without Apple's private ADI entitlement (it logs "CNE! Client Process Path"; AMS reports error -45070). AuthKit's anisette service (`com.apple.ak.anisette.xpc`) likewise drops the connection. Only Apple-signed apps carry those entitlements, and Eider does not work around the check.

Sign-in and download need both proofs, so the native route stops at the AMD proof. ipatool is the owner's chosen way past it.

## How Eider drives ipatool

- `IPATool.locate()` looks on PATH, then in the Homebrew, MacPorts and Nix directories, because a GUI app gets launchd's short PATH.
- `account`, `logout` and `download` run `--non-interactive --format json`; the last JSON line with `success` is the result.
- **Sign-in** runs ipatool interactive with its stdin on a pseudo-terminal, echo off. ipatool reads the password with `term.MakeRaw`, which fails on a pipe. Eider answers each prompt only once it has appeared (ipatool reads each with a fresh `bufio.Reader`, which would swallow an answer sent early). The email and password never go on ipatool's command line, where `ps` could show them, and Eider zeroes the bytes after writing them. When Apple sends a code, the sign-in pauses at `.needsCode` until the code is typed. The first sign-in on a Mac can take minutes while ipatool prepares its components.
- **Download** passes an explicit `.ipa` path, so the `.tmp` ipatool downloads into is known; its size against the app's size from the lookup is the progress. `--purchase`, which gets a free app's licence and adds it to the account's purchases, is passed only when the person asks. Paid apps are never bought.
- ipatool's messages become `AppStoreError`; `AppStoreError.code` and `.message` give the CLI and the app one wording.

## The CLI

```
eider appstore search signal --country US
eider appstore info org.whispersystems.signal
eider appstore login            # asks for the email, password (no echo) and any code
eider appstore account
eider appstore download org.whispersystems.signal --output ~/Downloads [--get] [--version <id>]
eider appstore logout
```

`login` has no `--password` option, since a password on a command line is visible to every local process and kept in shell history. It reads the password with `readpassphrase` from the terminal and refuses to run without one. `download --get` is refused for a paid app.

## How each flow works

| Flow | Request | Notes |
|---|---|---|
| Machine id | none | `AppStoreDeviceGUID.stable()`: en0's hardware MAC address from IOKit as 12 uppercase hex digits, the format ipatool sends; a random one saved in UserDefaults (`EiderAppStoreGUID`) when IOKit has none. It must not change for the life of the account. |
| URL bag | `GET https://init.itunes.apple.com/bag.xml?ix=6&guid=<GUID>`, User-Agent `Configurator/2.21 ...` | Plain HTTP. Gives the sign-in endpoint and the redownload and updateProduct endpoints. |
| Sign-in | `POST https://auth.itunes.apple.com/auth/v1/native`, `application/x-apple-plist` body `appleId`, `password`, `attempt`, `guid`, `rmp`, `why` | Apple may answer `-5000` to a right password on the first try, so a second try follows. A pod redirect (3xx) is followed with the same body, to Apple's hosts only. |
| Two-factor | the same request again | A right password on a two-factor account gets `customerMessage = MZFinance.BadLogin.Configurator_message`, and Apple sends a code to the trusted devices: `twoFactorCodeRequired`. The next call appends the six digits to the password. |
| Account | from the sign-in answer | `passwordToken`, `dsPersonId` (or X-Dsid, or the `mz_at0-<DSID>` cookie), `pod` header, `X-Set-Apple-Store-Front`. The country comes from the bag served for that storefront (`currentStorefrontCountryCodeISO2A`). |
| Search, lookup | `GET https://itunes.apple.com/search` and `/lookup`, `entity=software,iPadSoftware` | The public iTunes Search API; no account. |
| Free licence | `POST https://p<pod>-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct` | Headers X-Token, X-Dsid, iCloud-DSID, X-Apple-Store-Front, the session's cookies. App Store pricing `STDQ`, then Apple Arcade `GAME` when Apple says "temporarily unavailable". Paid apps are refused before any request: buy them in the App Store. |
| Versions | `POST https://p<pod>-buy.itunes.apple.com/.../volumeStoreDownloadProduct?guid=<GUID>` | The answer's `softwareVersionExternalIdentifiers`, newest first. |
| Version details | the same request pinned with `externalVersionId`, then range requests on the IPA URL | Reads `Payload/<App>.app/Info.plist` out of the remote IPA without downloading it, as ipatool does: the answer's own metadata can be stale. |
| Download | the same request, then `GET` the IPA URL | Pinned versions with an empty or "No Longer Available" answer fall back to redownload, then updateProduct. |

Apple's failures map to `AppStoreError` as ipatool reads them:

- Everywhere: an `X-Apple-AMD-Action` header or an `AMD-Action...` message is `deviceProofRequired`.
- Licence: `2034`, `2042`, `1008` and "Your password has changed." are `signInExpired`; `5002`, or an HTTP 500 that carries no failure code, means the account already has the licence; `2059` moves to Arcade pricing.
- Versions, details and download: `2034`, `2042`, `1008`, `5002` and a "Sign In to the iTunes Store" message with no items are `signInExpired`; `9610`, or "Redownload Unavailable with This Apple Account", is `licenseRequired` for a free app and `paidAppNotOwned` for a paid one.

## The download

1. The IPA streams to `<bundle id>_<app id>_<external version id>.ipa.part` in the chosen folder, through a URLSession data delegate, so a multi-GB file never sits in memory. Run again after an interruption and it resumes with a Range request. A version's package is the same bytes for every account (the licence is the sinf added next), so resuming by version id is safe; when Apple's answer names no version id the partial file is not resumed.
2. The package is checked: its main Info.plist must not declare a platform other than iPhoneOS.
3. It is patched in place with ZIPFoundation, which appends entries and rewrites only the central directory:
   - `iTunesMetadata.plist` at the root: the answer's metadata plus `apple-id` and `userName`.
   - The account's sinf: at each `SinfPaths` entry of `Payload/<App>.app/SC_Info/Manifest.plist`, else at `Payload/<App>.app/SC_Info/<CFBundleExecutable>.sinf`.
4. It is renamed `<bundle id>_<app id>_<display version>.ipa`.

The app binaries are not touched.

## Why the IPA stays encrypted

App Store binaries are FairPlay-encrypted, and the sinf is the licence that lets one Apple Account's devices run them. Eider keeps the package exactly as the App Store would install it and never decrypts it or re-signs it: re-signing breaks the App Store signature the licence is checked against, and decrypting is not something Eider does. Such an IPA runs only on a device signed in to the same Apple Account.

## These IPAs do not run on the Mac

Measured 2026-12-01 on macOS 27.3 with a real download (Slack 26.11.30, a free app, on the owner's account and at their word):

- The download works end to end: sign-in through ipatool, Get, a 308 MB IPA that passes `unzip -t`, with `iTunesMetadata.plist`, `SC_Info/Slack.sinf` and `cryptid 1` on the main binary.
- Apple's own installer takes it. `/System/Library/CoreServices/Applications/iOS App Installer.app` (`com.apple.IPAInstaller`, the registered owner of the `.ipa` type) installed it in about five seconds: appinstalld logged "Install successful" and `/Applications/Slack.app` appeared as a root-owned wrapper (`Wrapper/Slack.app`, `WrappedBundle`, `iTunesMetadata.plist`).
- It does not open. LaunchServices reports `RBSRequestErrorDomain Code=5 "Launch failed."` over `NSPOSIXErrorDomain Code=153`, and launchd logs `exited with exit reason (namespace: 9 code: 0xb) - OS_REASON_EXEC`. In xnu's `bsd/sys/reason.h` code 11 of that namespace is `EXEC_EXIT_REASON_DECRYPT`: the kernel could not decrypt the FairPlay-protected binary. The licence in the package was issued to the device identity ipatool presents, not to this Mac.
- Eider's own Mac installer refuses the same file, as designed: "Slack is still FairPlay-encrypted (an App Store copy) ... Eider cannot remove FairPlay. (install.encrypted)".

So Eider keeps the IPA as downloaded and installs nothing from the App Store on the Mac. The hand-off to Apple's installer that PR #70 added was taken out again: it leaves an app in `/Applications` that cannot open and needs an administrator to delete. Making such an IPA run would mean removing Apple's copy protection, which Eider does not do (README, "Encrypted IPAs (App Store downloads) are refused").

One app was tested. The cause is the licence, not the app, so the same is expected of any other; that was not measured.

## What Eider stores

- Nothing about the account. ipatool keeps its session in the macOS Keychain and its state in its own folder; `eider appstore logout` (ipatool `auth revoke`) removes the session.
- Never the password. It passes from Eider's field or the terminal to ipatool's pseudo-terminal and is not logged, saved or put in an error message. A two-factor code is used once.
- Downloads go where the person says: the folder given to the CLI, or the Mac app's downloads folder.

## Limits found

- Sign-in and downloads need ipatool. Version history is not shown yet: listing versions needs a signed-in account.
- A country-mismatch answer to a licence request is retried with Apple's storefront, but the contract has no way to hand the corrected storefront back, so it is corrected again on the next call.
- New App Store terms cannot be accepted here: accept them in the App Store app.
- An unpinned download that Apple answers empty is reported as unavailable; ipatool would look the current version up in the catalog and try redownload.
- Not ported: ent/download (needs a FairPlay kbsync), delisted-app recovery, artwork, parallel range downloads, MD5 checks, background URLSession transfers.

## Testing

- `swift test --filter EiderAppStore`: canned answers for every flow, the patch on synthetic IPAs, and the real URLSession transport through a URLProtocol stub (redirects not followed, resume, restart, a 416 at the end, a short body, bounded range reads).
- `EIDER_APPSTORE_LIVE=1 swift test --filter LiveSearchTests` queries the public search API only; it never signs in.

- Measured 2026-11-30 on the personal Mac: the XCTest runner timed out on every connection while curl and the `swift` interpreter connected. Later that day a fresh `swift build` of the `eider` CLI reached the App Store (search and info worked), so the block does not cover every new binary. The live search was run through the interpreter with the module's sources and found Signal (US search; IN lookup gave id 874139669, 252 MB). The bag that day listed `https://auth.itunes.apple.com/auth/v1/native` and SAP version 200; the storefront bag mapped 143467-2,29 to IN and 143441-1,29 to US.
- `swift test --filter EiderAppStoreTests.IPAToolDriverTests`: 12 tests against a stand-in ipatool script, including that credentials reach it through the terminal and never in argv.
- Checked against the real ipatool 2.8.1: it reaches its password prompt on Eider's pseudo-terminal, so raw mode works (stopped there; nothing sent to Apple). The CLI's `download` was run end to end against a stand-in ipatool with live lookups.
- Not yet run against Apple: a real sign-in and download. Only the owner signs in, with their own account.

## The Mac app's App Store section

`AppStoreModel` (EiderKit) holds the state and `AppStoreView` / `AppStoreDetailView` (EiderApp) draw it. Search and the product page use `AppStoreClient` and need no account. Sign-in and Get go through an injected `AppStoreDownloading` (the ipatool driver); with no ipatool installed the section says so and shows `IPATool.installHint` and never installs anything. The password is passed to `beginSignIn` as an argument and cleared from the sheet at once; a free app's Get asks first, then passes `acquireLicense: true`; a paid app's Get is disabled and points to the App Store. A finished download is shown with "Show in Finder" and a line saying it does not open on this Mac ("These IPAs do not run on the Mac"); `AppStoreModel.onDownloaded` is left unset. `Scripts/app-smoke.sh` draws the section in each state with stand-ins (`SnapshotAppStore.swift`), so no network or account is involved.
