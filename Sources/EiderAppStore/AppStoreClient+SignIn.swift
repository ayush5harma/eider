import Foundation

// Sign-in, ported from ipatool's appstore_login.go and appstore_login_storefront.go
// (majd/ipatool, MIT, 3b02b4c). The request body and the order Apple's answers
// are read in follow upstream; the anisette and AMD steps of nativeLogin are
// the device proof's job (AppStoreDeviceProof).

extension AppStoreClient {
    public func signIn(email: String, password: String, code: String?) async throws -> AppStoreAccount {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !password.isEmpty else {
            throw AppStoreError.invalidCredentials("Enter the Apple Account's email or phone number and its password.")
        }
        let code = try Self.normalizedCode(code)
        let guid = try validGUID()
        guard let endpoint = try await bag(guid: guid).authEndpoint else {
            throw AppStoreError.server("Apple's URL bag lists no sign-in address Eider accepts.")
        }

        var headers = ["Content-Type": Store.plistContentType, "User-Agent": Store.userAgent]
        // Phone-number accounts in mainland China and India need their storefront
        // as a routing hint (ipatool 2.7.0); the Apple ID itself is sent unchanged.
        if let country = Self.phoneNumberCountry(email), let storefront = try? await storefrontID(forCountry: country) {
            headers["X-Apple-Store-Front"] = storefront
        }

        var jar = StoreCookieJar()
        var url = endpoint
        var attempt = 1
        var redirects = 0
        while true {
            let body = try Plist.xml(["appleId": email, "attempt": String(attempt), "guid": guid,
                                      "password": password + (code ?? ""), "rmp": "0", "why": "signIn"])
            var request = AppStoreHTTPRequest(method: "POST", url: url, headers: headers, body: body)
            if let cookie = jar.header(for: url) { request.headers["Cookie"] = cookie }
            request = try await withProof(request, purpose: .signIn, guid: guid)
            let response = try await sendSignIn(request)
            jar.store(response, from: url)

            switch try Self.readSignIn(response, attempt: attempt, codeGiven: code != nil, from: url) {
            case .redirect(let next):
                guard redirects < Store.maxRedirects else {
                    throw AppStoreError.server("Apple redirected the sign-in too many times.")
                }
                // A pod redirect is the same try: same body, same attempt number.
                redirects += 1
                url = next
            case .tryAgain:
                attempt += 1
            case .signedIn(let result):
                return try await account(from: result, response: response, email: email, guid: guid, jar: jar)
            }
        }
    }

    enum SignInStep {
        case redirect(URL)
        case tryAgain
        case signedIn(SignInResult)
    }

    struct SignInResult {
        var passwordToken: String
        var dsid: String?
        var appleID: String?
        var name: String
    }

    /// One sign-in request with ipatool's handling of Apple's empty answers: 204,
    /// 403, 404, 429 and 5xx are tried again (three tries, Retry-After honoured up
    /// to 30 s). Without a device proof, 204, 403, 404 and a 3xx without Location
    /// are what an unproven request gets (ipatool #642), so they end the sign-in at once.
    func sendSignIn(_ request: AppStoreHTTPRequest) async throws -> AppStoreHTTPResponse {
        var statuses: [Int] = []
        while true {
            let response = try await send(request)
            let status = response.statusCode
            let missingLocation = (300..<400).contains(status) && (response.header("Location") ?? "").isEmpty
            let retryable = [204, 403, 404, 429].contains(status) || (500..<600).contains(status)
            if Self.proofDemand(response, PlistDictionary(data: response.body)) != nil
                || (!retryable && !missingLocation) {
                return response
            }
            statuses.append(status)
            let list = statuses.map { "HTTP \($0)" }.joined(separator: ", ")
            if deviceProof == nil, [204, 403, 404].contains(status) || missingLocation {
                throw Self.deviceProofRequired("the sign-in got \(list) and no account data")
            }
            guard retryable, statuses.count <= signInRetryDelays.count else {
                throw AppStoreError.server("Apple gave no usable sign-in answer (\(list)). "
                    + "Try again later or from another network.")
            }
            var delay = signInRetryDelays[statuses.count - 1]
            if let retryAfter = Self.retryAfter(response.header("Retry-After")) {
                guard retryAfter <= .seconds(30) else {
                    throw AppStoreError.server("Apple asked to wait before signing in again. Try again later.")
                }
                delay = max(retryAfter, .seconds(1))
            }
            try await Task.sleep(for: delay)
        }
    }

