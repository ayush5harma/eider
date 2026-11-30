import Foundation
@testable import EiderAppStore
import ZIPFoundation

// Canned Store responses, shaped like the ones ipatool's tests model
// (pkg/appstore/*_test.go) and the live bag measured on 2026-11-30.

let testGUID = "0A1B2C3D4E5F"

/// Answers requests with a handler and records them. `download` serves `packageBytes`.
final class CannedTransport: AppStoreTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (AppStoreHTTPRequest) throws -> AppStoreHTTPResponse
    private var recorded: [AppStoreHTTPRequest] = []
    private var downloads: [AppStoreHTTPRequest] = []
    var packageBytes = Data()

    init(_ handler: @escaping (AppStoreHTTPRequest) throws -> AppStoreHTTPResponse) {
        self.handler = handler
    }

    var requests: [AppStoreHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    var downloadRequests: [AppStoreHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return downloads
    }

    func send(_ request: AppStoreHTTPRequest) async throws -> AppStoreHTTPResponse {
        lock.lock()
        recorded.append(request)
        let handler = self.handler
        lock.unlock()
        return try handler(request)
    }

    func download(_ request: AppStoreHTTPRequest, to file: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        lock.lock()
        downloads.append(request)
        let bytes = packageBytes
        lock.unlock()
        try bytes.write(to: file)
        progress(Int64(bytes.count), Int64(bytes.count))
    }
}

/// Adds fixed headers, as a device proof would.
struct FakeProof: AppStoreDeviceProof {
    func headers(for request: AppStoreHTTPRequest, purpose: AppStoreProofPurpose,
                 guid: String) async throws -> [String: String] {
        ["X-Apple-ActionSignature": "c2lnbmF0dXJl", "X-Apple-AMD": "proof-\(purpose)"]
    }
}

func plist(_ values: [String: Any]) -> Data {
    (try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)) ?? Data()
}

func plistResponse(_ values: [String: Any], status: Int = 200, headers: [String: String] = [:]) -> AppStoreHTTPResponse {
    AppStoreHTTPResponse(statusCode: status, headers: headers.merging(["Content-Type": "text/xml"]) { a, _ in a },
                         body: plist(values))
}

func body(of request: AppStoreHTTPRequest) -> [String: Any] {
    guard let data = request.body,
          let object = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        return [:]
    }
    return object
}

/// The live bag's shape (flat, no urlBag), with the storefront lookups it answers.
func bagResponse(_ request: AppStoreHTTPRequest) -> AppStoreHTTPResponse? {
    guard request.url.host == "init.itunes.apple.com" else { return nil }
    var values: [String: Any] = [
        "authenticateAccount": "https://auth.itunes.apple.com/auth/v1/native",
        "volumeStoreDownloadProduct": "https://downloaddispatch.itunes.apple.com/WebObjects/DownloadDispatch.woa/wa/ent/download",
        "redownloadProduct": "https://downloaddispatch.itunes.apple.com/r/redownload",
        "updateProduct": "https://downloaddispatch.itunes.apple.com/up/updateProduct",
        "sign-sap-version": "200",
        "storeFrontId": "143441",
        "currentStorefrontCountryCodeISO2A": "US",
    ]
    let storeFront = request.headers["X-Apple-Store-Front"]
    if storeFront?.hasPrefix("143467") == true || request.url.query?.contains("cc=IN") == true {
        values["storeFrontId"] = "143467"
        values["currentStorefrontCountryCodeISO2A"] = "IN"
    }
    return plistResponse(values)
}

let signedInHeaders = [
    "pod": "25",
    "X-Set-Apple-Store-Front": "143467-2,29",
    "Set-Cookie": "mz_at0-8123456789=AwQAAAEB; Domain=.apple.com; Path=/; Secure, itspod=25; Domain=.apple.com; Path=/",
]

func signedInBody(dsid: Any? = 8_123_456_789) -> [String: Any] {
    var values: [String: Any] = [
        "passwordToken": "token-abc",
        "accountInfo": ["appleId": "owner@example.com", "address": ["firstName": "Test", "lastName": "Owner"]],
    ]
    if let dsid { values["dsPersonId"] = dsid }
    return values
}

