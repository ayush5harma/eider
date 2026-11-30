import Foundation

// A Swift port of ipatool's App Store client (majd/ipatool, MIT, commit 3b02b4c),
// the plain-HTTP part of it: bag, sign-in with two-factor code, storefront,
// search and lookup, free licences, versions, version metadata, download and
// the IPA patch. What ipatool runs under its CPU emulator (FairPlay signatures,
// anisette, AMD proofs, kbsync) is not ported; see AppStoreDeviceProof and
// UPSTREAM.md for the file map.

/// The real `AppStoreService`.
public struct AppStoreClient: AppStoreService {
    let transport: any AppStoreTransport
    let guid: String
    let deviceProof: (any AppStoreDeviceProof)?
    /// Waits between sign-in tries when Apple answers 204, 403, 404, 429 or 5xx:
    /// ipatool's 10 s then 20 s, three tries in all.
    let signInRetryDelays: [Duration]
    let cache = StoreCache()

    /// `guid` is 12 hex digits identifying this machine to the Store, the same for
    /// the life of the account: `AppStoreDeviceGUID.stable()` on the Mac.
    public init(transport: any AppStoreTransport = URLSessionAppStoreTransport(), guid: String,
                deviceProof: (any AppStoreDeviceProof)? = nil) {
        self.init(transport: transport, guid: guid, deviceProof: deviceProof,
                  signInRetryDelays: [.seconds(10), .seconds(20)])
    }

    init(transport: any AppStoreTransport, guid: String, deviceProof: (any AppStoreDeviceProof)?,
         signInRetryDelays: [Duration]) {
        self.transport = transport
        self.guid = guid
        self.deviceProof = deviceProof
        self.signInRetryDelays = signInRetryDelays
    }

    // MARK: Search and lookup (the public iTunes Search API; no account needed)

    public func search(_ term: String, countryCode: String, limit: Int) async throws -> [AppStoreApp] {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let country = try Self.validCountry(countryCode)
        let query = queryString([("entity", Store.softwareEntity), ("limit", String(min(max(limit, 1), 200))),
                                 ("media", "software"), ("term", term), ("country", country)])
        return try await iTunesResults(Store.searchURL + "?" + query)
    }

    public func lookup(bundleID: String, countryCode: String) async throws -> AppStoreApp? {
        let bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { return nil }
        let country = try Self.validCountry(countryCode)
        let query = queryString([("entity", Store.softwareEntity), ("limit", "1"), ("media", "software"),
                                 ("bundleId", bundleID), ("country", country)])
        return try await iTunesResults(Store.lookupURL + "?" + query).first
    }

    private func iTunesResults(_ address: String) async throws -> [AppStoreApp] {
        guard let url = URL(string: address) else { throw AppStoreError.server("Could not build the search address.") }
        let response = try await send(AppStoreHTTPRequest(url: url, headers: ["Accept": "application/json"]))
        guard response.statusCode == 200 else {
            throw AppStoreError.server("The App Store search answered HTTP \(response.statusCode).")
        }
        guard let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let results = object["results"] as? [[String: Any]] else {
            throw AppStoreError.server("The App Store search answered with something unreadable.")
        }
        return results.compactMap { Self.app(from: PlistDictionary($0)) }
    }

    static func app(from result: PlistDictionary) -> AppStoreApp? {
        // Mac apps ("mac-software") can come back for some terms; Eider wants iPhone and iPad apps.
        if let kind = result.string("kind"), kind != "software" { return nil }
        guard let id = result.string("trackId").flatMap(Int64.init), let bundleID = result.string("bundleId"),
              let name = result.string("trackName") else { return nil }
        let artwork = result.string("artworkUrl512") ?? result.string("artworkUrl100") ?? result.string("artworkUrl60")
        return AppStoreApp(id: id, bundleID: bundleID, name: name, sellerName: result.string("sellerName"),
                           version: result.string("version"),
                           price: (result.values["price"] as? NSNumber)?.doubleValue,
                           formattedPrice: result.string("formattedPrice"), artworkURL: artwork.flatMap(URL.init),
                           fileSizeBytes: result.string("fileSizeBytes").flatMap(Int64.init),
                           minimumOSVersion: result.string("minimumOsVersion"),
                           releaseNotes: result.string("releaseNotes"), summary: result.string("description"))
    }

