import EiderAppStore
import Foundation

/// Text for what the App Store section can fail with. `AppStoreError` carries
/// its own plain sentence (AppStoreError+Explanation.swift), shared with the
/// CLI, so the window only adds the network cases.
enum AppStoreErrorText {
    /// Nil for a cancellation: the person asked for it, so it is not an error to show.
    static func message(for error: Error) -> String? {
        if error is CancellationError { return nil }
        if let error = error as? AppStoreError { return error.message }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost:
                return "Could not reach the App Store. Check the internet connection and try again."
            default: break
            }
        }
        return error.localizedDescription
    }
}
