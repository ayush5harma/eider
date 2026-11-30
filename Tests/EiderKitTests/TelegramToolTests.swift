import XCTest
@testable import EiderKit

/// `TelegramTool` against a stand-in for tdl: a shell script that prompts on
/// its terminal as tdl's sign-in does and keeps a chat in a JSON file under
/// its HOME, so the driver's parsing and its checks by effect are exercised
/// without Telegram.
final class TelegramToolTests: XCTestCase {
    private var root: URL!
    private var tool: TelegramTool!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("eider-tdl-tests-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var script = root.appendingPathComponent("tdl")
        try Self.fakeTDL.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        // The sign-in tests can also run against a stand-in built on survey
        // itself, the prompt library tdl uses (Scripts/probes/survey-tdl):
        // the shell script below only imitates what survey prints, and what
        // it left out is how 0.1.16 shipped a sheet that asked for the code twice.
        if let real = ProcessInfo.processInfo.environment["EIDER_TEST_TDL"], !real.isEmpty {
            script = URL(fileURLWithPath: real)
        }
        tool = TelegramTool(executable: script, home: home)
        tool.timeouts = .init(prompt: .seconds(10), command: .seconds(10))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mark(_ name: String, _ text: String = "") throws {
        try text.write(to: tool.home.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func chat(_ json: String) throws {
        try mark("session")
        try mark("chat.json", json)
    }

    // MARK: Sign-in

    func testSignedOutIsReadFromTdlsComplaint() async throws {
        let signedIn = try await tool.isSignedIn()
        XCTAssertFalse(signedIn)
    }

    func testSignInAnswersPhoneCodeAndPassword() async throws {
        try mark("wants-password")
        let session = try await tool.beginSignIn(phone: "+1 (555) 010-0100")
        let afterCode = try await session.submit(code: "12 345")
        XCTAssertEqual(afterCode, .needsPassword)
        let afterPassword = try await session.submit(password: "open sesame")
        XCTAssertEqual(afterPassword, .signedIn)
        let typed = try String(contentsOf: tool.home.appendingPathComponent("typed"), encoding: .utf8)
        XCTAssertEqual(typed, "+15550100100|12345|open sesame\n")
        let signedIn = try await tool.isSignedIn()
        XCTAssertTrue(signedIn)
    }

    func testSignInWithoutTwoStepFinishesAfterTheCode() async throws {
        let session = try await tool.beginSignIn(phone: "+15550100100")
        let step = try await session.submit(code: "12345")
        XCTAssertEqual(step, .signedIn)
    }

    func testAWrongCodeIsNamed() async throws {
        try mark("bad-code")
        let session = try await tool.beginSignIn(phone: "+15550100100")
        do {
            _ = try await session.submit(code: "00000")
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? TelegramError, .badCode)
        }
    }

    func testAPhoneNumberThatIsNoNumberNeverReachesTdl() async {
        do {
            _ = try await tool.beginSignIn(phone: "hello")
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? TelegramError, .badPhoneNumber)
        }
    }

    func testSignOutRemovesTheStore() async throws {
        let store = tool.home.appendingPathComponent(".tdl/data")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try await tool.signOut()
        XCTAssertFalse(FileManager.default.fileExists(atPath: tool.home.appendingPathComponent(".tdl").path))
    }

    // MARK: Chat

    func testMessagesAreReadFromTheRawExport() async throws {
        try chat("""
        {"id":777,"messages":[
          {"id":41,"type":"message","file":"","date":1796000000,"text":"https://apps.apple.com/in/app/id1",
           "raw":{"Out":true,"ID":41,"Message":"https://apps.apple.com/in/app/id1","Media":null}},
          {"id":43,"type":"message","file":"a.b-1.0-eeveedecrypter.ipa","date":1796000100,"text":"Done",
           "raw":{"Out":false,"ID":43,"Message":"Done",
                  "Media":{"Document":{"Size":192324333,"Attributes":[{"FileName":"a.b-1.0-eeveedecrypter.ipa"}]}},
                  "ReplyMarkup":{"Rows":[{"Buttons":[{"Text":"Open","URL":"https://example.com/x"}]}]}}},
          {"id":42,"type":"message","file":"","date":1796000050,"text":"Queued",
           "raw":{"Out":false,"ID":42,"Message":"Queued","Media":null}}
        ]}
        """)
        let found = try await tool.messages(in: "somebot", last: 5)
        XCTAssertEqual(found.map(\.id), [43, 42, 41])
        XCTAssertEqual(found[0].document, .init(name: "a.b-1.0-eeveedecrypter.ipa", bytes: 192_324_333))
        XCTAssertEqual(found[0].buttonURLs, [URL(string: "https://example.com/x")!])
        XCTAssertFalse(found[0].isOutgoing)
        XCTAssertNil(found[1].document)
        XCTAssertTrue(found[2].isOutgoing)
    }

    func testSendReturnsTheMessageItFindsInTheChat() async throws {
        try chat(#"{"id":777,"messages":[{"id":7,"type":"message","text":"old","raw":{"Out":false}}]}"#)
        let sent = try await tool.send("https://apps.apple.com/in/app/id618783545", to: "somebot")
        XCTAssertEqual(sent, 8)
        let arguments = try String(contentsOf: tool.home.appendingPathComponent("forward-args"), encoding: .utf8)
        XCTAssertTrue(arguments.contains("--from https://t.me/telegram/3 --to somebot --edit \"https://apps.apple.com/in/app/id618783545\""),
                      arguments)
    }

    func testASendTdlReportsAsFineButThatNeverArrivesFails() async throws {
        try chat(#"{"id":777,"messages":[]}"#)
        try mark("drop-sends")
        do {
            _ = try await tool.send("hello", to: "somebot")
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? TelegramError, .failed("Telegram did not take the message."))
        }
    }

    func testTheExpressionEscapesQuotesAndMarkup() {
        XCTAssertEqual(TelegramTool.expression(for: #"a "b" <c> & d\e"#), #""a \"b\" &lt;c&gt; &amp; d\\e""#)
    }

    // MARK: Download

    func testDownloadReturnsTheFileAndReportsTheEnd() async throws {
        try chat(#"{"id":777,"messages":[]}"#)
        let directory = root.appendingPathComponent("out")
        let message = TelegramMessage(id: 43, document: .init(name: "a.b-1.0.ipa", bytes: 5))
        let seen = Box<[Double]>([])
        let file = try await tool.download(message, from: "somebot", into: directory) { seen.value.append($0) }
        XCTAssertEqual(file.lastPathComponent, "43_a.b-1.0.ipa")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "bytes")
        XCTAssertEqual(seen.value.first, 0)
        XCTAssertEqual(seen.value.last, 1)
    }

    func testADownloadTdlReportsAsFineButThatLeftNoFileFails() async throws {
        try chat(#"{"id":777,"messages":[]}"#)
        try mark("drop-downloads")
        let message = TelegramMessage(id: 43, document: .init(name: "a.b-1.0.ipa", bytes: 5))
        do {
            _ = try await tool.download(message, from: "somebot", into: root.appendingPathComponent("out")) { _ in }
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? TelegramError, .failed("Telegram did not deliver the file."))
        }
    }

    // MARK: tdl's words

    func testTdlsComplaintsBecomeNamedErrors() {
        let signedOut = """
        Error: callback:
            github.com/gotd/td/telegram.(*Client).Run.func3
                github.com/gotd/td@v0.140.0/telegram/connect.go:180
          - not authorized. please login first
        """
        XCTAssertEqual(TelegramTool.failure(in: signedOut), .signedOut)
        XCTAssertEqual(TelegramTool.failure(in: "Error: rpc error code 420: FLOOD_WAIT (3600)"), .tooManyTries(seconds: 3600))
        XCTAssertEqual(TelegramTool.failure(in: "Error: rpc error code 400: PHONE_CODE_EXPIRED"), .codeExpired)
        XCTAssertEqual(TelegramTool.failure(in: "Error: rpc error code 400: PASSWORD_HASH_INVALID"), .badPassword)
        XCTAssertEqual(TelegramTool.failure(in: "Error: Current database is used by another process"), .busy)
        XCTAssertEqual(TelegramTool.failure(in: "Error: resolve peer:\n    github.com/x/y.go:12\n  - USERNAME_NOT_OCCUPIED"),
                       .failed("resolve peer: USERNAME_NOT_OCCUPIED"))
        XCTAssertNil(TelegramTool.failure(in: "all good"))
    }

    func testTerminalEscapesAreRemovedFromWhatTdlWrote() {
        let raw = "\u{1B}[33mWARN: x\r\n\u{1B}[0m\u{1B}[0G\u{1B}[2K\u{1B}[0;1;92m? \u{1B}[0mEnter Code: \u{1B}[?25l\u{1B}7\u{1B}[999;999f\u{1B}[6n"
        XCTAssertEqual(ToolProcess.plain(raw), "WARN: x\n? Enter Code: ")
    }

    // MARK: The stand-in

    /// Prompts as tdl 0.20.4 does (survey writes "? <question> "), including the
    /// cursor-position query a prompt waits on.
    private static let fakeTDL = #"""
    #!/bin/bash
    S="$HOME"
    signed_out() { printf 'Error: callback:\n    github.com/gotd/td/telegram.(*Client).Run.func3\n  - not authorized. please login first\n' >&2; exit 1; }
    ask() { printf '\033[0;1;92m? \033[0m%s \033[6n' "$1"; IFS= read -r -d R _; IFS= read -r "$2"; printf '\n'; }
    # survey prints an answered Input again with its answer (measured with survey 2.3.7,
    # the version tdl 0.20.4 uses); a Password prompt is not printed again.
    said() { printf '\033[0G\033[2K\033[1;92m? \033[0m\033[1;99m%s \033[0m\033[36m%s\033[0m\r\n' "$1" "$2"; }
    case "$1" in
    login)
      printf '\033[33mWARN: If data exists in the namespace, data will be overwritten\r\n\033[0m'
      ask "Enter your phone number:" phone; said "Enter your phone number:" "$phone"
      printf 'Sending Code...\r\n'
      ask "Enter Code:" code; said "Enter Code:" "$code"
      if [ -f "$S/bad-code" ]; then printf 'Error: rpc error code 400: PHONE_CODE_INVALID\n'; exit 1; fi
      password=""
      if [ -f "$S/wants-password" ]; then ask "Enter 2FA Password:" password; fi
      if [ -n "$password" ]; then printf '%s|%s|%s\n' "$phone" "$code" "$password" > "$S/typed"; fi
      : > "$S/session"
      echo "Login successfully!"
      ;;
    chat)
      [ -f "$S/session" ] || signed_out
      out=""; while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
      if [ -f "$S/chat.json" ]; then cp "$S/chat.json" "$out"; else echo '{"id":1,"messages":[]}' > "$out"; fi
      ;;
    forward)
      [ -f "$S/session" ] || signed_out
      echo "$*" > "$S/forward-args"
      [ -f "$S/drop-sends" ] && exit 0
      text="${@: -1}"; text="${text#\"}"; text="${text%\"}"
      /usr/bin/python3 -I - "$S/chat.json" "$text" <<'PY'
    import json, sys
    path, text = sys.argv[1], sys.argv[2]
    chat = json.load(open(path))
    new = max([m["id"] for m in chat["messages"]] + [0]) + 1
    chat["messages"].append({"id": new, "type": "message", "text": text, "raw": {"Out": True, "Message": text}})
    json.dump(chat, open(path, "w"))
    PY
      ;;
    download)
      [ -f "$S/session" ] || signed_out
      [ -f "$S/drop-downloads" ] && exit 0
      dir=""; url=""; while [ $# -gt 0 ]; do [ "$1" = "-d" ] && dir="$2"; [ "$1" = "-u" ] && url="$2"; shift; done
      mkdir -p "$dir"; printf 'bytes' > "$dir/${url##*/}_a.b-1.0.ipa"
      ;;
    esac
    """#.split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.hasPrefix("    ") ? String($0.dropFirst(4)) : String($0) }.joined(separator: "\n")
}
