# App Store downloads

The owner's request (2026-11-30): "add section in eider to download ios apps from appstore refer https://github.com/majd/ipatool". Decided the same day: a native Swift port of ipatool's protocol; App Store IPAs are kept as downloaded and never decrypted or re-signed; and, later that day, the section lives in the Mac app, not Eider for iOS.

The client is the `EiderAppStore` SwiftPM target: `AppStoreClient` behind the `AppStoreService` protocol (`Sources/EiderAppStore/AppStoreService.swift`). It is Foundation code with ZIPFoundation, built for macOS and iOS; the Mac is the target. `Sources/EiderAppStore/UPSTREAM.md` maps it to ipatool's files.

## The state of things (2026-11-30)

**Only search and lookup work today.** Since November 2026 Apple's App Store answers sign-in only when the request carries a FairPlay "SAP" action signature over its body and anisette/AMD headers, and answers download requests only with an AMD proof (ipatool issue #642, fixed in ipatool 2.8.0 on 2026-11-08). Nothing outside Apple's own binaries makes those: ipatool downloads AppleMediaServices, ADI and FairPlay from a macOS 27 restore image and runs them under the Unicorn CPU emulator. That is not a protocol and is not ported.

So `AppStoreClient` implements every flow as plain HTTP, and when Apple asks for a proof it throws `AppStoreError.deviceProofRequired` instead of retrying or guessing. Sign-in, licences, versions and downloads will end there until something supplies the proof. The seam for it is `AppStoreDeviceProof` (one method: headers for a request); Eider ships no implementation.

A possible route on the Mac, not built or tried here: a contributor in #642 reported getting the AMD headers on macOS 26.5 from AppleMediaServices' `AMSAnisette` (`_headersForRequest:account:type:` with type 2). The SAP signature has no such route that we know of.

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

TODO (owner): how the Mac app installs these IPAs is still being decided. The Mac install path refuses encrypted IPAs today (README, "Encrypted IPAs (App Store downloads) are refused").

## What Eider stores

- The `AppStoreAccount` value, as one Keychain item kept by the Mac app: email, name, DSID, storefront, country and `session`. The session is JSON holding the password token, pod, the GUID used at sign-in and Apple's cookies.
- Never the password. A two-factor code is used once.
- The client never logs. Error messages carry no token, cookie or password.

## Limits found

- Sign-in, licences, versions and downloads need the device proof above.
- A country-mismatch answer to a licence request is retried with Apple's storefront, but the contract has no way to hand the corrected storefront back, so it is corrected again on the next call.
- New App Store terms cannot be accepted here: accept them in the App Store app.
- An unpinned download that Apple answers empty is reported as unavailable; ipatool would look the current version up in the catalog and try redownload.
- Not ported: ent/download (needs a FairPlay kbsync), delisted-app recovery, artwork, parallel range downloads, MD5 checks, background URLSession transfers.

## Testing

- `swift test --filter EiderAppStore`: canned answers for every flow, the patch on synthetic IPAs, and the real URLSession transport through a URLProtocol stub (redirects not followed, resume, restart, a 416 at the end, a short body, bounded range reads).
- `EIDER_APPSTORE_LIVE=1 swift test --filter LiveSearchTests` queries the public search API only; it never signs in.
- Measured 2026-11-30 on the personal Mac: the XCTest runner and any newly compiled unsigned binary time out on every connection, while curl and the `swift` interpreter connect. The live search was run through the interpreter with the module's sources and found Signal (US search; IN lookup gave id 874139669, 252 MB). The bag that day listed `https://auth.itunes.apple.com/auth/v1/native` and SAP version 200; the storefront bag mapped 143467-2,29 to IN and 143441-1,29 to US.
- Not run against Apple: sign-in, licence, versions, version details and download. Only the owner signs in, with his own account.

## The Mac app's App Store section

`AppStoreModel` (EiderKit) holds the state and `AppStoreView` / `AppStoreDetailView` (EiderApp) draw it. Search and the product page use `AppStoreClient` and need no account. Sign-in and Get go through an injected `AppStoreDownloading` (the ipatool driver); with no ipatool installed the section says so and shows `IPATool.installHint` and never installs anything. The password is passed to `beginSignIn` as an argument and cleared from the sheet at once; a free app's Get asks first, then passes `acquireLicense: true`; a paid app's Get is disabled and points to the App Store. A finished download is shown with "Show in Finder" and handed to `AppModel.installAppStoreDownload`, which is a deliberate no-op until the install path is decided. `Scripts/app-smoke.sh` draws the section in each state with stand-ins (`SnapshotAppStore.swift`), so no network or account is involved.