    static func readSignIn(_ response: AppStoreHTTPResponse, attempt: Int, codeGiven: Bool,
                           from endpoint: URL) throws -> SignInStep {
        let plist = PlistDictionary(data: response.body)
        if let demand = proofDemand(response, plist) { throw deviceProofRequired(demand) }
        if let plist, let dialog = dialogMessage(plist) { throw AppStoreError.server(dialog) }

        if (300..<400).contains(response.statusCode) {
            // Only the statuses ipatool treats as a sign-in redirect (http.IsAuthenticationRedirect).
            guard [301, 302, 307, 308].contains(response.statusCode), let location = response.header("Location"), !location.isEmpty,
                  let next = URL(string: location.trimmingCharacters(in: .whitespaces), relativeTo: endpoint)?
                    .absoluteURL,
                  let allowed = StoreBag.authEndpoint(next.absoluteString) else {
                throw AppStoreError.server("Apple redirected the sign-in somewhere Eider does not send passwords.")
            }
            return .redirect(allowed)
        }
        guard let plist else {
            throw AppStoreError.server("Apple's sign-in answer was unreadable (HTTP \(response.statusCode)).")
        }
        let failure = plist.string("failureType")
        let message = plist.string("customerMessage")

        // Apple answers the first try of a correct password with -5000 often enough
        // that ipatool always tries a second time before believing it.
        if attempt == 1, failure == FailureType.invalidCredentials { return .tryAgain }
        if failure == nil, message == CustomerMessage.badLogin {
            if codeGiven {
                throw AppStoreError.invalidCredentials("Apple did not accept the code. Ask for a new one and try again.")
            }
            throw AppStoreError.twoFactorCodeRequired
        }
        if failure == nil, message == CustomerMessage.accountDisabled {
            throw AppStoreError.invalidCredentials("This Apple Account is disabled.")
        }
        if let failure {
            if failure == FailureType.invalidCredentials {
                throw AppStoreError.invalidCredentials(message ?? "The Apple Account or password is not right.")
            }
            throw AppStoreError.server(message ?? "Apple refused the sign-in (failure \(failure)).")
        }
        guard response.statusCode == 200, let token = plist.string("passwordToken") else {
            throw AppStoreError.server("Apple gave no usable sign-in answer (HTTP \(response.statusCode)). "
                + "Try again later or from another network.")
        }
        let account = plist.dictionary("accountInfo")
        let address = account?.dictionary("address")
        let name = [address?.string("firstName"), address?.string("lastName")].compactMap { $0 }.joined(separator: " ")
        return .signedIn(SignInResult(passwordToken: token, dsid: plist.string("dsPersonId"),
                                      appleID: account?.string("appleId"), name: name))
    }

    private func account(from result: SignInResult, response: AppStoreHTTPResponse, email: String, guid: String,
                         jar: StoreCookieJar) async throws -> AppStoreAccount {
        // Since November 2026 the native endpoint can leave dsPersonId out; the DSID
        // is then in X-Dsid or the mz_at0-<DSID> cookie name (ipatool #642).
        guard let dsid = result.dsid ?? response.header("X-Dsid")?.trimmingCharacters(in: .whitespaces)
                ?? Self.dsidFromCookies(response.header("Set-Cookie")) else {
            throw AppStoreError.server("Apple's sign-in answer had no account id.")
        }
        // X-Set-Apple-Store-Front is the account's storefront; the request echo is a fallback.
        guard let storeFront = (response.header("X-Set-Apple-Store-Front")
                ?? response.header("X-Apple-Request-Store-Front"))?.trimmingCharacters(in: .whitespaces),
              !storeFront.isEmpty else {
            throw AppStoreError.server("Apple's sign-in answer had no storefront.")
        }
        let country = try await countryCode(forStoreFront: storeFront)
        let session = StoreSession(passwordToken: result.passwordToken, pod: response.header("pod"), guid: guid,
                                   cookies: jar.cookies)
        let appleID = result.appleID ?? email
        return AppStoreAccount(email: appleID, name: result.name.isEmpty ? appleID : result.name,
                               directoryServicesID: dsid, storeFront: storeFront, countryCode: country,
                               session: try session.encoded())
    }

