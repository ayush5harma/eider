import Foundation
@testable import EiderAppStore
import XCTest

final class SignInTests: XCTestCase {
    private func client(_ transport: CannedTransport, proof: (any AppStoreDeviceProof)? = nil) -> AppStoreClient {
        AppStoreClient(transport: transport, guid: "0a:1b:2c:3d:4e:5f", deviceProof: proof, signInRetryDelays: [])
    }

    func testSignInReturnsTheAccountAndKeepsThePasswordOutOfTheSession() async throws {
        let transport = CannedTransport { request in
            if let bag = bagResponse(request) { return bag }
            return plistResponse(signedInBody(), headers: signedInHeaders)
        }
        let account = try await client(transport).signIn(email: "owner@example.com", password: "secret", code: nil)

        XCTAssertEqual(account.email, "owner@example.com")
        XCTAssertEqual(account.name, "Test Owner")
        XCTAssertEqual(account.directoryServicesID, "8123456789")
        XCTAssertEqual(account.storeFront, "143467-2,29")
        XCTAssertEqual(account.countryCode, "IN")
        let session = try StoreSession.decode(account.session)
        XCTAssertEqual(session.passwordToken, "token-abc")
        XCTAssertEqual(session.pod, "25")
        XCTAssertEqual(session.guid, testGUID)
        XCTAssertEqual(Set(session.cookies.map(\.name)), ["mz_at0-8123456789", "itspod"])
        XCTAssertNil(String(data: account.session, encoding: .utf8)?.range(of: "secret"))

        let auth = try XCTUnwrap(transport.requests.first { $0.url.host == "auth.itunes.apple.com" })
        XCTAssertEqual(auth.url.absoluteString, "https://auth.itunes.apple.com/auth/v1/native")
        XCTAssertEqual(auth.method, "POST")
        XCTAssertEqual(auth.headers["Content-Type"], "application/x-apple-plist")
        XCTAssertTrue(auth.headers["User-Agent"]?.hasPrefix("Configurator/2.21") ?? false)
        let sent = body(of: auth)
        XCTAssertEqual(sent["appleId"] as? String, "owner@example.com")
        XCTAssertEqual(sent["password"] as? String, "secret")
        XCTAssertEqual(sent["attempt"] as? String, "1")
        XCTAssertEqual(sent["guid"] as? String, testGUID)
        XCTAssertEqual(sent["why"] as? String, "signIn")
        XCTAssertEqual(sent["rmp"] as? String, "0")
        let bag = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(bag.url.absoluteString, "https://init.itunes.apple.com/bag.xml?ix=6&guid=\(testGUID)")
    }

    func testTwoFactorIsAskedForThenTheCodeIsAppendedToThePassword() async throws {
        let transport = CannedTransport { request in
            if let bag = bagResponse(request) { return bag }
            if (body(of: request)["password"] as? String) == "secret" {
                // A right password on a two-factor account: Apple sends the code to trusted devices.
                return plistResponse(["customerMessage": "MZFinance.BadLogin.Configurator_message"])
            }
            return plistResponse(signedInBody(), headers: signedInHeaders)
        }
        let client = client(transport)
        do {
            _ = try await client.signIn(email: "owner@example.com", password: "secret", code: nil)
            XCTFail("expected a code to be required")
        } catch let error as AppStoreError {
            XCTAssertEqual(error, .twoFactorCodeRequired)
        }
        let account = try await client.signIn(email: "owner@example.com", password: "secret", code: " 123 456 ")
        XCTAssertEqual(account.directoryServicesID, "8123456789")
        let last = try XCTUnwrap(transport.requests.last { $0.url.host == "auth.itunes.apple.com" })
        XCTAssertEqual(body(of: last)["password"] as? String, "secret123456")
    }

