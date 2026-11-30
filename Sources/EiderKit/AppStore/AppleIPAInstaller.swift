import Foundation

/// Apple's own installer for iPhone and iPad apps on Apple silicon Macs:
/// /System/Library/CoreServices/Applications/iOS App Installer.app
/// (com.apple.IPAInstaller), the registered owner of com.apple.itunes.ipa on
/// macOS 27. Eider hands it an App Store IPA exactly as downloaded. Apple's
/// installer checks the licence and whether the developer lets the app run on
/// a Mac, installs it, and shows its own result. Eider never decrypts,
/// re-signs or unpacks the package for this.
public enum AppleIPAInstaller {
    public static let bundleIdentifier = "com.apple.IPAInstaller"

    /// Opens `ipa` in Apple's installer. Throws when LaunchServices could not
    /// open it (no such installer, or the file is gone). Whether the app then
    /// installs is Apple's installer's to say, in its own window.
    public static func open(_ ipa: URL) throws {
        guard FileManager.default.fileExists(atPath: ipa.path) else {
            throw OperationFailure(code: "appstore.install_missing_file", message: "The downloaded IPA is no longer at \(ipa.path). Download it again.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-b", bundleIdentifier, ipa.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw OperationFailure(
                code: "appstore.installer_unavailable",
                message: "macOS could not open Apple's iOS App Installer for this IPA\(detail.isEmpty ? "." : ": \(detail)")"
            )
        }
    }

    /// What to tell people before they rely on it.
    public static let explanation =
        "Apple's iOS App Installer decides whether it installs: only apps whose developers let them run on Apple silicon Macs do."
}
