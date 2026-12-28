@testable import EiderCore
import Foundation
import XCTest

/// The app's stores as the importer sees them. Sources go through the real
/// `SourceStore` (with a canned fetch); the Keychain-backed stores are held in
/// memory. Certificate bytes are made up here: opening a real .p12 is the
/// signer's job, tested in EiderSignTests.
private actor FakeTarget: SetupTarget {
    struct Refusal: LocalizedError {
        let errorDescription: String?
    }

    let sourceStore: SourceStore
    var stored: [SetupStoredCertificate] = []
    var defaultID: UUID?
    var pairing: Data?
    var pairingWrites = 0
    var records: [String: SetupAppRecord] = [:]
    var recordWrites = 0
    /// What the signer would refuse, keyed by the .p12's text.
    var refusals: [String: String] = [:]

    init(paths: EiderPaths) {
        sourceStore = SourceStore(paths: paths) { url in
            if url.host == "down.example.com" { throw CatalogFailure.fetchFailed("offline") }
            return Data(#"{"name":"S","apps":[{"name":"Example","bundleIdentifier":"com.example.app","version":"2.0","downloadURL":"https://example.com/a.ipa"}]}"#.utf8)
        }
    }

    func refuse(_ p12: String, _ reason: String) { refusals[p12] = reason }
    func set(_ record: SetupAppRecord) { records[record.bundleID] = record }

    func sourceURLs() async throws -> [URL] { try await sourceStore.sources.map(\.url) }
    func addSource(_ url: URL) async throws { try await sourceStore.add(url: url) }
    func certificates() -> [SetupStoredCertificate] { stored }

    func identity(of certificate: SetupFile.Certificate) throws -> SetupCertificateIdentity {
        let name = String(decoding: certificate.p12, as: UTF8.self)
        if let reason = refusals[name] { throw Refusal(errorDescription: reason) }
        return SetupCertificateIdentity(
            commonName: name, expires: Date(timeIntervalSince1970: 2_000_000_000),
            profileUUID: String(decoding: certificate.provision, as: UTF8.self))
    }

    func addCertificate(_ certificate: SetupFile.Certificate) throws -> SetupStoredCertificate {
        let identity = try identity(of: certificate)
        let new = SetupStoredCertificate(id: UUID(), name: identity.commonName, identity: identity)
        stored.append(new)
        if defaultID == nil { defaultID = new.id }
        return new
    }

    func makeDefaultCertificate(_ id: UUID) { defaultID = id }
    func pairingFile() -> Data? { pairing }

    func storePairingFile(_ data: Data) throws {
        if let reason = refusals["pairing"] { throw Refusal(errorDescription: reason) }
        pairing = data
        pairingWrites += 1
    }

    func appRecord(bundleID: String) -> SetupAppRecord? { records[bundleID] }

    func saveAppRecord(_ record: SetupAppRecord) {
        records[record.bundleID] = record
        recordWrites += 1
    }

    var isUntouched: Bool {
        get async throws {
            let sources = try await sourceURLs()
            return sources.isEmpty && stored.isEmpty && pairing == nil && records.isEmpty
        }
    }

    var defaultName: String? { stored.first { $0.id == defaultID }?.name }
}

final class SetupImportTests: XCTestCase {
    private let own = "io.github.ayush5harma.EideriOS"
    private let source = "https://example.com/source.json"
    private let password = "hunter2-not-a-real-password"
    private let now = Date.utc(2026, 12, 25, 10)
    private var paths: EiderPaths!
    private var documents: URL!
    private var target: FakeTarget!

    override func setUpWithError() throws {
        paths = try CatalogFixtures.temporaryHome()
        documents = paths.home.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        target = FakeTarget(paths: paths)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: paths.home)
    }

    private var setupFile: URL { documents.appendingPathComponent(SetupInbox.fileName) }
    private var resultFile: URL { documents.appendingPathComponent(SetupInbox.resultFileName) }

    private func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    private func certificate(_ name: String, profile: String = "PROFILE-1", default makeDefault: Bool? = nil) -> [String: Any] {
        var entry: [String: Any] = ["p12": base64(name), "password": password, "provision": base64(profile)]
        if let makeDefault { entry["default"] = makeDefault }
        return entry
    }

    private func origin(_ bundleID: String = "com.example.app", name: String = "Example", version: String = "1.2.3") -> [String: Any] {
        ["bundleIdentifier": bundleID, "name": name, "sourceURL": source, "version": version]
    }

    private var full: [String: Any] {
        [
            "format": "eider-setup", "version": 1,
            "sources": [source],
            "certificates": [certificate("Cert A"), certificate("Cert B", default: true)],
            "pairingFile": base64("pairing bytes"),
            "origins": [origin()],
        ]
    }

    private func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func file(_ sections: [String: Any]) -> [String: Any] {
        sections.merging(["format": "eider-setup", "version": 1]) { _, header in header }
    }

    private func run(_ data: Data) async throws -> SetupResult {
        try data.write(to: setupFile)
        let result = await SetupInbox.run(in: documents, ownBundleID: own, target: target, now: now)
        return try XCTUnwrap(result)
    }

    private func run(_ object: [String: Any]) async throws -> SetupResult {
        try await run(try json(object))
    }

    private func written() throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: resultFile)) as? [String: Any])
    }

    private func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    // MARK: Import

    func testEverySectionIsImportedAndTheFileIsGone() async throws {
        let result = try await run(full)

        XCTAssertTrue(result.ok)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.sources.added, [source])
        XCTAssertEqual(result.certificates.added, ["Cert A", "Cert B"])
        XCTAssertEqual(result.pairing, .imported)
        XCTAssertEqual(result.origins.added, ["com.example.app"])
        XCTAssertFalse(exists(setupFile))

        let defaultName = await target.defaultName
        XCTAssertEqual(defaultName, "Cert B")
        let pairing = await target.pairing
        XCTAssertEqual(pairing, Data("pairing bytes".utf8))
        let record = await target.records["com.example.app"]
        XCTAssertEqual(record?.version, "1.2.3")
        XCTAssertEqual(record?.build, "")
        XCTAssertEqual(record?.origin, InstallOrigin(sourceURL: URL(string: source)!, entryID: "com.example.app", entryName: "Example"))
    }

    /// The point of the origins: Updates follows an app Eider never installed.
    func testAnImportedOriginIsOfferedTheSourcesNewerVersion() async throws {
        _ = try await run(full)

        let record = await target.records["com.example.app"]
        let catalog = try await target.sourceStore.allApps()
        let offers = UpdateChecker.updates(installed: [try XCTUnwrap(record)], catalog: catalog)

        XCTAssertEqual(offers.map(\.version.version), ["2.0"])
        XCTAssertEqual(offers.map(\.sourceURL), [URL(string: source)!])
    }

    func testImportingTwiceLeavesTheSameState() async throws {
        _ = try await run(full)
        let records = await target.records
        let certificates = await target.stored.map(\.id)
        let defaultID = await target.defaultID

        let second = try await run(full)

        XCTAssertTrue(second.ok)
        XCTAssertEqual(second.sources, .init(added: [], present: [source]))
        XCTAssertEqual(second.certificates, .init(added: [], present: ["Cert A", "Cert B"]))
        XCTAssertEqual(second.pairing, .present)
        XCTAssertEqual(second.origins, .init(added: [], present: ["com.example.app"]))
        let recordsAfter = await target.records
        let certificatesAfter = await target.stored.map(\.id)
        let defaultAfter = await target.defaultID
        let pairingWrites = await target.pairingWrites
        let recordWrites = await target.recordWrites
        let sources = try await target.sourceURLs()
        XCTAssertEqual(recordsAfter, records)
        XCTAssertEqual(certificatesAfter, certificates)
        XCTAssertEqual(defaultAfter, defaultID)
        XCTAssertEqual(pairingWrites, 1)
        XCTAssertEqual(recordWrites, 1)
        XCTAssertEqual(sources.count, 1)
    }

    func testTheSameCertificateWithAnotherProfileIsAnotherEntry() async throws {
        let result = try await run(file(["certificates": [certificate("Cert A"), certificate("Cert A", profile: "PROFILE-2")]]))

        XCTAssertEqual(result.certificates.added, ["Cert A", "Cert A"])
    }

    func testEachSectionMayBeAbsent() async throws {
        let empty = try await run(file([:]))
        XCTAssertTrue(empty.ok)
        XCTAssertEqual(empty, SetupResult(importedAt: now))
        let untouched = try await target.isUntouched
        XCTAssertTrue(untouched)
        XCTAssertFalse(exists(setupFile))

        for key in ["sources", "certificates", "pairingFile", "origins"] {
            var object = full
            object[key] = nil
            let parsed = try SetupFile(data: try json(object))
            XCTAssertEqual(parsed.sources.isEmpty, key == "sources", key)
            XCTAssertEqual(parsed.certificates.isEmpty, key == "certificates", key)
            XCTAssertEqual(parsed.pairingFile == nil, key == "pairingFile", key)
            XCTAssertEqual(parsed.origins.isEmpty, key == "origins", key)
        }
    }

    func testAnAbsentPairingFileLeavesPairingAlone() async throws {
        _ = try await run(full)

        let result = try await run(file([:]))

        XCTAssertEqual(result.pairing, .absent)
        let pairing = await target.pairing
        XCTAssertEqual(pairing, Data("pairing bytes".utf8))
    }

    func testUnknownKeysAreIgnored() async throws {
        var entry = origin()
        entry["icon"] = "x"
        var certificate = certificate("Cert A")
        certificate["nickname"] = "x"

        let result = try await run(file(["future": ["a": 1], "origins": [entry], "certificates": [certificate]]))

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.origins.added, ["com.example.app"])
        XCTAssertEqual(result.certificates.added, ["Cert A"])
    }

    func testBase64MayBeWrapped() async throws {
        let wrapped = Data(repeating: 7, count: 200).base64EncodedString(options: .lineLength64Characters)

        _ = try await run(file(["pairingFile": wrapped]))

        let pairing = await target.pairing
        XCTAssertEqual(pairing, Data(repeating: 7, count: 200))
    }

    // MARK: Entries that fail

    func testOneBadEntryDoesNotStopTheRest() async throws {
        await target.refuse("Bad", "The password for the certificate is wrong.")
        await target.refuse("pairing", "The file has no identifier.")
        let result = try await run(file([
            "sources": ["http://example.com/plain.json", 5, "https://down.example.com/s.json", source],
            "certificates": [certificate("Bad"), ["password": password], certificate("Cert A")],
            "pairingFile": base64("x"),
            "origins": [
                origin("../x"), ["name": "n"], origin("com.example.nameless", name: " "),
                ["bundleIdentifier": "com.example.nosource", "name": "n", "version": "1"],
                ["bundleIdentifier": "com.example.noversion", "name": "n", "sourceURL": source],
                origin(),
            ],
        ]))

        XCTAssertFalse(result.ok)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.sources.failed.map(\.item), ["http://example.com/plain.json", "index 1", "https://down.example.com/s.json"])
        XCTAssertEqual(result.sources.added, [source])
        XCTAssertEqual(result.certificates.failed.map(\.item), ["index 0", "index 1"])
        XCTAssertEqual(result.certificates.failed.first?.reason, "The password for the certificate is wrong.")
        XCTAssertEqual(result.certificates.added, ["Cert A"])
        XCTAssertEqual(result.pairing, .failed("The file has no identifier."))
        XCTAssertEqual(try written()["pairing"] as? String, "failed: The file has no identifier.")
        XCTAssertEqual(
            result.origins.failed.map(\.item),
            ["../x", "index 1", "com.example.nameless", "com.example.nosource", "com.example.noversion"])
        XCTAssertEqual(result.origins.added, ["com.example.app"])
        XCTAssertFalse(exists(setupFile))
    }

    func testASectionOfTheWrongTypeIsReported() async throws {
        let result = try await run(file(["sources": source, "certificates": [:], "pairingFile": 4, "origins": "x"]))

        XCTAssertEqual(result.sources.failed.map(\.item), ["sources"])
        XCTAssertEqual(result.certificates.failed.map(\.item), ["certificates"])
        XCTAssertEqual(result.origins.failed.map(\.item), ["origins"])
        XCTAssertEqual(result.pairing, .failed("pairingFile is not base64."))
        XCTAssertFalse(result.ok)
    }

    func testThePasswordNeverReachesTheResult() async throws {
        await target.refuse("Bad", "Refused with \(password).")

        _ = try await run(file(["certificates": [certificate("Bad")]]))

        let text = String(decoding: try Data(contentsOf: resultFile), as: UTF8.self)
        XCTAssertFalse(text.contains(password))
        XCTAssertFalse(text.contains(base64("Bad")))
        XCTAssertTrue(text.contains("[password]"))
    }

    // MARK: Refused files

    private func assertRefused(_ data: Data, _ failure: SetupFailure, line: UInt = #line) async throws {
        let result = try await run(data)

        XCTAssertEqual(result.error, failure.errorDescription, line: line)
        XCTAssertFalse(result.ok, line: line)
        XCTAssertFalse(exists(setupFile), line: line)
        XCTAssertEqual(try written()["error"] as? String, failure.errorDescription, line: line)
        let untouched = try await target.isUntouched
        XCTAssertTrue(untouched, line: line)
    }

    func testMalformedWrongFormatAndOtherVersionsImportNothing() async throws {
        try await assertRefused(Data("{\"password\": \"\(password)\"".utf8), .notJSON)
        try await assertRefused(Data("[1]".utf8), .notJSON)
        try await assertRefused(Data(), .notJSON)
        var wrong = full
        wrong["format"] = "eider-sources"
        try await assertRefused(try json(wrong), .wrongFormat)
        for version in [2, 0, "1", NSNull()] as [Any] {
            var object = full
            object["version"] = version
            try await assertRefused(try json(object), .unsupportedVersion)
        }
    }

    func testAnOversizedFileIsRefused() async throws {
        var data = try json(full)
        data.append(Data(repeating: 0x20, count: SetupInbox.maxBytes))

        try await assertRefused(data, .tooLarge)
    }

    func testASymlinkIsRemovedAndNotFollowed() async throws {
        let elsewhere = paths.home.appendingPathComponent("elsewhere.json")
        try json(full).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: setupFile, withDestinationURL: elsewhere)

        let result = await SetupInbox.run(in: documents, ownBundleID: own, target: target, now: now)

        XCTAssertEqual(result?.error, SetupFailure.notAFile.errorDescription)
        XCTAssertFalse(exists(setupFile))
        XCTAssertTrue(exists(elsewhere))
        let untouched = try await target.isUntouched
        XCTAssertTrue(untouched)
    }

    func testNoFileMeansNothingHappens() async throws {
        try Data("an earlier result".utf8).write(to: resultFile)

        let result = await SetupInbox.run(in: documents, ownBundleID: own, target: target, now: now)

        XCTAssertNil(result)
        XCTAssertEqual(try Data(contentsOf: resultFile), Data("an earlier result".utf8))
    }

    // MARK: The result file

    func testTheResultFileHasTheAgreedShape() async throws {
        try Data("an earlier result".utf8).write(to: resultFile)
        _ = try await run(file(["sources": [source]]))

        let result = try written()

        XCTAssertEqual(
            Set(result.keys),
            ["format", "version", "importedAt", "ok", "error", "sources", "certificates", "pairing", "origins"])
        XCTAssertEqual(result["format"] as? String, "eider-setup-result")
        XCTAssertEqual(result["version"] as? Int, 1)
        XCTAssertEqual(result["importedAt"] as? String, "2026-12-25T10:00:00Z")
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertTrue(result["error"] is NSNull)
        XCTAssertEqual(result["pairing"] as? String, "absent")
        for key in ["sources", "certificates", "origins"] {
            XCTAssertEqual(Set(try XCTUnwrap(result[key] as? [String: Any]).keys), ["added", "present", "failed"], key)
        }
        XCTAssertEqual((result["sources"] as? [String: Any])?["added"] as? [String], [source])
    }

    func testTheNoticeSaysWhatArrived() async throws {
        let all = try await run(full)
        XCTAssertEqual(all.noticeTitle, "Setup Imported")
        XCTAssertEqual(all.noticeMessage, "Sources: 1\nCertificates: 2\nApps to follow: 1\nPairing file: imported")

        let partly = try await run(file(["sources": ["ftp://x"]]))
        XCTAssertEqual(partly.noticeTitle, "Setup Partly Imported")
        XCTAssertTrue(partly.noticeMessage.hasPrefix("Not imported: 1. ftp://x: "))

        let refused = try await run(Data("x".utf8))
        XCTAssertEqual(refused.noticeTitle, "Setup Not Imported")
    }

    // MARK: Existing records

    private var existing: SetupAppRecord {
        SetupAppRecord(
            bundleID: "com.example.app", name: "Example", version: "1.2.3", build: "45",
            origin: InstallOrigin(sourceURL: URL(string: source)!, entryID: "com.example.l!sted", entryName: "Example"),
            installedAt: .utc(2026, 11, 1))
    }

    /// An entry listed under another id than the app runs under keeps that id,
    /// or Updates would lose it; with the same version nothing changes at all.
    func testAnExistingRecordThatAgreesIsLeftAlone() async throws {
        await target.set(existing)

        let result = try await run(file(["origins": [origin()]]))

        XCTAssertEqual(result.origins.present, ["com.example.app"])
        let record = await target.records["com.example.app"]
        let writes = await target.recordWrites
        XCTAssertEqual(record, existing)
        XCTAssertEqual(writes, 0)
    }

    func testAnExistingRecordIsUpdatedNotDuplicated() async throws {
        await target.set(existing)

        let result = try await run(file(["origins": [origin(name: "Other", version: "1.3")]]))

        XCTAssertEqual(result.origins.present, ["com.example.app"])
        let records = await target.records
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records["com.example.app"])
        XCTAssertEqual(record.name, "Other")
        XCTAssertEqual(record.version, "1.3")
        XCTAssertEqual(record.build, "")
        XCTAssertEqual(record.installedAt, now)
        XCTAssertEqual(record.origin?.entryID, "com.example.app")
    }

    func testEiderItselfGetsNoRecord() async throws {
        let result = try await run(file(["origins": [origin(own, name: "Eider")]]))

        XCTAssertEqual(result.origins.present, [own])
        let records = await target.records
        XCTAssertTrue(records.isEmpty)
    }
}
