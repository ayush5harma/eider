import Foundation

// Licences, versions and the download-product request, ported from ipatool's
// appstore_purchase.go, account_storefront.go, appstore_download_product.go,
// appstore_list_versions.go and appstore_get_version_metadata.go (majd/ipatool,
// MIT, 3b02b4c). ipatool's first choice, ent/download, needs a FairPlay kbsync
// and is left out; the pod's volumeStoreDownloadProduct comes first here.

extension AppStoreClient {
    // MARK: Licence

    public func acquireLicense(for app: AppStoreApp, account: AppStoreAccount) async throws {
        guard app.isFree else { throw AppStoreError.paidAppNotOwned }
        let session = try StoreSession.decode(account.session)
        // Apple Arcade games answer "temporarily unavailable" to the App Store
        // pricing and take the Arcade pricing instead.
        if try await purchase(app, account: account, session: session, pricing: Store.pricingAppStore)
            == .temporarilyUnavailable,
           try await purchase(app, account: account, session: session, pricing: Store.pricingArcade)
            == .temporarilyUnavailable {
            throw AppStoreError.unavailable("Apple says this app is temporarily unavailable.")
        }
    }

    enum PurchaseOutcome: Equatable {
        case licensed
        case temporarilyUnavailable
    }

    private func purchase(_ app: AppStoreApp, account: AppStoreAccount, session: StoreSession,
                          pricing: String) async throws -> PurchaseOutcome {
        var storeFront = account.storeFront
        var corrected = false
        while true {
            guard let url = URL(string: "https://\(Store.buyHost(pod: session.pod))\(Store.purchasePath)") else {
                throw AppStoreError.server("Bad licence address.")
            }
            let body = try Plist.xml([
                "appExtVrsId": "0", "hasAskedToFulfillPreorder": "true", "buyWithoutAuthorization": "true",
                "hasDoneAgeCheck": "true", "guid": session.guid, "needDiv": "0", "origPage": "Software-\(app.id)",
                "origPageLocation": "Buy", "price": "0", "pricingParameters": pricing, "productType": "C",
                "salableAdamId": NSNumber(value: app.id),
            ])
            let request = try await withProof(
                commerceRequest(url, body: body, account: account, session: session, storeFront: storeFront),
                purpose: .purchase, guid: session.guid)
            let response = try await send(request)
            let plist = PlistDictionary(data: response.body)
            if !corrected, response.statusCode == 200, let plist,
               let fixed = Self.storefrontCorrection(plist, current: storeFront) {
                // Apple's CountryMismatch answer names the account's real storefront; try once with it.
                // The contract cannot hand the corrected storefront back, so later calls correct again.
                storeFront = fixed
                corrected = true
                continue
            }
            return try Self.readPurchase(response, plist)
        }
    }

    static func readPurchase(_ response: AppStoreHTTPResponse, _ plist: PlistDictionary?) throws -> PurchaseOutcome {
        if let demand = proofDemand(response, plist) { throw deviceProofRequired(demand) }
        // ipatool reads an HTTP 500 from buyProduct as a licence the account already
        // has, but only after Apple's failure codes: a 500 can carry 2034 or 2059 too.
        guard let plist else {
            if response.statusCode == 500 { return .licensed }
            throw AppStoreError.server("Apple's licence answer was unreadable (HTTP \(response.statusCode)).")
        }
        let failure = plist.string("failureType")
        let message = plist.string("customerMessage")
        let action = plist.dictionary("action")
        if response.statusCode == 200, plist.string("jingleDocType") == "buyProductFailure",
           action?.string("kind") == "Goto",
           let address = action?.string("url"), isTermsPage(address) {
            // ipatool accepts the new terms through Apple's own code under its emulator; Eider asks the owner.
            throw AppStoreError.server("Apple wants this account to accept the current App Store terms first. "
                + "Accept them in the App Store app, then try again.")
        }
        if failure == FailureType.temporarilyUnavailable { return .temporarilyUnavailable }
        if message == CustomerMessage.subscriptionRequired {
            throw AppStoreError.unavailable("This app needs an Apple Arcade subscription.")
        }
        if [FailureType.passwordTokenExpired, FailureType.signInRequired, FailureType.deviceVerificationFailed]
            .contains(failure) || message == CustomerMessage.passwordChanged {
            throw AppStoreError.signInExpired
        }
        if failure == FailureType.licenseAlreadyExists { return .licensed }
        if let failure { throw AppStoreError.server(message ?? "Apple refused the licence (failure \(failure)).") }
        if response.statusCode == 500 { return .licensed }
        guard response.statusCode == 200, plist.string("jingleDocType") == "purchaseSuccess",
              (plist.string("status") ?? "0") == "0" else {
            throw AppStoreError.server(message ?? "Apple did not grant the licence (HTTP \(response.statusCode)).")
        }
        return .licensed
    }

