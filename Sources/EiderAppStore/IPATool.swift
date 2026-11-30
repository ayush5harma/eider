import Foundation

// Eider for Mac's App Store section browses natively (AppStoreClient: search,
// lookup and versions are plain HTTPS and need no account). Signing in and
// downloading need Apple's device proofs, and this Mac's frameworks will not make
// the AMD proof for an app outside Apple's: AppleMediaServices asks the adid
// daemon, which refuses a caller without Apple's private entitlement (measured on
// macOS 27.3, AMS error -45070). ipatool (majd/ipatool, MIT) makes those proofs
// itself, so Eider drives the ipatool the user installed for sign-in and download.
// Eider neither ships nor runs Apple's binaries, and never decrypts or re-signs
// what it downloads. docs/APPSTORE.md, "Why ipatool".

/// The Apple Account ipatool is signed in with.
public struct IPAToolAccount: Codable, Sendable, Equatable {
    public var email: String
    public var name: String

    public init(email: String, name: String) {
        self.email = email
        self.name = name
    }
}

/// Where a sign-in stands after a step.
public enum IPAToolSignInStep: Sendable, Equatable {
    case signedIn(IPAToolAccount)
    /// Apple sent a six-digit code to the account's trusted devices; pass it to
    /// `submit(code:)` on the same session.
    case needsCode
}

/// The App Store work that needs a signed-in account: what Eider's UI and CLI
/// call. `IPATool` is the real one; tests and snapshots use a fake.
public protocol AppStoreDownloading: Sendable {
    /// The account ipatool is signed in with, or nil when signed out.
    func account() async throws -> IPAToolAccount?
    /// Starts a sign-in. The owner types the email and password into Eider; they
    /// reach ipatool through a pseudo-terminal, never its command line, so they
    /// do not show in the process list.
    func beginSignIn(email: String, password: String) async throws -> (IPAToolSignInStep, IPAToolSignInSession?)
    func signOut() async throws
    /// Downloads the IPA, still FairPlay-encrypted and with its licence (sinf) and
    /// iTunesMetadata.plist, into `directory`. `acquireLicense` gets a free app's
    /// licence first, which adds it to the account's purchases: only on the
    /// owner's say-so. `progress` runs with 0...1.
    func download(
        _ app: AppStoreApp,
        externalVersionID: String?,
        acquireLicense: Bool,
        into directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AppStoreDownload
}

/// One sign-in in progress: ipatool waiting on its pseudo-terminal for the code.
public protocol IPAToolSignInSession: AnyObject, Sendable {
    func submit(code: String) async throws -> IPAToolSignInStep
    func cancel() async
}

/// The ipatool executable Eider drives.
public struct IPATool: Sendable {
    public let executable: URL
    var timeouts: Timeouts

    public init(executable: URL) {
        self.init(executable: executable, timeouts: .standard)
    }

    init(executable: URL, timeouts: Timeouts) {
        self.executable = executable
        self.timeouts = timeouts
    }

    /// Where Homebrew, MacPorts and Nix put ipatool, after PATH. A GUI app gets a
    /// short PATH from launchd, so the usual places are tried by name too.
    public static let searchDirectories = [
        "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin",
        "/run/current-system/sw/bin", "/etc/profiles/per-user/\(NSUserName())/bin",
        "\(NSHomeDirectory())/.nix-profile/bin",
    ]

    /// The first executable `ipatool` on PATH or in `searchDirectories`, or nil
    /// when it is not installed.
    public static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> IPATool? {
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        for directory in path + searchDirectories where seen.insert(directory).inserted {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("ipatool")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return IPATool(executable: candidate)
            }
        }
        return nil
    }

    /// How to install it, for the UI and the CLI to show when `locate` is nil.
    public static let installHint = "brew install majd/repo/ipatool"
}
