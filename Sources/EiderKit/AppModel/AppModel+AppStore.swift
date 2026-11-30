import EiderAppStore
import Foundation

extension AppModel {
    /// The one place a finished App Store download goes next: Apple's iOS App
    /// Installer, as the App Store's Get would install it. The IPA goes as
    /// downloaded, still FairPlay-encrypted, never decrypted or re-signed;
    /// Apple's installer decides whether the app may run on this Mac and shows
    /// its own result. Also the "Install on This Mac" button's action, for a
    /// second try. docs/APPSTORE.md, "Installing on the Mac".
    func installAppStoreDownload(_ download: AppStoreDownload) {
        let ipa = download.ipa
        Task {
            do {
                // `open` waits on LaunchServices; keep that off the main actor.
                try await Task.detached { try AppleIPAInstaller.open(ipa) }.value
            } catch {
                report(error)
            }
        }
    }
}
