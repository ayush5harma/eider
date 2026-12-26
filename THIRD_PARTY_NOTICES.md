# Third-party notices

Eider is MIT licensed ([LICENSE](LICENSE)). It includes or links the software
below, each under its own licence. Versions are the ones pinned in this
repository (`Package.resolved`, `Native/IDeviceFFI/Cargo.lock`).

| Release file | Third-party code in it |
| --- | --- |
| `Eider-<version>.zip` and the command-line tarball | swift-argument-parser (in the `eider` command) |
| `Eider-iOS-<version>.ipa` | zsign, OpenSSL, swift-certificates, swift-asn1, swift-crypto with BoringSSL, ZIPFoundation, idevice and its Rust dependencies |

## Vendored source

| Project | Where | Licence | Copyright |
| --- | --- | --- | --- |
| [zsign](https://github.com/zhlynn/zsign) | `Sources/CZsign/zsign` ([notes](Sources/CZsign/UPSTREAM.md)) | MIT ([text](Sources/CZsign/LICENSE)) | 2026 zhlynn |

## Swift packages

| Project | Version | Licence |
| --- | --- | --- |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) | 1.8.2 | Apache-2.0 with Runtime Library Exception |
| [swift-certificates](https://github.com/apple/swift-certificates) | 1.21.2 | Apache-2.0 |
| [swift-asn1](https://github.com/apple/swift-asn1) | 1.7.5 | Apache-2.0 |
| [swift-crypto](https://github.com/apple/swift-crypto), which includes [BoringSSL](https://boringssl.googlesource.com/boringssl) | 5.2.0 | Apache-2.0 |
| [OpenSSL](https://www.openssl.org), packaged by [krzyzanowskim/OpenSSL](https://github.com/krzyzanowskim/OpenSSL) | 3.6.5000 (package) | Apache-2.0 |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | 0.9.21 | MIT, copyright 2017-2026 Thomas Zoechling |

The Apache License 2.0 is at
<https://www.apache.org/licenses/LICENSE-2.0>. swift-certificates, swift-asn1
and swift-crypto carry `NOTICE.txt` files in their repositories; OpenSSL and
BoringSSL are copyright their respective project authors.

## idevice

[idevice](https://github.com/jkcoxson/idevice) (commit `c8fff6d`) is built into
the `IDeviceFFI` binary that the iOS app links. It is under the MIT licence:

> Copyright 2026 Jackson Coxson

The MIT licence terms of idevice, zsign and ZIPFoundation are the same text as
in Eider's [LICENSE](LICENSE), under their own copyright lines.

## Rust crates in IDeviceFFI

The crates compiled into the iOS build of `IDeviceFFI`, not counting build-time
macros. Each crate's licence text and copyright notice are in its published
source on <https://crates.io>.

| Crate | Version | Licence |
| --- | --- | --- |
| adler2 | 2.0.1 | 0BSD OR MIT OR Apache-2.0 |
| aead | 0.5.2 | MIT OR Apache-2.0 |
| aes | 0.8.4 | MIT OR Apache-2.0 |
| async-compression | 0.4.54 | MIT OR Apache-2.0 |
| async-stream | 0.3.6 | MIT |
| async_zip | 0.0.18 | MIT |
| base64 | 0.21.7 | MIT OR Apache-2.0 |
| base64 | 0.22.1 | MIT OR Apache-2.0 |
| base64 | 0.23.1 | MIT OR Apache-2.0 |
| base64ct | 1.8.3 | Apache-2.0 OR MIT |
| block-buffer | 0.10.4 | MIT OR Apache-2.0 |
| block-padding | 0.3.3 | MIT OR Apache-2.0 |
| bytes | 1.12.2 | MIT |
| cbc | 0.1.2 | MIT OR Apache-2.0 |
| cfg-if | 1.0.5 | MIT OR Apache-2.0 |
| chacha20 | 0.10.2 | MIT OR Apache-2.0 |
| chacha20 | 0.9.1 | Apache-2.0 OR MIT |
| chacha20poly1305 | 0.10.1 | Apache-2.0 OR MIT |
| chrono | 0.4.45 | MIT OR Apache-2.0 |
| cipher | 0.4.4 | MIT OR Apache-2.0 |
| compression-codecs | 0.4.49 | MIT OR Apache-2.0 |
| compression-core | 0.4.34 | MIT OR Apache-2.0 |
| const-oid | 0.9.6 | Apache-2.0 OR MIT |
| cpufeatures | 0.2.17 | MIT OR Apache-2.0 |
| crc32fast | 1.5.6 | MIT OR Apache-2.0 |
| crypto-common | 0.1.7 | MIT OR Apache-2.0 |
| curve25519-dalek | 4.1.3 | BSD-3-Clause |
| der | 0.7.10 | Apache-2.0 OR MIT |
| deranged | 0.5.9 | MIT OR Apache-2.0 |
| digest | 0.10.7 | MIT OR Apache-2.0 |
| ed25519 | 2.2.3 | Apache-2.0 OR MIT |
| ed25519-dalek | 2.2.0 | BSD-3-Clause |
| equivalent | 1.0.3 | Apache-2.0 OR MIT |
| fastrand | 2.5.0 | Apache-2.0 OR MIT |
| flate2 | 1.1.11 | MIT OR Apache-2.0 |
| futures | 0.3.34 | MIT OR Apache-2.0 |
| futures-channel | 0.3.34 | MIT OR Apache-2.0 |
| futures-core | 0.3.34 | MIT OR Apache-2.0 |
| futures-executor | 0.3.34 | MIT OR Apache-2.0 |
| futures-io | 0.3.34 | MIT OR Apache-2.0 |
| futures-lite | 2.6.1 | Apache-2.0 OR MIT |
| futures-sink | 0.3.34 | MIT OR Apache-2.0 |
| futures-task | 0.3.34 | MIT OR Apache-2.0 |
| futures-util | 0.3.34 | MIT OR Apache-2.0 |
| generic-array | 0.14.7 | MIT |
| getrandom | 0.2.17 | MIT OR Apache-2.0 |
| getrandom | 0.3.4 | MIT OR Apache-2.0 |
| getrandom | 0.4.3 | MIT OR Apache-2.0 |
| hashbrown | 0.17.2 | MIT OR Apache-2.0 |
| hkdf | 0.12.4 | MIT OR Apache-2.0 |
| hmac | 0.12.1 | MIT OR Apache-2.0 |
| idevice-srp | 0.6.0 | MIT OR Apache-2.0 |
| indexmap | 2.14.2 | Apache-2.0 OR MIT |
| inout | 0.1.4 | MIT OR Apache-2.0 |
| itoa | 1.0.19 | MIT OR Apache-2.0 |
| jktcp | 0.1.8 | MIT |
| lazy_static | 1.5.1 | MIT OR Apache-2.0 |
| libc | 0.2.191 | MIT OR Apache-2.0 |
| libm | 0.2.16 | MIT |
| md-5 | 0.10.6 | MIT OR Apache-2.0 |
| memchr | 2.8.3 | Unlicense OR MIT |
| miniz_oxide | 0.9.1 | MIT OR Zlib OR Apache-2.0 |
| mio | 1.2.5 | MIT |
| num-bigint | 0.4.8 | MIT OR Apache-2.0 |
| num-bigint-dig | 0.8.6 | MIT/Apache-2.0 |
| num-conv | 0.2.2 | MIT OR Apache-2.0 |
| num-integer | 0.1.47 | MIT OR Apache-2.0 |
| num-iter | 0.1.46 | MIT OR Apache-2.0 |
| num-traits | 0.2.19 | MIT OR Apache-2.0 |
| once_cell | 1.21.4 | MIT OR Apache-2.0 |
| opaque-debug | 0.3.1 | MIT OR Apache-2.0 |
| parking | 2.2.1 | Apache-2.0 OR MIT |
| pem-rfc7468 | 0.7.0 | Apache-2.0 OR MIT |
| pin-project | 1.2.0 | Apache-2.0 OR MIT |
| pin-project-lite | 0.2.18 | Apache-2.0 OR MIT |
| pkcs1 | 0.7.5 | Apache-2.0 OR MIT |
| pkcs8 | 0.10.2 | Apache-2.0 OR MIT |
| plist | 1.10.5 | MIT |
| plist-macro | 0.1.6 | MIT |
| poly1305 | 0.8.0 | Apache-2.0 OR MIT |
| powerfmt | 0.2.1 | MIT OR Apache-2.0 |
| ppv-lite86 | 0.2.21 | MIT OR Apache-2.0 |
| quick-xml | 0.42.0 | MIT |
| rand | 0.10.4 | MIT OR Apache-2.0 |
| rand | 0.8.8 | MIT OR Apache-2.0 |
| rand | 0.9.5 | MIT OR Apache-2.0 |
| rand_chacha | 0.3.1 | MIT OR Apache-2.0 |
| rand_chacha | 0.9.0 | MIT OR Apache-2.0 |
| rand_core | 0.10.1 | MIT OR Apache-2.0 |
| rand_core | 0.6.4 | MIT OR Apache-2.0 |
| rand_core | 0.9.5 | MIT OR Apache-2.0 |
| ring | 0.17.14 | Apache-2.0 AND ISC |
| rsa | 0.9.10 | MIT OR Apache-2.0 |
| rustls | 0.23.46 | Apache-2.0 OR ISC OR MIT |
| rustls-pki-types | 1.16.0 | MIT OR Apache-2.0 |
| rustls-webpki | 0.103.17 | ISC |
| serde | 1.0.229 | MIT OR Apache-2.0 |
| serde_core | 1.0.229 | MIT OR Apache-2.0 |
| serde_json | 1.0.154 | MIT OR Apache-2.0 |
| sha1 | 0.10.7 | MIT OR Apache-2.0 |
| sha2 | 0.10.9 | MIT OR Apache-2.0 |
| signature | 2.2.0 | Apache-2.0 OR MIT |
| simd-adler32 | 0.3.10 | MIT |
| siphasher | 1.0.4 | MIT OR Apache-2.0 |
| slab | 0.4.12 | MIT |
| smallvec | 1.16.6 | MIT OR Apache-2.0 |
| socket2 | 0.6.5 | MIT OR Apache-2.0 |
| spin | 0.9.9 | MIT |
| spki | 0.7.3 | Apache-2.0 OR MIT |
| subtle | 2.6.1 | BSD-3-Clause |
| thiserror | 2.0.21 | MIT OR Apache-2.0 |
| time | 0.3.55 | MIT OR Apache-2.0 |
| time-core | 0.1.9 | MIT OR Apache-2.0 |
| tokio | 1.54.1 | MIT |
| tokio-rustls | 0.26.6 | MIT OR Apache-2.0 |
| tokio-util | 0.7.20 | MIT |
| tracing | 0.1.44 | MIT |
| tracing-core | 0.1.36 | MIT |
| typenum | 1.20.1 | MIT OR Apache-2.0 |
| universal-hash | 0.5.1 | MIT OR Apache-2.0 |
| untrusted | 0.9.0 | ISC |
| uuid | 1.29.3 | Apache-2.0 OR MIT |
| x25519-dalek | 2.0.1 | BSD-3-Clause |
| zerocopy | 0.8.66 | BSD-2-Clause OR Apache-2.0 OR MIT |
| zeroize | 1.9.2 | Apache-2.0 OR MIT |
| zlib-rs | 0.6.9 | Zlib |
| zmij | 1.0.23 | MIT |

## Fetched at run time or build time, not included

- [tdl](https://github.com/iyear/tdl) (AGPL-3.0): the Mac app and `eider`
  download the unmodified release, check its SHA-256 and run it as a separate
  program.
- [PlayTools](https://github.com/PlayCover/PlayTools) (AGPL-3.0): the old shell
  installer in `legacy/` can fetch and build it. Eider does not.
