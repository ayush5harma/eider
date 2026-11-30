import EiderAppStore
import Foundation

extension AppModel {
    /// The one place a finished App Store download goes next.
    ///
    /// Deliberately a no-op: how the Mac installs an IPA that is still
    /// FairPlay-encrypted is a separate piece of work (docs/APPSTORE.md). Until
    /// then the download stays in `AppStoreModel.downloads` for "Show in Finder",
    /// and nothing here decrypts, re-signs or opens it.
    func installAppStoreDownload(_ download: AppStoreDownload) {
    }
}
