import Foundation

// One wording for the Mac app and the CLI, so a failure reads the same in both.
extension AppStoreError: LocalizedError {
    /// A stable code for scripts: `eider --json` reports carry it.
    public var code: String {
        switch self {
        case .twoFactorCodeRequired: return "appstore.code_required"
        case .invalidCredentials: return "appstore.invalid_credentials"
        case .signInExpired: return "appstore.sign_in_expired"
        case .paidAppNotOwned: return "appstore.paid_app"
        case .licenseRequired: return "appstore.license_required"
        case .unavailable: return "appstore.unavailable"
        case .server: return "appstore.server"
        case .deviceProofRequired: return "appstore.device_proof_required"
        }
    }

    /// A sentence for people: what happened and what to do.
    public var message: String {
        switch self {
        case .twoFactorCodeRequired:
            return "Apple sent a code to your trusted devices. Enter it to finish signing in."
        case .invalidCredentials(let detail):
            return detail.isEmpty ? "Apple did not accept that email, password or code." : detail
        case .signInExpired:
            return "Your App Store sign-in has expired. Sign in again."
        case .paidAppNotOwned:
            return "This is a paid app your Apple Account has not bought. Buy it in the App Store first; Eider never buys apps."
        case .licenseRequired:
            return "Your Apple Account does not have this free app yet. Get it first, which adds it to your purchases."
        case .unavailable(let detail):
            return detail.isEmpty ? "The App Store does not offer this app here." : detail
        case .server(let detail):
            return detail.isEmpty ? "The App Store request failed." : detail
        case .deviceProofRequired:
            return "Apple asked for a device proof Eider cannot make itself. Signing in and downloading go through ipatool."
        }
    }

    public var errorDescription: String? { message }
}

extension IPATool {
    /// For the UI and the CLI when `locate()` finds nothing.
    public static let missingMessage =
        "Signing in and downloading from the App Store use ipatool, which is not installed. Install it with: \(installHint)"
}