    /// The storefront in Apple's CountryMismatch answer (failure -128, dialog
    /// MZCommerce.CountryMismatch, a Goto to itunes.apple.com/.../resetAndRedirect?dsf=<id>),
    /// keeping the current value's language and platform suffix.
    static func storefrontCorrection(_ plist: PlistDictionary, current: String) -> String? {
        guard plist.string("failureType") == FailureType.countryMismatch,
              plist.dictionary("metrics")?.string("dialogId") == "MZCommerce.CountryMismatch",
              let action = plist.dictionary("dialog")?.dictionary("okButtonAction"), action.string("kind") == "Goto",
              let address = action.string("url"), let components = URLComponents(string: address),
              components.scheme == "https", components.host == "itunes.apple.com",
              components.path == "/WebObjects/MZStore.woa/wa/resetAndRedirect",
              let values = components.queryItems?.filter({ $0.name == "dsf" }), values.count == 1,
              let identifier = values[0].value, let number = UInt32(identifier), number > 0,
              String(number) == identifier else { return nil }
        let previous = StoreBag.storefrontIdentifier(current)
        guard identifier != previous else { return nil }
        let trimmed = current.trimmingCharacters(in: .whitespaces)
        return identifier + trimmed.dropFirst(previous.count)
    }

    static func isTermsPage(_ address: String) -> Bool {
        guard let components = URLComponents(string: address), components.scheme == "https",
              let host = components.host, Store.isBuyHost(host) else { return false }
        return components.path == Store.termsPagePath
    }

    // MARK: Versions

