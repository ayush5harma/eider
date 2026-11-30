# ipatool, ported

- Upstream: https://github.com/majd/ipatool (MIT, Copyright (c) 2021 Majd Alfhaily;
  the licence is in `LICENSE` beside this file and applies to the ported parts)
- Commit: `3b02b4c55576562f2a55284cda9db9a4411d3067` (v2.8.1 and later, read on 2026-11-30)
- Ported on 2026-11-30 for the Mac app's App Store downloads (docs/APPSTORE.md).

This is a Swift rewrite of ipatool's plain-HTTP App Store protocol, not a copy
of its Go code. Request bodies, headers, endpoints, Apple's failure codes and
the order answers are read in follow upstream; the Swift structure is Eider's.

## File map

| Eider (Sources/EiderAppStore) | ipatool (pkg/appstore unless noted) |
|---|---|
| `StoreProtocol.swift` | `constants.go`; user agent from `storeAuthenticationUserAgent`; bag keys from `appstore_bag.go` |
| `AppStoreClient.swift` (search, lookup, bag, storefronts) | `appstore_search.go`, `appstore_lookup.go`, `platform.go` (entities), `appstore_bag.go`, `storefront.go` |
| `AppStoreClient+SignIn.swift` | `appstore_login.go` (`legacyLogin`, `login`, `parseLoginResponse`, `loginRequest`, retry and redirect handling), `appstore_login_storefront.go`, `account_storefront.go` (`loginStorefront`) |
| `AppStoreClient+Commerce.swift` | `appstore_purchase.go`, `account_storefront.go` (`purchaseStorefrontCorrection`), `appstore_download_product.go` (`downloadProductRequest`, `normalizeDownloadFailure`, `validateDownloadResponse`, redownload and update fallbacks), `appstore_list_versions.go`, `appstore_get_version_metadata.go` |
| `AppStoreClient+Download.swift` | `appstore_download.go` (`Download`, `writeMetadata`, file naming) |
| `IPAPatcher.swift` | `appstore_download.go` (`applyPatches`, `validatePackagePlatform`), `appstore_replicate_sinf.go` |
| `RemoteZipReader.swift` | `appstore_partial_zip.go` (the approach; the ZIP parsing follows PKWARE's APPNOTE) |
| `StoreSession.swift` | `account.go` and the cookie jar in `pkg/http/cookiejar.go` |
| `AppStoreDeviceGUID.swift` | `pkg/util/machine` (`mac_address_darwin.go`), `machine_id.go` |
| `AppStoreTransport.swift`, `AppStoreDeviceProof.swift` | Eider's own (the seams `pkg/http` and `internal/store` fill upstream) |

## Left out, and why

- **The Store emulator** (`internal/sap`, `internal/storeauth`, `internal/store`,
  `appstore_kbsync*.go`, `appstore_amd.go`, `action_signer.go`). Since ipatool
  2.4.0 (2026-08-28) and 2.8.0 (2026-11-08) Apple's sign-in needs a FairPlay
  SAP action signature and anisette/AMD headers, and downloads need an AMD
  proof (ipatool issue #642). ipatool makes them by downloading Apple's
  AppleMediaServices, ADI and FairPlay binaries from a macOS 27 restore image
  and running them under the Unicorn CPU emulator. That is Apple's code, not a
  protocol, so it is not ported. `AppStoreDeviceProof` is where such headers
  would plug in; without one, Apple's demand surfaces as
  `AppStoreError.deviceProofRequired`.
- **ent/download** (the bag's `volumeStoreDownloadProduct` today): needs a kbsync
  from the same emulator. The pod's `volumeStoreDownloadProduct` is used first.
- **Accepting new App Store terms** (`appstore_terms.go`, `internal/store/terms`):
  runs through the emulator; Eider asks the owner to accept them in the App Store app.
- **The catalog lookup of the current version** before an unpinned redownload
  (`appstore_ios_version_lookup.go`, `appstore_platform_version_lookup.go`), so
  only pinned versions fall back to redownload and updateProduct.
- **Delisted-app recovery** (`appstore_delisted_download_test.go` paths), owned-app
  lists (`appstore_owned_apps.go`), artwork (`appstore_download_artwork.go`),
  parallel range downloads (`appstore_download_parallel.go`), and every macOS,
  tvOS, watchOS and visionOS package path.
- **`nativeLogin`'s provisioning loop** (the RP and SP machine actions): it is the
  emulator's anisette provisioning.
- **The interactive and keychain layers** (`cmd/`, `pkg/keychain`): the Mac app
  keeps the account itself.