func testAccount(pod: String? = "25") throws -> AppStoreAccount {
    let session = StoreSession(passwordToken: "token-abc", pod: pod, guid: testGUID, cookies: [
        StoreCookie(name: "mz_at0-8123456789", value: "AwQAAAEB", domain: "apple.com", hostOnly: false, path: "/",
                    expires: nil, secure: true),
    ])
    return AppStoreAccount(email: "owner@example.com", name: "Test Owner", directoryServicesID: "8123456789",
                           storeFront: "143467-2,29", countryCode: "IN", session: try session.encoded())
}

let freeApp = AppStoreApp(id: 6_448_311_069, bundleID: "com.example.test", name: "Test", price: 0)
let paidApp = AppStoreApp(id: 284_882_215, bundleID: "com.example.paid", name: "Paid", price: 4.99)

/// A download-product answer's item, as Apple sends it.
func downloadItem(for app: AppStoreApp = freeApp, version: String = "876660716",
                  versions: [Any] = [876_660_700, 876_660_710, 876_660_716],
                  sinfs: [[String: Any]] = [["id": 0, "sinf": Data("sinf-bytes".utf8)]]) -> [String: Any] {
    [
        "URL": "https://iosapps.itunes.apple.com/itunes-assets/test/app.ipa?accessKey=abc",
        "md5": "0123456789abcdef0123456789abcdef",
        "sinfs": sinfs,
        "metadata": [
            "itemId": NSNumber(value: app.id),
            "itemName": app.name,
            "softwareVersionBundleId": app.bundleID,
            "bundleShortVersionString": "2.0",
            "softwareVersionExternalIdentifier": NSNumber(value: Int64(version) ?? 0),
            "softwareVersionExternalIdentifiers": versions,
            "releaseDate": "2026-11-01T00:00:00Z",
        ] as [String: Any],
    ]
}

/// A small IPA: Payload/Test.app/Info.plist and a fake executable, optionally
/// with SC_Info/Manifest.plist.
func makeIPA(at url: URL, info: [String: Any]? = nil, sinfPaths: [String]? = nil) throws {
    try? FileManager.default.removeItem(at: url)
    let archive = try Archive(url: url, accessMode: .create)
    let infoPlist = info ?? ["CFBundleIdentifier": "com.example.test", "CFBundleExecutable": "Test",
                             "CFBundleShortVersionString": "2.0", "CFBundleSupportedPlatforms": ["iPhoneOS"],
                             "releaseDate": "2026-11-01T00:00:00Z"]
    var files: [(String, Data)] = [
        ("Payload/Test.app/Info.plist", plist(infoPlist)),
        ("Payload/Test.app/Test", Data(repeating: 0xCF, count: 4096)),
        ("Payload/Test.app/PlugIns/Widget.appex/Info.plist", plist(["CFBundleExecutable": "Widget"])),
    ]
    if let sinfPaths { files.append(("Payload/Test.app/SC_Info/Manifest.plist", plist(["SinfPaths": sinfPaths]))) }
    for (path, data) in files {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                             compressionMethod: .deflate) { position, size in
            data.subdata(in: Int(position)..<min(Int(position) + size, data.count))
        }
    }
}

func entryData(_ path: String, in url: URL) throws -> Data? {
    let archive = try Archive(url: url, accessMode: .read)
    guard let entry = archive[path] else { return nil }
    var data = Data()
    _ = try archive.extract(entry) { data.append($0) }
    return data
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("EiderAppStoreTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Serves byte ranges of `bytes` the way Apple's package host does.
func rangeResponse(_ request: AppStoreHTTPRequest, bytes: Data) -> AppStoreHTTPResponse {
    guard let header = request.headers["Range"], header.hasPrefix("bytes=") else {
        return AppStoreHTTPResponse(statusCode: 200, body: bytes)
    }
    let spec = header.dropFirst("bytes=".count)
    let total = bytes.count
    var start: Int
    var end: Int
    if spec.hasPrefix("-") {
        let length = Int(spec.dropFirst()) ?? 0
        start = max(0, total - length)
        end = total - 1
    } else {
        let parts = spec.split(separator: "-")
        start = Int(parts[0]) ?? 0
        end = parts.count > 1 ? min(Int(parts[1]) ?? total - 1, total - 1) : total - 1
    }
    start = min(start, total)
    end = max(end, start - 1)
    return AppStoreHTTPResponse(statusCode: 206, headers: ["Content-Range": "bytes \(start)-\(end)/\(total)"],
                                body: bytes.subdata(in: start..<end + 1))
}
