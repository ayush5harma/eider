import Foundation

// The contract the App Store UI and CLI build against. The real driver (a
// pseudo-terminal sign-in and a download with progress) replaces these.
extension IPATool: AppStoreDownloading {
    public func account() async throws -> IPAToolAccount? {
        throw AppStoreError.server("ipatool support is not finished yet.")
    }

    public func beginSignIn(email: String, password: String) async throws -> (IPAToolSignInStep, IPAToolSignInSession?) {
        throw AppStoreError.server("ipatool support is not finished yet.")
    }

    public func signOut() async throws {
        throw AppStoreError.server("ipatool support is not finished yet.")
    }

    public func download(
        _ app: AppStoreApp,
        externalVersionID: String?,
        acquireLicense: Bool,
        into directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AppStoreDownload {
        throw AppStoreError.server("ipatool support is not finished yet.")
    }
}
