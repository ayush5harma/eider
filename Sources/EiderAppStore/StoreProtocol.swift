import Foundation

// Endpoints, headers and Apple's failure codes for the private Store protocol.
// Ported from ipatool (majd/ipatool, MIT) at 3b02b4c: pkg/appstore/constants.go,
// the request builders in appstore_login.go, appstore_purchase.go and
// appstore_download_product.go, and the bag in appstore_bag.go. UPSTREAM.md.

enum Store {
    /// Measured 2026-11-30: Apple's bag lists the native sign-in endpoint for this
    /// agent; ipatool #642 found that with Configurator/2.17 it still listed the
    /// retired MZFinance one, which answers 204, 404 or a 301 without Location.
    static let userAgent = "Configurator/2.21 (Macintosh; OS X 27.0.1; 26A434) AppleWebKit/0625.2.5.11.6"
    static let plistContentType = "application/x-apple-plist"

    static let bagURL = "https://init.itunes.apple.com/bag.xml?ix=6"
    static let buyHost = "buy.itunes.apple.com"
    static let nativeAuthHost = "auth.itunes.apple.com"
    static let nativeAuthPaths: Set<String> = ["/auth/v1/native", "/auth/v1/native/", "/auth/v1/native/fast",
                                               "/auth/v1/native/fast/"]
    static let legacyAuthPath = "/WebObjects/MZFinance.woa/wa/authenticate"
    static let purchasePath = "/WebObjects/MZFinance.woa/wa/buyProduct"
    static let volumeStoreDownloadPath = "/WebObjects/MZFinance.woa/wa/volumeStoreDownloadProduct"
    static let downloadDispatchHost = "downloaddispatch.itunes.apple.com"
    static let redownloadPath = "/r/redownload"
    static let updateProductPath = "/up/updateProduct"
    static let termsPagePath = "/WebObjects/MZFinance.woa/wa/com.apple.jingle.app.finance.DirectAction/termsPage"

    static let searchURL = "https://itunes.apple.com/search"
    static let lookupURL = "https://itunes.apple.com/lookup"
    /// iPhone and iPad apps, the default platform in ipatool's platform.go.
    static let softwareEntity = "software,iPadSoftware"

    static let pricingAppStore = "STDQ"
    static let pricingArcade = "GAME"

    /// Up to four pod redirects per sign-in, as ipatool allows.
    static let maxRedirects = 4

    /// `p<pod>-buy.itunes.apple.com`, or `buy.itunes.apple.com` before a pod is known.
    static func buyHost(pod: String?) -> String {
        guard let pod, !pod.isEmpty, pod.allSatisfy({ $0.isASCII && $0.isNumber }) else { return buyHost }
        return "p\(pod)-\(buyHost)"
    }

    static func isBuyHost(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == buyHost { return true }
        guard host.hasSuffix("-" + buyHost) else { return false }
        let pod = host.dropLast(buyHost.count + 1)
        return pod.count >= 2 && pod.first == "p" && pod.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }
}

enum FailureType {
    static let invalidCredentials = "-5000"
    static let passwordTokenExpired = "2034"
    static let signInRequired = "2042"
    static let licenseNotFound = "9610"
    static let temporarilyUnavailable = "2059"
    static let licenseAlreadyExists = "5002"
    static let deviceVerificationFailed = "1008"
    static let countryMismatch = "-128"
}

enum CustomerMessage {
    /// What Apple answers a right password on an account with two-factor
    /// authentication; it sends a code to the trusted devices at the same time.
    static let badLogin = "MZFinance.BadLogin.Configurator_message"
    static let accountDisabled = "Your account is disabled."
    static let subscriptionRequired = "Subscription Required"
    static let passwordChanged = "Your password has changed."
}

/// A decoded property list dictionary with typed reads. Apple sends numbers and
/// strings interchangeably for ids, so `string` accepts both.
struct PlistDictionary {
    let values: [String: Any]

    init(_ values: [String: Any]) {
        self.values = values
    }

    init?(data: Data) {
        guard !data.isEmpty,
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let values = object as? [String: Any] else { return nil }
        self.values = values
    }

    func string(_ key: String) -> String? {
        Self.string(values[key])
    }

    func dictionary(_ key: String) -> PlistDictionary? {
        (values[key] as? [String: Any]).map(PlistDictionary.init)
    }

    func array(_ key: String) -> [Any]? {
        values[key] as? [Any]
    }

    func data(_ key: String) -> Data? {
        values[key] as? Data
    }

    static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }
}

enum Plist {
    /// Apple's Store endpoints take XML property lists.
    static func xml(_ values: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    }

    static func binary(_ values: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
    }
}

/// Query strings for the public iTunes API. `+` and `&` are encoded too:
/// URLComponents leaves `+`, which the server reads as a space (ipatool #647).
func queryString(_ items: [(String, String)]) -> String {
    // ASCII only: CharacterSet.alphanumerics would let letters like "é" through unencoded.
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return items.map { name, value in
        let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return "\(name)=\(encoded)"
    }.joined(separator: "&")
}
