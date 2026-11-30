import Foundation

/// An iPhone or iPad app as Apple's public search describes it. Nothing here
/// needs an Apple Account: Eider only reads the listing, and the listing's
/// address is what the decrypting bot is asked for (docs/APPSTORE.md).
public struct StoreListing: Codable, Sendable, Hashable, Identifiable {
    /// The App Store id (iTunes `trackId`).
    public let id: Int64
    public let bundleID: String
    public let name: String
    public let sellerName: String?
    public let version: String?
    /// 0 for a free app; nil when the store did not say.
    public let price: Double?
    public let formattedPrice: String?
    public let artworkURL: URL?
    public let fileSizeBytes: Int64?
    public let minimumOSVersion: String?
    public let releaseNotes: String?
    public let summary: String?
    /// The listing's own address (`trackViewUrl`), when the store gave one.
    public let pageURL: URL?
    /// The storefront the listing was read from ("IN").
    public let countryCode: String

    public init(id: Int64, bundleID: String, name: String, sellerName: String? = nil, version: String? = nil,
                price: Double? = nil, formattedPrice: String? = nil, artworkURL: URL? = nil,
                fileSizeBytes: Int64? = nil, minimumOSVersion: String? = nil, releaseNotes: String? = nil,
                summary: String? = nil, pageURL: URL? = nil, countryCode: String = "US") {
        self.id = id
        self.bundleID = bundleID
        self.name = name
        self.sellerName = sellerName
        self.version = version
        self.price = price
        self.formattedPrice = formattedPrice
        self.artworkURL = artworkURL
        self.fileSizeBytes = fileSizeBytes
        self.minimumOSVersion = minimumOSVersion
        self.releaseNotes = releaseNotes
        self.summary = summary
        self.pageURL = pageURL
        self.countryCode = countryCode
    }

    /// Only a listing the store says is free can be requested: Eider never
    /// fetches an app someone would have had to buy.
    public var isFree: Bool { price == 0 }

    /// The address sent to the bot: plain `apps.apple.com/<cc>/app/id<id>`,
    /// built from the id rather than taken from `trackViewUrl`, which carries
    /// a tracking query (`?uo=4`) and a localised name.
    public var requestURL: URL {
        URL(string: "https://apps.apple.com/\(countryCode.lowercased())/app/id\(id)")!
    }
}

public enum StoreSearchError: Error, Equatable, Sendable {
    case badCountry(String)
    case unreachable(String)
    case badAnswer(String)
}

/// Apple's public iTunes Search API, the part of the App Store that needs no
/// account and no device proof.
public struct StoreSearch: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> (Data, Int)

    let fetch: Fetch

    public init(fetch: @escaping Fetch = StoreSearch.urlSessionFetch) {
        self.fetch = fetch
    }

    public static let urlSessionFetch: Fetch = { url in
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    public func search(_ term: String, countryCode: String, limit: Int = 50) async throws -> [StoreListing] {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let country = try Self.validCountry(countryCode)
        return try await results("https://itunes.apple.com/search", [
            ("entity", "software,iPadSoftware"), ("media", "software"), ("term", term),
            ("limit", String(min(max(limit, 1), 200))), ("country", country),
        ], country: country)
    }

    public func lookup(bundleID: String, countryCode: String) async throws -> StoreListing? {
        let bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { return nil }
        let country = try Self.validCountry(countryCode)
        return try await results("https://itunes.apple.com/lookup", [
            ("entity", "software,iPadSoftware"), ("media", "software"), ("bundleId", bundleID),
            ("limit", "1"), ("country", country),
        ], country: country).first
    }

    public func lookup(id: Int64, countryCode: String) async throws -> StoreListing? {
        let country = try Self.validCountry(countryCode)
        return try await results("https://itunes.apple.com/lookup", [
            ("entity", "software,iPadSoftware"), ("media", "software"), ("id", String(id)),
            ("limit", "1"), ("country", country),
        ], country: country).first
    }

    private func results(_ base: String, _ query: [(String, String)], country: String) async throws -> [StoreListing] {
        var components = URLComponents(string: base)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw StoreSearchError.badAnswer("Could not build the search address.") }
        let data: Data, status: Int
        do {
            (data, status) = try await fetch(url)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw StoreSearchError.unreachable("Could not reach Apple: \(error.localizedDescription)")
        }
        guard status == 200 else { throw StoreSearchError.badAnswer("The App Store search answered HTTP \(status).") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["results"] as? [[String: Any]] else {
            throw StoreSearchError.badAnswer("The App Store search answered with something unreadable.")
        }
        return rows.compactMap { Self.listing(from: $0, country: country) }
    }

    static func listing(from row: [String: Any], country: String) -> StoreListing? {
        // Mac apps ("mac-software") come back for some terms; Eider wants iPhone and iPad apps.
        if let kind = row["kind"] as? String, kind != "software" { return nil }
        guard let id = (row["trackId"] as? NSNumber)?.int64Value, let bundleID = row["bundleId"] as? String,
              let name = row["trackName"] as? String else { return nil }
        let artwork = (row["artworkUrl512"] ?? row["artworkUrl100"] ?? row["artworkUrl60"]) as? String
        return StoreListing(
            id: id, bundleID: bundleID, name: name, sellerName: row["sellerName"] as? String,
            version: row["version"] as? String, price: (row["price"] as? NSNumber)?.doubleValue,
            formattedPrice: row["formattedPrice"] as? String, artworkURL: artwork.flatMap(URL.init),
            fileSizeBytes: (row["fileSizeBytes"] as? String).flatMap(Int64.init),
            minimumOSVersion: row["minimumOsVersion"] as? String, releaseNotes: row["releaseNotes"] as? String,
            summary: row["description"] as? String, pageURL: (row["trackViewUrl"] as? String).flatMap(URL.init),
            countryCode: country)
    }

    static func validCountry(_ code: String) throws -> String {
        let code = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            throw StoreSearchError.badCountry("\"\(code)\" is not a two-letter country code.")
        }
        return code
    }

    /// The two-letter storefront of the person's region, "US" when the locale has none.
    public static func defaultCountryCode(locale: Locale = .current) -> String {
        let region = locale.region?.identifier ?? ""
        return region.count == 2 && region.allSatisfy(\.isLetter) ? region.uppercased() : "US"
    }
}
