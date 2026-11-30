import Foundation
import XCTest
@testable import EiderAppStore

/// Drives a stand-in ipatool: a shell script that writes ipatool 2.8.1's prompts
/// to stderr and its JSON results to stdout, and records what it was given.
final class IPAToolDriverTests: XCTestCase {
    private var directory: URL!
    private let fast = IPATool.Timeouts(prompt: .seconds(10), signIn: .seconds(10), code: .seconds(10), command: .seconds(10))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ipatool-driver-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A stand-in ipatool running `body`, with $LOG set to a folder it can record in.
    private func tool(_ body: String) throws -> IPATool {
        let script = directory.appendingPathComponent("ipatool")
        let text = "#!/bin/bash\nLOG='\(directory.path)'\nprintf '%s\\n' \"$@\" > \"$LOG/argv\"\n" + body + "\n"
        try Data(text.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return IPATool(executable: script, timeouts: fast)
    }

    private func recorded(_ name: String) -> String {
        (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    private let app = AppStoreApp(id: 874139669, bundleID: "org.example.demo", name: "Demo", version: "4.5.6", price: 0, fileSizeBytes: 1000)

    // MARK: Account

    func testSignedOutWhenTheKeychainHasNoAccount() async throws {
        let ipatool = try tool(#"""
        echo '{"level":"error","error":"failed to get account: failed to get item: The specified item could not be found in the keyring","success":false}'
        exit 1
        """#)
        let account = try await ipatool.account()
        XCTAssertNil(account)
        XCTAssertEqual(recorded("argv"), "auth\ninfo\n--format\njson\n--non-interactive\n")
    }

    func testReadsTheSignedInAccount() async throws {
        let ipatool = try tool(#"""
        echo '{"level":"info","name":"Test User","email":"t@example.com","success":true}'
        """#)
        let account = try await ipatool.account()
        XCTAssertEqual(account, IPAToolAccount(email: "t@example.com", name: "Test User"))
    }

    func testAnotherAccountFailureIsAnError() async throws {
        let ipatool = try tool(#"""
        echo '{"level":"error","error":"keychain is locked","success":false}'
        exit 1
        """#)
        do {
            _ = try await ipatool.account()
            XCTFail("expected an error")
        } catch let error as AppStoreError {
            XCTAssertEqual(error, .server("keychain is locked"))
        }
    }

    // MARK: Sign-in

    /// Reads the email and password the way ipatool prompts for them.
    private let credentialPrompts = #"""
    printf 'enter Apple ID (email address or phone number): ' >&2
    IFS= read -r email
    printf 'enter password: ' >&2
    IFS= read -r password
    printf '%s\n%s\n' "$email" "$password" > "$LOG/creds"
    """#

    func testSignInWithoutACodeTypesTheCredentialsIntoTheTerminal() async throws {
        let ipatool = try tool(credentialPrompts + #"""

        echo '{"level":"info","name":"Test User","email":"'"$email"'","success":true}'
        """#)
        let (step, session) = try await ipatool.beginSignIn(email: "t@example.com", password: "hunter2-secret")
        XCTAssertEqual(step, .signedIn(IPAToolAccount(email: "t@example.com", name: "Test User")))
        XCTAssertNil(session)
        XCTAssertEqual(recorded("creds"), "t@example.com\nhunter2-secret\n")
        // The credentials went through the terminal, never the command line.
        XCTAssertEqual(recorded("argv"), "auth\nlogin\n--format\njson\n")
        XCTAssertFalse(recorded("argv").contains("hunter2"))
        XCTAssertFalse(recorded("argv").contains("t@example.com"))
    }

    private let codePrompt = #"""

    printf 'enter 2FA code: ' >&2
    IFS= read -r code
    printf '%s' "$code" > "$LOG/code"
    if [ "$code" = "123456" ]; then
      echo '{"level":"info","name":"Test User","email":"'"$email"'","success":true}'
    else
      echo '{"level":"error","error":"invalid credentials","success":false}'
      exit 1
    fi
    """#

    func testSignInAsksForTheCodeThenFinishes() async throws {
        let ipatool = try tool(credentialPrompts + codePrompt)
        let (step, session) = try await ipatool.beginSignIn(email: "t@example.com", password: "pw")
        XCTAssertEqual(step, .needsCode)
        let next = try await XCTUnwrap(session).submit(code: "123 456")
        XCTAssertEqual(next, .signedIn(IPAToolAccount(email: "t@example.com", name: "Test User")))
        XCTAssertEqual(recorded("code"), "123456")
    }

    func testAWrongCodeIsRefused() async throws {
        let ipatool = try tool(credentialPrompts + codePrompt)
        let (_, session) = try await ipatool.beginSignIn(email: "t@example.com", password: "pw")
        do {
            _ = try await XCTUnwrap(session).submit(code: "000000")
            XCTFail("expected an error")
        } catch let error as AppStoreError {
            guard case .invalidCredentials = error else { return XCTFail("got \(error)") }
        }
    }

    func testAWrongPasswordIsRefused() async throws {
        let ipatool = try tool(credentialPrompts + #"""

        echo '{"level":"error","error":"invalid credentials","success":false}'
        exit 1
        """#)
        do {
            _ = try await ipatool.beginSignIn(email: "t@example.com", password: "nope")
            XCTFail("expected an error")
        } catch let error as AppStoreError {
            guard case .invalidCredentials = error else { return XCTFail("got \(error)") }
        }
    }

    // MARK: Download

    /// Grows <output>.tmp in two steps, then writes a real IPA with Info.plist.
    private let downloadBody = #"""
    out=""; prev=""
    for a in "$@"; do [ "$prev" = "--output" ] && out="$a"; prev="$a"; done
    head -c 400 /dev/zero > "$out.tmp"; sleep 0.7
    head -c 800 /dev/zero > "$out.tmp"; sleep 0.7
    work=$(mktemp -d); mkdir -p "$work/Payload/Demo.app"
    cat > "$work/Payload/Demo.app/Info.plist" <<'PLIST'
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>4.5.6</string></dict></plist>
    PLIST
    (cd "$work" && /usr/bin/zip -qr "$out" Payload)
    rm -rf "$work" "$out.tmp"
    echo '{"level":"info","output":"'"$out"'","purchased":false,"success":true}'
    """#

    func testDownloadReportsProgressAndReturnsThePackage() async throws {
        let ipatool = try tool(downloadBody)
        let seen = ProgressLog()
        let output = directory.appendingPathComponent("downloads")
        let result = try await ipatool.download(app, externalVersionID: nil, acquireLicense: false, into: output) { seen.add($0) }

        XCTAssertEqual(result.ipa.lastPathComponent, "org.example.demo-874139669.ipa")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.ipa.path))
        XCTAssertEqual(result.displayVersion, "4.5.6")
        XCTAssertEqual(result.bundleID, "org.example.demo")
        let values = seen.values
        XCTAssertEqual(values.first, 0)
        XCTAssertEqual(values.last, 1)
        XCTAssertTrue(values.contains { $0 > 0 && $0 < 1 }, "no progress in between: \(values)")
        let argv = recorded("argv").split(separator: "\n").map(String.init)
        XCTAssertEqual(Array(argv.prefix(3)), ["download", "--app-id", "874139669"])
        XCTAssertFalse(argv.contains("--purchase"))
        XCTAssertTrue(argv.contains("--non-interactive"))
    }

    func testDownloadGetsTheLicenceOnlyWhenAsked() async throws {
        let ipatool = try tool(downloadBody)
        _ = try await ipatool.download(app, externalVersionID: "8675309", acquireLicense: true, into: directory) { _ in }
        let argv = recorded("argv").split(separator: "\n").map(String.init)
        XCTAssertTrue(argv.contains("--purchase"))
        XCTAssertEqual(argv.firstIndex(of: "--external-version-id").map { argv[$0 + 1] }, "8675309")
    }

    func testAMissingLicenceIsReported() async throws {
        let ipatool = try tool(#"""
        echo '{"level":"error","error":"failed to download app: license is required","success":false}'
        exit 1
        """#)
        do {
            _ = try await ipatool.download(app, externalVersionID: nil, acquireLicense: false, into: directory) { _ in }
            XCTFail("expected an error")
        } catch let error as AppStoreError {
            XCTAssertEqual(error, .licenseRequired)
        }
    }

    // MARK: Pieces

    func testIpatoolMessagesBecomeErrorsTheUICanExplain() {
        XCTAssertEqual(IPAToolOutput.error("auth code is required"), .twoFactorCodeRequired)
        XCTAssertEqual(IPAToolOutput.error("password token is expired"), .signInExpired)
        XCTAssertEqual(IPAToolOutput.error("failed: license is required"), .licenseRequired)
        XCTAssertEqual(IPAToolOutput.error("app is paid"), .paidAppNotOwned)
        guard case .unavailable = IPAToolOutput.error("app not found") else { return XCTFail() }
        XCTAssertEqual(IPAToolOutput.error("something else"), .server("something else"))
    }

    func testPackageNamesAreSafeFileNames() {
        let odd = AppStoreApp(id: 1, bundleID: "com.a/b c", name: "X")
        XCTAssertEqual(IPATool.packageName(odd, externalVersionID: nil), "com.a-b-c-1.ipa")
        XCTAssertEqual(IPATool.packageName(odd, externalVersionID: "42"), "com.a-b-c-1-42.ipa")
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = []
    func add(_ value: Double) { lock.lock(); list.append(value); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return list }
}