    /// A dialog Apple shows before sign-in can go on (a locked account, new terms),
    /// as one line, with its link when it is an https apple.com page.
    static func dialogMessage(_ plist: PlistDictionary) -> String? {
        guard let dialog = plist.dictionary("dialog") else { return nil }
        let action = dialog.dictionary("okButtonAction")
        // Apple can attach an empty dialog (or one with only button metadata) to the
        // two-factor and -5000 answers; like ipatool, only a dialog with text or an
        // action counts, so those answers are still read as what they are.
        let shown = [dialog.string("message"), dialog.string("explanation"), dialog.string("okButtonString"),
                     dialog.string("cancelButtonString"), action?.string("kind"), action?.string("url")]
        guard shown.contains(where: { $0 != nil }) else { return nil }
        let message = dialog.string("message") ?? plist.string("customerMessage")
        let explanation = dialog.string("explanation")
        var link: String?
        if action?.string("kind")?.lowercased() == "openurl", let address = action?.string("url"),
           let url = URL(string: address), url.scheme == "https", let host = url.host?.lowercased(),
           host == "apple.com" || host.hasSuffix(".apple.com") {
            link = url.absoluteString
        }
        guard message != nil || explanation != nil || link != nil else { return nil }
        var parts = [message, explanation == message ? nil : explanation].compactMap { $0 }
        if parts.isEmpty { parts = ["Apple wants something done before sign-in can go on"] }
        var text = parts.joined(separator: ": ")
        if let link { text += " (\(dialog.string("okButtonString") ?? "Continue"): \(link))" }
        return text
    }

    static func dsidFromCookies(_ header: String?) -> String? {
        guard let header else { return nil }
        for prefix in ["mz_at0-", "mz_at_ssl-"] {
            var rest = Substring(header)
            while let range = rest.range(of: prefix) {
                let atBoundary = range.lowerBound == header.startIndex
                    || [" ", ","].contains(header[header.index(before: range.lowerBound)])
                let digits = rest[range.upperBound...].prefix { $0.isNumber }
                if atBoundary, !digits.isEmpty, rest[range.upperBound...].dropFirst(digits.count).first == "=" {
                    return String(digits)
                }
                rest = rest[range.upperBound...]
            }
        }
        return nil
    }

    /// Six digits, spaces allowed; nil when there is no code.
    static func normalizedCode(_ code: String?) throws -> String? {
        guard let code else { return nil }
        let digits = code.filter { !$0.isWhitespace }
        if digits.isEmpty { return nil }
        guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw AppStoreError.invalidCredentials("The code from your trusted device has six digits.")
        }
        return digits
    }

    static func retryAfter(_ value: String?, now: Date = Date()) -> Duration? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Int(value), seconds >= 0 { return .seconds(seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return .seconds(max(0, date.timeIntervalSince(now)))
    }

    /// The storefront routing hint for phone-number Apple Accounts: "CN" for
    /// mainland China mobile numbers, "IN" for Indian ones, nil otherwise.
    static func phoneNumberCountry(_ appleID: String) -> String? {
        var number = appleID.trimmingCharacters(in: .whitespaces).filter { $0 != " " && $0 != "-" }
        var international = false
        if number.hasPrefix("+") {
            international = true
            number.removeFirst()
        } else if number.hasPrefix("00") {
            international = true
            number.removeFirst(2)
        }
        guard !number.isEmpty, number.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        // Check the full length first: a local Indian number can itself start with 91.
        if number.count == 13, number.hasPrefix("861") { return "CN" }
        if number.count == 12, number.hasPrefix("91") {
            number.removeFirst(2)
        } else if international {
            return nil
        }
        if number.count == 11, number.first == "1" { return "CN" }
        if !international, number.count == 11, number.first == "0" { number.removeFirst() }
        if number.count == 10, let first = number.first, ("6"..."9").contains(first) { return "IN" }
        return nil
    }
}
