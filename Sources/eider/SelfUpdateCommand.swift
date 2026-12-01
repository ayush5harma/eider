import ArgumentParser
import EiderKit
import Foundation

struct SelfUpdateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "self-update",
        abstract: "Replace the Eider.app this command is inside with the newest release.",
        discussion: """
            Asks GitHub for the newest release, downloads its app archive, checks it against the \
            SHA-256 GitHub lists, and puts it where this Eider.app is; the old one goes to the Trash. \
            Quit the Eider app first, or reopen it afterwards: a running app keeps the old version \
            until it restarts. A command installed from the tarball has no app to replace.
            """
    )

    @Flag(help: "Only say whether a newer release exists.")
    var check = false

    @OptionGroup var common: CommonOptions

    private struct Payload: Encodable {
        let current: String
        let newest: String
        let updated: Bool
        let path: String?
    }

    func run() async throws {
        try await common.guarded { output in
            let current = EiderVersion.current
            switch await ReleaseCheck().run() {
            case .upToDate:
                output.result(Payload(current: current, newest: current, updated: false, path: nil),
                              text: "Eider \(current) is the newest release.")
            case .newer(let version, let url, let download):
                if check {
                    output.result(Payload(current: current, newest: version, updated: false, path: nil),
                                  text: "Eider \(version) is available (you have \(current)): \(url.absoluteString)")
                    return
                }
                guard let download else {
                    throw output.fail(FailureReport(
                        code: "selfupdate.no_archive",
                        message: "Eider \(version) is available, but its release lists no app archive with a checksum. Download it from \(url.absoluteString)"))
                }
                guard let executable = Bundle.main.executableURL,
                      let bundle = AppUpdater.enclosingBundle(of: executable) else {
                    throw output.fail(FailureReport(
                        code: "selfupdate.not_in_app",
                        message: "This eider is not inside Eider.app, so there is no app to replace. Update it the way it was installed; Eider \(version) is at \(url.absoluteString)"))
                }
                do {
                    try await AppUpdater().install(version: version, asset: download, replacing: bundle) { state in
                        switch state {
                        case .verifying: writeError("Checking the download...")
                        case .installing: writeError("Installing...")
                        case .idle, .downloading, .installed, .failed: break
                        }
                    }
                } catch let failure as AppUpdateFailure {
                    throw output.fail(FailureReport(code: "selfupdate.failed", message: failure.description))
                }
                output.result(Payload(current: current, newest: version, updated: true, path: bundle.path),
                              text: "Updated \(bundle.path) from \(current) to \(version). The old version is in the Trash.")
            case .failed(let message):
                throw output.fail(FailureReport(code: "selfupdate.check_failed", message: message))
            case .idle, .checking:
                throw output.fail(FailureReport(code: "selfupdate.check_failed", message: "The check for a newer release did not finish."))
            }
        }
    }
}