    func testAnEmptyDialogDoesNotHideTheTwoFactorAnswer() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? plistResponse(["customerMessage": "MZFinance.BadLogin.Configurator_message",
                                                   "dialog": ["m-allowed": false]])
        }
        await assertThrows(.twoFactorCodeRequired) {
            _ = try await self.client(transport).signIn(email: "owner@example.com", password: "secret", code: nil)
        }
    }

    func testOnlyRedirectStatusesAreFollowed() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? AppStoreHTTPResponse(statusCode: 303, headers: [
                "Location": "https://p25-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate",
            ])
        }
        await assertThrows(.server("Apple redirected the sign-in somewhere Eider does not send passwords.")) {
            _ = try await self.client(transport).signIn(email: "owner@example.com", password: "secret", code: nil)
        }
        XCTAssertEqual(transport.requests.filter { $0.method == "POST" }.count, 1)
    }

    func testAStaleCodeIsReportedAsInvalid() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? plistResponse(["customerMessage": "MZFinance.BadLogin.Configurator_message"])
        }
        await assertThrows(.invalidCredentials("Apple did not accept the code. Ask for a new one and try again.")) {
            _ = try await self.client(transport).signIn(email: "owner@example.com", password: "secret", code: "000000")
        }
    }

    func testACodeMustBeSixDigits() async throws {
        let transport = CannedTransport { _ in XCTFail("no request expected"); return plistResponse([:]) }
        await assertThrows(.invalidCredentials("The code from your trusted device has six digits.")) {
            _ = try await self.client(transport).signIn(email: "owner@example.com", password: "secret", code: "12ab")
        }
    }

    func testABadPasswordIsTriedTwiceThenReported() async throws {
        let message = "Your Apple ID or password was entered incorrectly."
        let transport = CannedTransport { request in
            bagResponse(request) ?? plistResponse(["failureType": "-5000", "customerMessage": message])
        }
        await assertThrows(.invalidCredentials(message)) {
            _ = try await self.client(transport).signIn(email: "owner@example.com", password: "wrong", code: nil)
        }
        let attempts = transport.requests.filter { $0.url.host == "auth.itunes.apple.com" }
            .map { body(of: $0)["attempt"] as? String }
        XCTAssertEqual(attempts, ["1", "2"])
    }

    func testAPodRedirectKeepsTheBodyAndAnUnknownHostIsRefused() async throws {
        let transport = CannedTransport { request in
            if let bag = bagResponse(request) { return bag }
            if request.url.host == "auth.itunes.apple.com" {
                return AppStoreHTTPResponse(statusCode: 307, headers: [
                    "Location": "https://p25-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate",
                ])
            }
            return plistResponse(signedInBody(), headers: signedInHeaders)
        }
        _ = try await client(transport).signIn(email: "owner@example.com", password: "secret", code: nil)
        let posts = transport.requests.filter { $0.method == "POST" }
        XCTAssertEqual(posts.map(\.url.host), ["auth.itunes.apple.com", "p25-buy.itunes.apple.com"])
        XCTAssertEqual(posts[0].body, posts[1].body)

        let evil = CannedTransport { request in
            bagResponse(request) ?? AppStoreHTTPResponse(statusCode: 302, headers: ["Location": "https://example.com/steal"])
        }
        await assertThrows(.server("Apple redirected the sign-in somewhere Eider does not send passwords.")) {
            _ = try await self.client(evil).signIn(email: "owner@example.com", password: "secret", code: nil)
        }
    }

    func testAnAMDActionIsADeviceProofDemand() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? plistResponse(["customerMessage": "AMD-Action::SP"],
                                                  headers: ["X-Apple-AMD-Action": "SP"])
        }
        do {
            _ = try await client(transport).signIn(email: "owner@example.com", password: "secret", code: nil)
            XCTFail("expected a device proof demand")
        } catch AppStoreError.deviceProofRequired(let detail) {
            XCTAssertTrue(detail.contains("AMD action SP"), detail)
        }
    }

    func testAnEmptyAnswerWithoutAProofEndsTheSignInAtOnce() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? AppStoreHTTPResponse(statusCode: 204)
        }
        let client = AppStoreClient(transport: transport, guid: testGUID, deviceProof: nil,
                                    signInRetryDelays: [.seconds(60)])
        do {
            _ = try await client.signIn(email: "owner@example.com", password: "secret", code: nil)
            XCTFail("expected a device proof demand")
        } catch AppStoreError.deviceProofRequired(let detail) {
            XCTAssertTrue(detail.contains("HTTP 204"), detail)
        }
        XCTAssertEqual(transport.requests.filter { $0.method == "POST" }.count, 1)
    }

    func testAProofIsAddedAndEmptyAnswersAreRetried() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? AppStoreHTTPResponse(statusCode: 204)
        }
        let client = AppStoreClient(transport: transport, guid: testGUID, deviceProof: FakeProof(),
                                    signInRetryDelays: [.milliseconds(1), .milliseconds(1)])
        await assertThrows(.server("Apple gave no usable sign-in answer (HTTP 204, HTTP 204, HTTP 204). "
            + "Try again later or from another network.")) {
            _ = try await client.signIn(email: "owner@example.com", password: "secret", code: nil)
        }
        let posts = transport.requests.filter { $0.method == "POST" }
        XCTAssertEqual(posts.count, 3)
        XCTAssertEqual(posts.first?.headers["X-Apple-ActionSignature"], "c2lnbmF0dXJl")
        XCTAssertEqual(posts.first?.headers["X-Apple-AMD"], "proof-signIn")
    }

    func testTheDSIDComesFromTheCookieWhenTheBodyLeavesItOut() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? plistResponse(signedInBody(dsid: nil), headers: signedInHeaders)
        }
        let account = try await client(transport).signIn(email: "owner@example.com", password: "secret", code: nil)
        XCTAssertEqual(account.directoryServicesID, "8123456789")
    }

    func testAnAccountDialogIsShownAsTheError() async throws {
        let transport = CannedTransport { request in
            bagResponse(request) ?? plistResponse(["dialog": [
                "message": "This Apple Account has been locked for security reasons.",
                "explanation": "Unlock it at iforgot.",
                "okButtonString": "Unlock",
                "okButtonAction": ["kind": "OpenURL", "url": "https://iforgot.apple.com/"],
            ]])
        }
        await assertThrows(.server("This Apple Account has been locked for security reasons.: Unlock it at iforgot. "
            + "(Unlock: https://iforgot.apple.com/)")) {
            _ = try await self.client(transport).signIn(email: "owner@example.com", password: "secret", code: nil)
        }
    }

    func testPhoneNumberAccountsGetTheirStorefrontHint() async throws {
        XCTAssertEqual(AppStoreClient.phoneNumberCountry("+91 98765 43210"), "IN")
        XCTAssertEqual(AppStoreClient.phoneNumberCountry("09876543210"), "IN")
        XCTAssertEqual(AppStoreClient.phoneNumberCountry("+86 138 0013 8000"), "CN")
        XCTAssertNil(AppStoreClient.phoneNumberCountry("owner@example.com"))
        XCTAssertNil(AppStoreClient.phoneNumberCountry("+1 415 555 0100"))

        let transport = CannedTransport { request in
            bagResponse(request) ?? plistResponse(signedInBody(), headers: signedInHeaders)
        }
        _ = try await client(transport).signIn(email: "+919876543210", password: "secret", code: nil)
        let auth = try XCTUnwrap(transport.requests.first { $0.url.host == "auth.itunes.apple.com" })
        XCTAssertEqual(auth.headers["X-Apple-Store-Front"], "143467")
    }

    func testTheBagOnlyAcceptsApplesSignInEndpoints() {
        XCTAssertEqual(StoreBag.authEndpoint("https://auth.itunes.apple.com/auth/v1/native")?.absoluteString,
                       "https://auth.itunes.apple.com/auth/v1/native")
        XCTAssertEqual(StoreBag.authEndpoint("https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate")?
            .absoluteString, "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/")
        XCTAssertNotNil(StoreBag.authEndpoint("https://p71-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate"))
        XCTAssertNil(StoreBag.authEndpoint("http://auth.itunes.apple.com/auth/v1/native"))
        XCTAssertNil(StoreBag.authEndpoint("https://auth.itunes.apple.com.evil.example/auth/v1/native"))
        XCTAssertNil(StoreBag.authEndpoint("https://auth.itunes.apple.com/other"))
    }
}

func assertThrows(_ expected: AppStoreError, file: StaticString = #filePath, line: UInt = #line,
                  _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("expected \(expected)", file: file, line: line)
    } catch let error as AppStoreError {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("expected \(expected), got \(error)", file: file, line: line)
    }
}
