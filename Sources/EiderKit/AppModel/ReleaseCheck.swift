import Foundation

public enum ReleaseCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(current: String)
    case newer(version: String, url: URL)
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
            return .newer(version: version, url: release.html_url)
        } catch is CancellationError {
            return .idle
        } catch {
            let failure = OperationFailure.wrap(error)
            return .failed("Could not check for updates: \(failure.message)")
        }
    }
}
