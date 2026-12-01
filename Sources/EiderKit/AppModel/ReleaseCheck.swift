import Foundation

public enum ReleaseCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(current: String)
    /// `download` is the release's app archive when GitHub lists one with a checksum;
    /// without it the sheet only links to the release page.
    case newer(version: String, url: URL, download: AppUpdateAsset?)
    case failed(String)
}

/// The "Check for Updates..." request: one GET, only when the person chooses it.
public struct ReleaseCheck: Sendable {
    /// The release list, not `releases/latest`: GitHub's latest skips pre-releases,
    /// and every Eider release so far is one, so 0.1.13 reported itself up to date
    /// with 0.1.14 published (2026-11-29). Newest first by creation date; 30 is
    /// GitHub's default page and far more than the gap between two versions.
    public static let releasesURL = URL(string: "https://api.github.com/repos/ayush5harma/eider/releases?per_page=30")!

    private let fetch: SourceFetch
    private let current: String

    /// `SourceFetcher.default` is reused for its https-only policy, size cap and
    /// timeouts; the response is small JSON like a source's.
    public init(fetch: @escaping SourceFetch = SourceFetcher.default, current: String = EiderVersion.current) {
        self.fetch = fetch
        self.current = current
    }

    private struct Release: Decodable {
        let tag_name: String
        let html_url: URL
        let draft: Bool?
        let assets: [Asset]?

        struct Asset: Decodable {
            let name: String
            let size: Int64?
            let digest: String?
            let browser_download_url: URL
        }

        /// The app archive of this release, only with what the updater can check:
        /// the exact name the release script writes, a GitHub https address and
        /// the SHA-256 GitHub records for the uploaded file ("sha256:<hex>",
        /// present on Eider-0.1.19.zip on 2026-12-01).
        func appArchive(version: String) -> AppUpdateAsset? {
            guard let asset = assets?.first(where: { $0.name == "Eider-\(version).zip" }),
                  asset.browser_download_url.scheme == "https", asset.browser_download_url.host == "github.com",
                  let digest = asset.digest?.lowercased(), digest.hasPrefix("sha256:") else { return nil }
            let hex = String(digest.dropFirst("sha256:".count))
            guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
            return AppUpdateAsset(url: asset.browser_download_url, sha256: hex, size: asset.size)
        }

        /// "v0.1.14" -> "0.1.14"; nil for tags that are not app versions, such as
        /// the idevice library's "idevice-c8fff6d-2" assets in the same list.
        var version: String? {
            let tag = tag_name.trimmingCharacters(in: .whitespaces)
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            return version.first?.isNumber == true ? version : nil
        }
    }

    public func run() async -> ReleaseCheckState {
        do {
            let releases = try JSONDecoder().decode([Release].self, from: try await fetch(Self.releasesURL))
            // Pre-releases count; drafts are not published. The list is in creation
            // order, so the newest version is chosen by comparing versions.
            let newest = releases
                .filter { $0.draft != true }
                .compactMap { release in release.version.map { (version: $0, release: release) } }
                .max { AppVersion.isNewer(version: $1.version, build: nil, than: $0.version, build: nil) }
            guard let newest,
                  AppVersion.isNewer(version: newest.version, build: nil, than: current, build: nil) else {
                return .upToDate(current: current)
            }
            let release = newest.release
            let version = newest.version
            // The link is shown to the person and opened on a click; only a
            // GitHub address is accepted so a hostile response cannot aim it elsewhere.
            guard release.html_url.scheme == "https", release.html_url.host == "github.com" else {
                return .failed("The release answer pointed somewhere other than GitHub, so Eider ignored it.")
            }
            return .newer(version: version, url: release.html_url, download: release.appArchive(version: version))
        } catch is CancellationError {
            return .idle
        } catch {
            let failure = OperationFailure.wrap(error)
            return .failed("Could not check for updates: \(failure.message)")
        }
    }
}