    public func versions(of app: AppStoreApp, account: AppStoreAccount) async throws -> [AppStoreVersion] {
        let item = try await downloadItem(app, account: account, session: StoreSession.decode(account.session),
                                          version: nil)
        guard !item.externalVersionIDs.isEmpty else {
            throw AppStoreError.server("Apple's answer listed no versions for this app.")
        }
        // Apple lists the ids oldest first (ipatool's fixtures). External version ids
        // grow with each release, so sorting them numerically keeps newest first
        // whatever order Apple sends; any id that is not a number keeps Apple's order
        // after the numeric ones, and the current version always leads.
        var seen = Set<String>()
        let unique = item.externalVersionIDs.reversed().filter { seen.insert($0).inserted }
        let numeric = unique.compactMap { id in UInt64(id).map { (id, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
        var ordered = numeric + unique.filter { UInt64($0) == nil }
        if let latest = item.externalVersionID {
            ordered.removeAll { $0 == latest }
            ordered.insert(latest, at: 0)
        }
        return ordered.map { AppStoreVersion(id: $0) }
    }

    public func versionDetails(_ version: AppStoreVersion, of app: AppStoreApp,
                               account: AppStoreAccount) async throws -> AppStoreVersion {
        let item = try await downloadItem(app, account: account, session: StoreSession.decode(account.session),
                                          version: version.id)
        // ipatool reads the IPA's own Info.plist over HTTP ranges rather than the
        // answer's metadata, which it found can be stale for older versions.
        let info = try await RemoteZipReader(transport: transport, url: item.url).mainAppInfo()
        return AppStoreVersion(id: version.id, displayVersion: info.displayVersion, releaseDate: info.releaseDate)
    }

    // MARK: Download product

    /// One app version as the download-product request describes it.
    struct DownloadItem: Sendable {
        var url: URL
        var sinfs: [Data]
        /// The answer's metadata dictionary as a binary property list.
        var metadata: Data
        var bundleID: String
        var displayVersion: String?
        var externalVersionID: String?
        var externalVersionIDs: [String]
    }

    func downloadItem(_ app: AppStoreApp, account: AppStoreAccount, session: StoreSession,
                      version: String?) async throws -> DownloadItem {
        guard let volumeStore = URL(string: "https://\(Store.buyHost(pod: session.pod))"
                                    + "\(Store.volumeStoreDownloadPath)?guid=\(session.guid)") else {
            throw AppStoreError.server("Bad download address.")
        }
        var answer = try await downloadProduct(volumeStore, versionKey: "externalVersionId", app: app,
                                               account: account, session: session, version: version)
        // An empty or "No Longer Available" answer is retried at redownload and then
        // updateProduct, which can still serve a pinned version. ipatool also retries
        // unpinned requests there after a catalog lookup of the current id; that
        // lookup is not ported, so only pinned versions fall back.
        // A bag that cannot be fetched only means no fallback; cancellation still ends the call.
        if let version, answer.isEmpty || answer.isNoLongerAvailable,
           let redownload = try? await bag(guid: session.guid).redownloadEndpoint {
            try Task.checkCancellation()
            let fallback = try await downloadProduct(redownload, versionKey: "appExtVrsId", app: app,
                                                     account: account, session: session, version: version)
            answer = fallback
            if fallback.isEmptyServerError || fallback.isNoLongerAvailable,
               let update = try? await bag(guid: session.guid).updateEndpoint {
                try Task.checkCancellation()
                answer = try await downloadProduct(update, versionKey: "appExtVrsId", app: app, account: account,
                                                   session: session, version: version)
            }
        }
        try Task.checkCancellation()
        return try answer.item(for: app, version: version)
    }

    private func downloadProduct(_ endpoint: URL, versionKey: String, app: AppStoreApp, account: AppStoreAccount,
                                 session: StoreSession, version: String?) async throws -> DownloadAnswer {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        if components?.query == nil { components?.queryItems = [URLQueryItem(name: "guid", value: session.guid)] }
        guard let url = components?.url else { throw AppStoreError.server("Bad download address.") }
        var values: [String: Any] = ["creditDisplay": "", "guid": session.guid,
                                     "salableAdamId": NSNumber(value: app.id), "serialNumber": "0"]
        if let version { values[versionKey] = version }
        let request = try await withProof(
            commerceRequest(url, body: try Plist.xml(values), account: account, session: session,
                            storeFront: account.storeFront),
            purpose: .download, guid: session.guid)
        return DownloadAnswer(try await send(request))
    }

    func commerceRequest(_ url: URL, body: Data, account: AppStoreAccount, session: StoreSession,
                         storeFront: String) -> AppStoreHTTPRequest {
        var headers = ["Content-Type": Store.plistContentType, "User-Agent": Store.userAgent,
                       "iCloud-DSID": account.directoryServicesID, "X-Dsid": account.directoryServicesID,
                       "X-Apple-Store-Front": storeFront, "X-Token": session.passwordToken]
        if let cookie = StoreCookieJar(session.cookies).header(for: url) { headers["Cookie"] = cookie }
        return AppStoreHTTPRequest(method: "POST", url: url, headers: headers, body: body)
    }
}

/// A download-product answer with Apple's failures normalised the way ipatool's
/// normalizeDownloadFailure does.
struct DownloadAnswer {
    let status: Int
    let proofDemand: String?
    let failureType: String?
    let customerMessage: String?
    let items: [PlistDictionary]
    let readable: Bool

    init(_ response: AppStoreHTTPResponse) {
        let plist = PlistDictionary(data: response.body)
        status = response.statusCode
        readable = plist != nil
        proofDemand = AppStoreClient.proofDemand(response, plist)
        customerMessage = plist?.string("customerMessage")
        items = (plist?.array("songList") ?? []).compactMap { ($0 as? [String: Any]).map(PlistDictionary.init) }

        var failure = plist?.string("failureType")
        if items.isEmpty, failure == nil { failure = plist?.dictionary("metrics")?.string("messageCode") }
        if failure == FailureType.signInRequired || failure == FailureType.deviceVerificationFailed {
            failure = FailureType.passwordTokenExpired
        }
        let message = (customerMessage ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if items.isEmpty, ["sign in to the itunes store", "sign-in required"].contains(message.lowercased()) {
            failure = FailureType.passwordTokenExpired
        }
        // Apple's answer when the account never had the app (or it was refused):
        // the message alone, or the dialog with both of its texts, as ipatool matches it.
        let unavailable = "Redownload Unavailable with This Apple Account"
        let explanation = "This redownload is not available for this Apple Account either because it was bought "
            + "by a different user or the item was refunded or cancelled."
        let dialog = plist?.dictionary("dialog")
        func collapsed(_ text: String?) -> String? {
            text.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        }
        if items.isEmpty, failure != FailureType.passwordTokenExpired,
           message == unavailable || (collapsed(dialog?.string("message")) == unavailable
                                      && collapsed(dialog?.string("explanation")) == explanation) {
            failure = FailureType.licenseNotFound
        }
        failureType = failure
    }

    var isEmpty: Bool { status == 200 && failureType == nil && customerMessage == nil && items.isEmpty }

    var isNoLongerAvailable: Bool {
        let message = (customerMessage ?? "").lowercased()
        return status == 200 && failureType == nil && items.isEmpty
            && (message == "no longer available" || message.hasSuffix(" no longer available"))
    }

    var isEmptyServerError: Bool { status == 500 && !readable }

    func item(for app: AppStoreApp, version: String?) throws -> AppStoreClient.DownloadItem {
        if let proofDemand { throw AppStoreClient.deviceProofRequired(proofDemand) }
        switch failureType {
        case FailureType.passwordTokenExpired?, FailureType.licenseAlreadyExists?:
            throw AppStoreError.signInExpired
        case FailureType.licenseNotFound?:
            throw app.isFree ? AppStoreError.licenseRequired : AppStoreError.paidAppNotOwned
        default:
            break
        }
        if let customerMessage, failureType != nil || items.isEmpty {
            throw isNoLongerAvailable ? AppStoreError.unavailable(customerMessage) : AppStoreError.server(customerMessage)
        }
        if let failureType { throw AppStoreError.server("Apple refused the download (failure \(failureType)).") }
        guard status == 200, readable else {
            throw AppStoreError.server("Apple's download answer was unusable (HTTP \(status)).")
        }
        guard let item = items.first else {
            throw AppStoreError.unavailable("Apple offers no download of this app in this account's storefront.")
        }
        guard items.count == 1 else { throw AppStoreError.server("Apple's download answer named more than one app.") }

        let metadata = item.dictionary("metadata") ?? PlistDictionary([:])
        let itemID = metadata.string("itemId")
        let externalID = metadata.string("softwareVersionExternalIdentifier")
        guard itemID == nil || itemID == String(app.id), version == nil || externalID == nil || externalID == version,
              let bundleID = metadata.string("softwareVersionBundleId"),
              app.bundleID.isEmpty || bundleID == app.bundleID else {
            throw AppStoreError.server("Apple's download answer is for a different app or version.")
        }
        guard let address = item.string("URL"), let url = URL(string: address), url.scheme == "https" else {
            throw AppStoreError.server("Apple's download answer has no package address.")
        }
        // Mobile sinfs carry `sinf` data; Mac packages carry `dpInfo` instead.
        let sinfs = (item.array("sinfs") ?? []).compactMap { entry -> Data? in
            guard let sinf = entry as? [String: Any], sinf["dpInfo"] == nil else { return nil }
            return (sinf["sinf"] as? Data).flatMap { $0.isEmpty ? nil : $0 }
        }
        let identifiers = (metadata.array("softwareVersionExternalIdentifiers") ?? []).compactMap(PlistDictionary.string)
        return AppStoreClient.DownloadItem(url: url, sinfs: sinfs, metadata: try Plist.binary(metadata.values),
                                           bundleID: bundleID, displayVersion: metadata.string("bundleShortVersionString"),
                                           externalVersionID: externalID, externalVersionIDs: identifiers)
    }
}
