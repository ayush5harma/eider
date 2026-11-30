import EiderAppStore
import Foundation

/// Plain-language text for what the App Store section can fail with. Apple's
/// own wording is passed on only where it is the useful part (why an app is
/// unavailable); it never carries a credential, the client does not log any.
enum AppStoreErrorText {
    /// Nil for a cancellation: the person asked for it, so it is not an error to show.
    static func message(for error: Error) -> String? {
        if error is CancellationError { return nil }
        if let error = error as? AppStoreError { return storeMessage(for: error) }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost:
                return "Could not reach the App Store. Check the internet connection and try again."
            default: break
            }
        }
        return error.localizedDescription
    }

    /// Named apart from `message(for:)`: with the same name, calling it with an
    /// `AppStoreError` resolved to the `Error` overload and recursed until the stack ran out.
    static func storeMessage(for error: AppStoreError) -> String {
        switch error {
        case .twoFactorCodeRequired:
            return "Apple sent a six-digit code to your trusted devices. Enter it to finish signing in."
        case .invalidCredentials:
            return "Apple did not accept that email and password. Check them and try again."
        case .signInExpired:
            return "Your Apple Account session has expired. Sign in again."
        case .paidAppNotOwned:
            return "This is a paid app. Buy it in the App Store first, then download it here."
        case .licenseRequired:
            return "This Apple Account does not have this app yet. Choose Get to add it to your purchases."
        case .unavailable(let reason):
            let detail = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "This app is not available in your App Store region." : "This app is not available: \(detail)"
        case .server(let detail):
            let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "The App Store did not answer as expected. Try again in a moment." : detail
        case .deviceProofRequired:
            return "Apple asked for a check that Eider cannot make on this Mac, so signing in or downloading is not possible right now. Trying again will not help."
        }
    }
}
