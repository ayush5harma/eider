import Foundation

/// What `AppStoreAccount.session` holds: everything later Store calls need after
/// sign-in. ipatool keeps the same pieces in its keychain entry (Account in
/// pkg/appstore/account.go) and a cookie jar file; here they travel together so
/// the Mac app can keep one Keychain item. The password is never in it.
struct StoreSession: Codable, Sendable, Equatable {
    var version = 1
    /// Sent as X-Token on purchase and download requests.
    var passwordToken: String
    /// The account's Store pod, for `p<pod>-buy.itunes.apple.com`.
    var pod: String?
    /// The GUID the account signed in with; later calls send the same one.
    var guid: String
    var cookies: [StoreCookie]

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// A session that does not decode, or whose GUID is not 12 hex digits (it goes
    /// into URLs), needs a new sign-in.
    static func decode(_ data: Data) throws -> StoreSession {
        guard var session = try? JSONDecoder().decode(StoreSession.self, from: data),
              !session.passwordToken.isEmpty, let guid = AppStoreDeviceGUID.normalized(session.guid) else {
            throw AppStoreError.signInExpired
        }
        session.guid = guid
        return session
    }
}

/// Printing a session shows neither the token nor the cookies.
extension StoreSession: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        "StoreSession(pod: \(pod ?? "none"), cookies: \(cookies.count), token: redacted)"
    }

    var debugDescription: String { description }

    var customMirror: Mirror { Mirror(self, children: ["session": description], displayStyle: .struct) }
}

struct StoreCookie: Codable, Sendable, Equatable {
    var name: String
    var value: String
    /// Without a leading dot; `hostOnly` false means subdomains match too.
    var domain: String
    var hostOnly: Bool
    var path: String
    var expires: Date?
    var secure: Bool

    func matches(_ url: URL, at date: Date) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if let expires, expires <= date { return false }
        if secure, url.scheme?.lowercased() != "https" { return false }
        let domainMatches = host == domain || (!hostOnly && host.hasSuffix("." + domain))
        let requestPath = url.path.isEmpty ? "/" : url.path
        let pathMatches = requestPath == path || requestPath.hasPrefix(path.hasSuffix("/") ? path : path + "/")
            || path == "/"
        return domainMatches && pathMatches
    }
}

/// A small cookie jar over `StoreCookie`, enough for Apple's Store cookies: it
/// takes Set-Cookie from responses on apple.com hosts and sends the matching
/// ones back. Parsing is HTTPCookie's.
struct StoreCookieJar: Sendable, Equatable {
    private(set) var cookies: [StoreCookie]

    init(_ cookies: [StoreCookie] = []) {
        self.cookies = cookies
    }

    mutating func store(_ response: AppStoreHTTPResponse, from url: URL, at date: Date = Date()) {
        guard let host = url.host?.lowercased(), host == "apple.com" || host.hasSuffix(".apple.com"),
              let setCookie = response.header("Set-Cookie") else { return }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": setCookie], for: url) {
            let declared = cookie.domain.lowercased()
            let domain = declared.hasPrefix(".") ? String(declared.dropFirst()) : declared
            let stored = StoreCookie(name: cookie.name, value: cookie.value, domain: domain,
                                     hostOnly: !declared.hasPrefix("."), path: cookie.path.isEmpty ? "/" : cookie.path,
                                     expires: cookie.expiresDate, secure: cookie.isSecure)
            cookies.removeAll { $0.name == stored.name && $0.domain == stored.domain && $0.path == stored.path }
            if stored.expires.map({ $0 > date }) ?? true { cookies.append(stored) }
        }
    }

    func header(for url: URL, at date: Date = Date()) -> String? {
        let matching = cookies.filter { $0.matches(url, at: date) }
        return matching.isEmpty ? nil : matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}
