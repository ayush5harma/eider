import Foundation
@testable import EiderAppStore
import XCTest

/// Answers URLSession requests in-process, so the real transport is exercised
/// without a network (which the test runner cannot reach on the owner's Mac).
final class StubURLProtocol: URLProtocol {
    struct Reply {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
        var redirectTo: URL?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) private static var seenRequests: [URLRequest] = []

    static func answer(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock()
        self.handler = handler
        seenRequests = []
        lock.unlock()
    }

    static var seen: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return seenRequests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.lock()
        Self.seenRequests.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        guard let url = request.url, let reply = handler?(request),
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                             headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        if let target = reply.redirectTo {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TransportTests: XCTestCase {
    private let full = Data((0..<100).map { UInt8($0) })
    private let url = URL(string: "https://iosapps.itunes.apple.com/test.ipa")!

    private func transport() -> URLSessionAppStoreTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSessionAppStoreTransport(configuration: configuration)
    }

    private func partialFile(_ contents: Data?) throws -> URL {
        let file = try temporaryDirectory().appendingPathComponent("app.ipa.part")
        if let contents { try contents.write(to: file) }
        return file
    }

    func testSendDoesNotFollowARedirect() async throws {
        StubURLProtocol.answer { _ in
            .init(status: 307, headers: ["Location": "https://example.com/steal"],
                  redirectTo: URL(string: "https://example.com/steal"))
        }
        let response = try await transport().send(AppStoreHTTPRequest(
            method: "POST", url: URL(string: "https://auth.itunes.apple.com/auth/v1/native")!, body: Data("x".utf8)))
        XCTAssertEqual(response.statusCode, 307)
        XCTAssertEqual(StubURLProtocol.seen.compactMap(\.url?.host), ["auth.itunes.apple.com"])
    }

    func testABoundedSendRefusesAnIgnoredRangeAndALongBody() async throws {
        StubURLProtocol.answer { _ in .init(status: 200, headers: ["Content-Length": "100"], body: self.full) }
        do {
            _ = try await transport().send(AppStoreHTTPRequest(url: url), expectingStatus: 206, maxBodyBytes: 1000)
            XCTFail("a 200 to a range request must be refused")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        }

        StubURLProtocol.answer { _ in .init(status: 206, body: self.full) }
        do {
            _ = try await transport().send(AppStoreHTTPRequest(url: url), expectingStatus: 206, maxBodyBytes: 10)
            XCTFail("a body past the limit must be refused")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .dataLengthExceedsMaximum)
        }

        StubURLProtocol.answer { _ in .init(status: 206, headers: ["Content-Range": "bytes 0-9/100"], body: self.full.prefix(10)) }
        let response = try await transport().send(AppStoreHTTPRequest(url: url), expectingStatus: 206, maxBodyBytes: 10)
        XCTAssertEqual(response.body, full.prefix(10))
    }

    func testADownloadWritesTheBodyAndReportsProgress() async throws {
        StubURLProtocol.answer { _ in .init(status: 200, headers: ["Content-Length": "100"], body: self.full) }
        let file = try partialFile(nil)
        let received = Received()
        try await transport().download(AppStoreHTTPRequest(url: url), to: file) { received.add($0, $1) }
        XCTAssertEqual(try Data(contentsOf: file), full)
        XCTAssertEqual(received.last?.0, 100)
        XCTAssertEqual(received.last?.1, 100)
        XCTAssertEqual(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "Accept-Encoding"), "identity")
        XCTAssertNil(StubURLProtocol.seen.first?.value(forHTTPHeaderField: "Range"))
    }

    func testADownloadResumesFromThePartialFile() async throws {
        StubURLProtocol.answer { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=40-")
            return .init(status: 206, headers: ["Content-Range": "bytes 40-99/100", "Content-Length": "60"],
                         body: self.full.suffix(60))
        }
        let file = try partialFile(full.prefix(40))
        try await transport().download(AppStoreHTTPRequest(url: url), to: file) { _, _ in }
        XCTAssertEqual(try Data(contentsOf: file), full)
    }

    func testADownloadStartsOverWhenTheServerSendsEverything() async throws {
        StubURLProtocol.answer { _ in .init(status: 200, headers: ["Content-Length": "100"], body: self.full) }
        let file = try partialFile(Data(repeating: 0xEE, count: 40))
        try await transport().download(AppStoreHTTPRequest(url: url), to: file) { _, _ in }
        XCTAssertEqual(try Data(contentsOf: file), full)
    }

    func testAFinishedFileIsKeptAndALongerOneStartsOver() async throws {
        StubURLProtocol.answer { _ in .init(status: 416, headers: ["Content-Range": "bytes */100"]) }
        let finished = try partialFile(full)
        try await transport().download(AppStoreHTTPRequest(url: url), to: finished) { _, _ in }
        XCTAssertEqual(try Data(contentsOf: finished), full)

        StubURLProtocol.answer { request in
            request.value(forHTTPHeaderField: "Range") == nil
                ? .init(status: 200, headers: ["Content-Length": "100"], body: self.full)
                : .init(status: 416, headers: ["Content-Range": "bytes */100"])
        }
        let longer = try partialFile(full + Data(repeating: 1, count: 20))
        try await transport().download(AppStoreHTTPRequest(url: url), to: longer) { _, _ in }
        XCTAssertEqual(try Data(contentsOf: longer), full)
        XCTAssertEqual(StubURLProtocol.seen.count, 2)
    }

    func testAShortBodyIsAnError() async throws {
        StubURLProtocol.answer { _ in .init(status: 200, headers: ["Content-Length": "100"], body: self.full.prefix(50)) }
        let file = try partialFile(nil)
        do {
            try await transport().download(AppStoreHTTPRequest(url: url), to: file) { _, _ in }
            XCTFail("a short body must not pass as complete")
        } catch {
            XCTAssertNotNil(error as? URLError)
        }
    }

    func testRequestsPrintWithoutSecrets() throws {
        let request = AppStoreHTTPRequest(method: "POST", url: URL(string: "https://p25-buy.itunes.apple.com/x?guid=1")!,
                                          headers: ["X-Token": "token-abc", "Cookie": "mz_at0-1=secret"],
                                          body: Data("password=hunter2".utf8))
        for text in [String(describing: request), String(reflecting: request), "\(request)",
                     String(describing: Mirror(reflecting: request).children.map(\.value))] {
            XCTAssertFalse(text.contains("token-abc"), text)
            XCTAssertFalse(text.contains("secret"), text)
            XCTAssertFalse(text.contains("hunter2"), text)
        }
        let session = StoreSession(passwordToken: "token-abc", pod: "25", guid: testGUID, cookies: [
            StoreCookie(name: "a", value: "secret", domain: "apple.com", hostOnly: false, path: "/", expires: nil,
                        secure: true),
        ])
        XCTAssertFalse(String(reflecting: session).contains("token-abc"))
        XCTAssertFalse(String(describing: session).contains("secret"))
    }
}
