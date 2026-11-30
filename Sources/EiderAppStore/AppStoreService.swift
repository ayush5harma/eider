import Foundation

// The contract between the App Store client (this module) and the Mac app.
// Fixed on 2026-11-30 so the client and the app's screens can be built side by
// side: add to these types if the protocol needs more, but do not rename or
// remove what is here without changing both sides. On 2026-11-30 the owner
// moved App Store downloads from Eider for iOS to the Mac app.
//
// App Store IPAs stay FairPlay-encrypted. They are kept as downloaded, with the
// account's iTunesMetadata.plist and sinf as the App Store installs them; Eider
// never decrypts or re-signs them. docs/APPSTORE.md.

/// An App Store app as Apple's search and lookup describe it.
public struct AppStoreApp: Codable, Sendable, Hashable, Identifiable {
    /// The App Store id (iTunes `trackId`, the "adam id").
    public let id: Int64
    public let bundleID: String
    public let name: String
    public let sellerName: String?
    /// The current version's display string.
    public let version: String?
    /// 0 for a free app; nil when the store did not say.
    public let price: Double?
    public let formattedPrice: String?
    public let artworkURL: URL?
    public let fileSizeBytes: Int64?
    public let minimumOSVersion: String?
    public let releaseNotes: String?
    public let summary: String?

    public init(id: Int64, bundleID: String, name: String, sellerName: String? = nil, version: String? = nil,
                price: Double? = nil, formattedPrice: String? = nil, artworkURL: URL? = nil,
                fileSizeBytes: Int64? = nil, minimumOSVersion: String? = nil, releaseNotes: String? = nil,
                summary: String? = nil) {
        self.id = id
        self.bundleID = bundleID
        self.name = name
        self.sellerName = sellerName
        self.version = version
        self.price = price
        self.formattedPrice = formattedPrice
        self.artworkURL = artworkURL
        self.fileSizeBytes = fileSizeBytes
        self.minimumOSVersion = minimumOSVersion
        self.releaseNotes = releaseNotes
        self.summary = summary
    }

    public var isFree: Bool { (price ?? 0) == 0 }
}

/// A signed-in Apple Account. The Mac app keeps the whole value in the Keychain
/// and never keeps the password.
public struct AppStoreAccount: Codable, Sendable, Equatable {
    public let email: String
    public let name: String
    /// The account's DSID.
    public let directoryServicesID: String
    /// The storefront header value, such as "143467-2,29".
    public let storeFront: String
    /// Two-letter country of the storefront ("IN"), for search and lookup.
    public let countryCode: String
    /// Whatever else the client needs on later calls (password token, cookies,
    /// pod), opaque to the Mac app.
    public let session: Data

    public init(email: String, name: String, directoryServicesID: String, storeFront: String,
                countryCode: String, session: Data) {
        self.email = email
        self.name = name
        self.directoryServicesID = directoryServicesID
        self.storeFront = storeFront
        self.countryCode = countryCode
        self.session = session
    }
}

/// One version of an app on the store. `displayVersion` and `releaseDate` are
/// nil until `versionDetails` has been asked for that version.
public struct AppStoreVersion: Codable, Sendable, Hashable, Identifiable {
    /// The external version id the store downloads by.
    public let id: String
    public let displayVersion: String?
    public let releaseDate: Date?

    public init(id: String, displayVersion: String? = nil, releaseDate: Date? = nil) {
        self.id = id
        self.displayVersion = displayVersion
        self.releaseDate = releaseDate
    }
}

/// A finished download: an IPA patched with the account's metadata and sinf,
/// ready to install unmodified.
public struct AppStoreDownload: Sendable, Equatable {
    public let ipa: URL
    public let bundleID: String
    public let displayVersion: String
    public let externalVersionID: String

    public init(ipa: URL, bundleID: String, displayVersion: String, externalVersionID: String) {
        self.ipa = ipa
        self.bundleID = bundleID
        self.displayVersion = displayVersion
        self.externalVersionID = externalVersionID
    }
}

public enum AppStoreError: Error, Equatable, Sendable {
    /// Apple sent a code to the account's trusted devices: sign in again with it.
    case twoFactorCodeRequired
    case invalidCredentials(String)
    /// The saved session is no longer accepted: sign in again.
    case signInExpired
    /// A paid app this account has not bought: buy it in the App Store first.
    case paidAppNotOwned
    /// A free app this account has no licence for yet: call `acquireLicense`.
    case licenseRequired
    /// Not in this storefront, removed from sale, or not an iPhone or iPad app.
    case unavailable(String)
    case server(String)
    /// Apple asked for a device proof (a FairPlay action signature, anisette or AMD
    /// headers) that this client cannot make itself. Retrying does not help; see
    /// docs/APPSTORE.md. Added 2026-11-30 with `AppStoreClient`.
    case deviceProofRequired(String)
}

/// What the Mac app asks of the App Store. `AppStoreClient` is the real one;
/// previews and screenshot runs use a stand-in.
public protocol AppStoreService: Sendable {
    /// Throws `.twoFactorCodeRequired` when Apple wants a code; call again with it.
    func signIn(email: String, password: String, code: String?) async throws -> AppStoreAccount
    func search(_ term: String, countryCode: String, limit: Int) async throws -> [AppStoreApp]
    func lookup(bundleID: String, countryCode: String) async throws -> AppStoreApp?
    /// Gets the free licence the App Store's "Get" button gets. Paid apps throw `.paidAppNotOwned`.
    func acquireLicense(for app: AppStoreApp, account: AppStoreAccount) async throws
    /// Every version the store still serves, newest first; display strings come from `versionDetails`.
    func versions(of app: AppStoreApp, account: AppStoreAccount) async throws -> [AppStoreVersion]
    func versionDetails(_ version: AppStoreVersion, of app: AppStoreApp, account: AppStoreAccount) async throws -> AppStoreVersion
    /// Downloads `version` (the current one when nil) into `directory`, reporting bytes received and expected.
    func download(_ app: AppStoreApp, version: AppStoreVersion?, account: AppStoreAccount, into directory: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> AppStoreDownload
}
