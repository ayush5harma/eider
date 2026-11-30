import Foundation

/// Which Store request a device proof is asked for.
public enum AppStoreProofPurpose: Sendable, Equatable {
    /// The authenticate request (first try, pod redirects and the retry with a code).
    case signIn
    /// buyProduct, for a free app's licence.
    case purchase
    /// volumeStoreDownloadProduct, redownload and updateProduct (versions, metadata, download).
    case download
}

/// Supplies the headers Apple's Store has demanded since November 2026 and that
/// plain HTTP cannot make: on sign-in an `X-Apple-ActionSignature` (FairPlay SAP,
/// version 200, over the request body) and anisette or AMD headers (`X-Apple-AMD`,
/// `X-Apple-AMD-M`), and an AMD proof on download requests (ipatool #642, PR #643).
///
/// ipatool makes these by running Apple's own AppleMediaServices, ADI and
/// FairPlay code from a macOS 27 restore image under the Unicorn CPU emulator
/// (internal/sap, internal/storeauth, internal/store/emulator). That is not a
/// protocol and is not ported; Eider ships no implementation of this protocol.
/// Without one, `AppStoreClient` sends the requests as plain HTTP and reports
/// Apple's demand for a proof as `AppStoreError.deviceProofRequired`.
public protocol AppStoreDeviceProof: Sendable {
    /// Headers to add to `request`, which is complete (URL, headers, body) when asked.
    func headers(for request: AppStoreHTTPRequest, purpose: AppStoreProofPurpose, guid: String) async throws
        -> [String: String]
}
