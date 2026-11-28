import Foundation

/// Everything EiderSign refuses or fails at, worded for the person using the app.
public enum SigningError: Error, Equatable, Sendable, LocalizedError {
    case unreadableCertificate
    case wrongPassword
    case noIdentityInCertificate
    case unreadableProfile
    case certificateNotInProfile(profileName: String)
    case certificateExpired(Date)
    case profileExpired(Date)
    case notAnApp(path: String)
    case bundleIdentifierNotAllowed(bundleIdentifier: String, profileName: String, allowed: String)
    case invalidBundleIdentifier(String)
    case signingFailed(String)
    case invalidMinimumOSVersion(String)
    /// A path to remove that is absolute, climbs out of the app or is empty.
    case invalidPath(String)
    /// Info.plist or the main executable: the app would not be an app.
    case cannotRemove(String)
    case unreadableEntitlements(String)
    case injectionNotFound(String)
    case unsupportedInjection(String)
    case injectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableCertificate:
            return "The certificate file is not a .p12 file that can be read."
        case .wrongPassword:
            return "The password for the certificate is wrong."
        case .noIdentityInCertificate:
            return "The .p12 file has no private key paired with a certificate. Export the certificate together with its private key."
        case .unreadableProfile:
            return "The provisioning profile is not a .mobileprovision file that can be read."
        case .certificateNotInProfile(let profileName):
            return "The provisioning profile \"\(profileName)\" was not made for this certificate. Choose the profile that includes it."
        case .certificateExpired(let date):
            return "The certificate expired on \(Self.format(date))."
        case .profileExpired(let date):
            return "The provisioning profile expired on \(Self.format(date))."
        case .notAnApp(let path):
            return "\(path) is not an app: it has no Info.plist naming a bundle identifier and an executable."
        case .bundleIdentifierNotAllowed(let bundleIdentifier, let profileName, let allowed):
            return "The provisioning profile \"\(profileName)\" only signs \(allowed), not \(bundleIdentifier). Change the bundle identifier or use a wildcard profile."
        case .invalidBundleIdentifier(let identifier):
            return "\"\(identifier)\" is not a bundle identifier: use letters, digits, hyphens and dots, such as com.example.app."
        case .signingFailed(let reason):
            return "Signing failed: \(reason)"
        case .invalidMinimumOSVersion(let version):
            return "\"\(version)\" is not an iOS version: use numbers and dots, such as 15.0."
        case .invalidPath(let path):
            return "\"\(path)\" is not a path inside the app: use a relative path such as Frameworks/Ads.framework."
        case .cannotRemove(let path):
            return "\(path) cannot be removed: the app needs it to run."
        case .unreadableEntitlements(let name):
            return "\(name) is not an entitlements file: it must be a property list holding a dictionary."
        case .injectionNotFound(let name):
            return "\(name) could not be found. Choose the file to inject again."
        case .unsupportedInjection(let name):
            return "\(name) cannot be injected: choose a .dylib file or a .framework folder."
        case .injectionFailed(let reason):
            return "Injecting failed: \(reason)"
        }
    }

    private static func format(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }
}