    static func validCountry(_ code: String) throws -> String {
        let code = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            throw AppStoreError.server("\"\(code)\" is not a two-letter country code.")
        }
        return code
    }

    // MARK: Shared

    func validGUID() throws -> String {
        guard let guid = AppStoreDeviceGUID.normalized(guid) else {
            throw AppStoreError.server("Eider's App Store GUID must be 12 hexadecimal digits.")
        }
        return guid
    }

    /// Network failures become `.server`; cancellation stays cancellation.
    func send(_ request: AppStoreHTTPRequest) async throws -> AppStoreHTTPResponse {
        do {
            return try await transport.send(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AppStoreError {
            throw error
        } catch {
            throw AppStoreError.server("Could not reach Apple: \(error.localizedDescription)")
        }
    }

    func withProof(_ request: AppStoreHTTPRequest, purpose: AppStoreProofPurpose,
                   guid: String) async throws -> AppStoreHTTPRequest {
        guard let deviceProof else { return request }
        var request = request
        for (name, value) in try await deviceProof.headers(for: request, purpose: purpose, guid: guid) {
            request.headers[name] = value
        }
        return request
    }

    /// Apple's demand for a device proof: the X-Apple-AMD-Action header, or a
    /// customerMessage of the form "AMD-Action::SP" (ipatool #642, measured on
    /// sign-in and on volumeStoreDownloadProduct).
    static func proofDemand(_ response: AppStoreHTTPResponse, _ plist: PlistDictionary?) -> String? {
        if let action = response.header("X-Apple-AMD-Action")?.trimmingCharacters(in: .whitespaces),
           !action.isEmpty {
            return "AMD action \(action)"
        }
        if let message = plist?.string("customerMessage"), message.hasPrefix("AMD-Action") {
            return message
        }
        return nil
    }

    static func deviceProofRequired(_ detail: String) -> AppStoreError {
        .deviceProofRequired("Apple asked for a device proof (\(detail)) that Eider cannot make. "
            + "Since November 2026 the App Store only answers sign-ins and downloads that carry "
            + "Apple's FairPlay signature and AMD headers.")
    }

    // MARK: Bag and storefronts

    /// The URL bag for this GUID, fetched once per client. Plain HTTP: ipatool
    /// sends it directly too ("bag-direct" in internal/store/backend.go).
    func bag(guid: String) async throws -> StoreBag {
        if let cached = await cache.bag { return cached }
        let bag = try await fetchBag(query: "&guid=\(guid)", storeFront: nil)
        await cache.setBag(bag)
        return bag
    }

    func fetchBag(query: String, storeFront: String?) async throws -> StoreBag {
        guard let url = URL(string: Store.bagURL + query) else { throw AppStoreError.server("Bad bag address.") }
        var request = AppStoreHTTPRequest(url: url, headers: ["Accept": "application/xml", "User-Agent": Store.userAgent])
        if let storeFront { request.headers["X-Apple-Store-Front"] = storeFront }
        let response = try await send(request)
        guard response.statusCode == 200, let plist = PlistDictionary(data: response.body) else {
            throw AppStoreError.server("Apple's URL bag answered HTTP \(response.statusCode).")
        }
        return StoreBag(plist)
    }

    /// The two-letter country of a storefront header value such as "143467-2,29",
    /// from the bag Apple serves for that storefront. Measured 2026-11-30:
    /// 143467-2,29 gives storeFrontId 143467 and IN, 143441-1,29 gives US.
    func countryCode(forStoreFront storeFront: String) async throws -> String {
        let identifier = StoreBag.storefrontIdentifier(storeFront)
        if let known = await cache.country(forStorefront: identifier) { return known }
        let bag = try await fetchBag(query: "", storeFront: storeFront)
        guard bag.storefrontID == identifier, let country = bag.countryCode else {
            throw AppStoreError.server("Apple did not say which country storefront \(identifier) is.")
        }
        await cache.remember(storefront: identifier, country: country)
        return country
    }

    /// The storefront id of a country, from the bag for `cc=<country>`.
    func storefrontID(forCountry country: String) async throws -> String {
        if let known = await cache.storefront(forCountry: country) { return known }
        let bag = try await fetchBag(query: "&cc=\(country)", storeFront: nil)
        guard let identifier = bag.storefrontID, bag.countryCode == country else {
            throw AppStoreError.server("Apple has no storefront for \(country).")
        }
        await cache.remember(storefront: identifier, country: country)
        return identifier
    }
}

/// What the client keeps between calls: Apple's URL bag and storefront names.
actor StoreCache {
    private(set) var bag: StoreBag?
    private var countries: [String: String] = [:]

    func setBag(_ bag: StoreBag) {
        self.bag = bag
    }

    func remember(storefront: String, country: String) {
        countries[storefront] = country
    }

    func country(forStorefront storefront: String) -> String? {
        countries[storefront]
    }

    func storefront(forCountry country: String) -> String? {
        countries.first { $0.value == country }?.key
    }
}

/// The parts of Apple's URL bag the client reads. Current bags are flat; older
/// ones wrap the endpoints in `urlBag` (ipatool reads both).
struct StoreBag: Sendable, Equatable {
    var authEndpoint: URL?
    var redownloadEndpoint: URL?
    var updateEndpoint: URL?
    var storefrontID: String?
    var countryCode: String?

    init(authEndpoint: URL? = nil, redownloadEndpoint: URL? = nil, updateEndpoint: URL? = nil,
         storefrontID: String? = nil, countryCode: String? = nil) {
        self.authEndpoint = authEndpoint
        self.redownloadEndpoint = redownloadEndpoint
        self.updateEndpoint = updateEndpoint
        self.storefrontID = storefrontID
        self.countryCode = countryCode
    }

    init(_ plist: PlistDictionary) {
        let wrapped = plist.dictionary("urlBag")
        func value(_ key: String) -> String? { wrapped?.string(key) ?? plist.string(key) }
        authEndpoint = value("authenticateAccount").flatMap(Self.authEndpoint)
        redownloadEndpoint = value("redownloadProduct").flatMap { Self.dispatchEndpoint($0, path: Store.redownloadPath) }
        updateEndpoint = value("updateProduct").flatMap { Self.dispatchEndpoint($0, path: Store.updateProductPath) }
        storefrontID = plist.string("storeFrontId")
        countryCode = plist.string("currentStorefrontCountryCodeISO2A")?.uppercased()
    }

    /// Only Apple's two sign-in endpoints, so a tampered bag cannot send the
    /// password elsewhere. A bare buy.itunes.apple.com host gets the full
    /// authenticate path: ipatool saw the bare one answer 301 without Location.
    static func authEndpoint(_ value: String) -> URL? {
        guard var components = URLComponents(string: value), components.scheme == "https",
              let host = components.host?.lowercased(), components.user == nil, components.fragment == nil,
              components.port == nil || components.port == 443 else { return nil }
        if host == Store.nativeAuthHost {
            return Store.nativeAuthPaths.contains(components.path) ? components.url : nil
        }
        guard Store.isBuyHost(host) else { return nil }
        if host == Store.buyHost { components.path = Store.legacyAuthPath + "/" }
        guard components.path == Store.legacyAuthPath || components.path == Store.legacyAuthPath + "/" else {
            return nil
        }
        return components.url
    }

    static func dispatchEndpoint(_ value: String, path: String) -> URL? {
        guard let components = URLComponents(string: value), components.scheme == "https",
              components.host?.lowercased() == Store.downloadDispatchHost, components.path == path,
              components.query == nil, components.fragment == nil, components.user == nil else { return nil }
        return components.url
    }

    /// "143467-2,29" -> "143467".
    static func storefrontIdentifier(_ storeFront: String) -> String {
        let trimmed = storeFront.trimmingCharacters(in: .whitespaces)
        let beforeComma = trimmed.split(separator: ",", maxSplits: 1).first.map(String.init) ?? trimmed
        return beforeComma.split(separator: "-", maxSplits: 1).first.map(String.init) ?? beforeComma
    }
}
