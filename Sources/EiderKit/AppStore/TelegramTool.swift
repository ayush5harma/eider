import EiderCore
import Foundation

// Drives tdl (iyear/tdl), a Telegram command-line client, as the signed-in
// person. Read from tdl 0.20.4's source and measured on 2026-12-01:
//
// - tdl keeps its sign-in under $HOME/.tdl. Eider runs it with HOME set to its
//   own Telegram folder, so a tdl the person uses themselves is never touched.
// - Every command but `login` ends with "not authorized. please login first"
//   and status 1 when there is no sign-in.
// - `login -T code` prompts on a terminal only (survey): "Enter your phone
//   number:", "Enter Code:", then "Enter 2FA Password:" when the account has
//   two-step verification. Nothing is taken from flags or the environment, so
//   Eider answers the prompts on a pseudo-terminal.
// - tdl has no command that sends text. `forward --edit` re-sends a message
//   with its text replaced by an expression's value, so Eider "forwards" an
//   old text-only post of Telegram's own channel with the text it wants.
// - `forward` and `download` exit 0 even when the send or the download failed;
//   both are checked by their effect (the chat, the file).
// - The store is a bolt file with a one-second lock: one tdl at a time.

/// tdl, located or installed, with the folder it keeps its sign-in in.
public struct TelegramTool: Sendable {
    public let executable: URL
    /// tdl's HOME.
    public let home: URL
    var timeouts = Timeouts()
    /// One for the whole app: every `TelegramTool` shares tdl's one store.
    private static let gate = SerialGate()

    struct Timeouts: Sendable {
        var prompt: Duration = .seconds(90)
        var command: Duration = .seconds(120)
    }

    public init(executable: URL, home: URL) {
        self.executable = executable
        self.home = home
    }

    // MARK: Finding and installing tdl

    public static let version = "0.20.4"
    /// The release Eider installs when asked: tdl's own build for Apple silicon.
    public static let releaseURL = URL(string: "https://github.com/iyear/tdl/releases/download/v0.20.4/tdl_MacOS_arm64.tar.gz")!
    /// SHA-256 of that archive, measured 2026-12-01.
    public static let releaseSHA256 = "7ea79e68c3f46a5dccdbd0356220a3a689cc00d715fbce9dcabde7f18bb99365"

    static func ownCopy(_ paths: EiderPaths) -> URL {
        paths.telegram.appendingPathComponent("bin/tdl")
    }

    /// Eider's own copy first, then the usual places a person installs tdl.
    public static func locate(paths: EiderPaths = EiderPaths(), fileManager: FileManager = .default) -> TelegramTool? {
        let user = fileManager.homeDirectoryForCurrentUser.path
        let candidates = [ownCopy(paths).path, "/opt/homebrew/bin/tdl", "/usr/local/bin/tdl", "\(user)/go/bin/tdl",
                          "\(user)/.nix-profile/bin/tdl", "/run/current-system/sw/bin/tdl"]
        guard let found = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) else { return nil }
        return TelegramTool(executable: URL(fileURLWithPath: found), home: paths.telegram)
    }

    /// Downloads tdl's release into Eider's folder. The archive must match the
    /// pinned SHA-256, so a changed or tampered release is refused, not run.
    public static func install(
        paths: EiderPaths = EiderPaths(),
        download: @Sendable (URL) async throws -> URL = { try await URLSession.shared.download(from: $0).0 }
    ) async throws -> TelegramTool {
        let fileManager = FileManager.default
        let archive: URL
        do {
            archive = try await download(releaseURL)
        } catch {
            throw TelegramError.failed("Could not download tdl: \(error.localizedDescription)")
        }
        defer { try? fileManager.removeItem(at: archive) }
        let digest = try Hashing.sha256(ofFileAt: archive)
        guard digest == releaseSHA256 else {
            throw TelegramError.failed("The tdl download did not match the release Eider expects, so it was not installed.")
        }
        let scratch = fileManager.temporaryDirectory.appendingPathComponent("eider-tdl-\(UUID().uuidString)")
        try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: scratch) }
        let unpack = try ProcessRunner.run("/usr/bin/tar", ["-xzf", archive.path, "-C", scratch.path, "tdl"])
        guard unpack.succeeded else { throw TelegramError.failed("Could not unpack tdl: \(unpack.errorLine)") }
        let destination = ownCopy(paths)
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: destination)
        try fileManager.moveItem(at: scratch.appendingPathComponent("tdl"), to: destination)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        return TelegramTool(executable: destination, home: paths.telegram)
    }

    // MARK: Running tdl

    var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        return environment
    }

    func run(_ arguments: [String], timeout: Duration?) async throws -> ToolProcess.Finished {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let executable = executable, environment = environment
        return try await Self.gate.run {
            do {
                return try await ToolProcess.run(executable, arguments, environment: environment, timeout: timeout)
            } catch is ToolProcess.TimedOut {
                throw TelegramError.failed("Telegram did not answer in time.")
            } catch let error as ToolProcess.LaunchFailed {
                throw TelegramError.failed("Eider could not run tdl: \(error.reason)")
            }
        }
    }

    /// A finished run's complaint as a `TelegramError`, nil when it has none.
    static func failure(in text: String) -> TelegramError? {
        let lower = text.lowercased()
        if lower.contains("not authorized") || lower.contains("auth_key_unregistered")
            || lower.contains("session_revoked") || lower.contains("user_deactivated") { return .signedOut }
        if lower.contains("used by another process") { return .busy }
        if text.contains("PHONE_NUMBER_INVALID") || text.contains("PHONE_NUMBER_BANNED") { return .badPhoneNumber }
        if text.contains("PHONE_CODE_INVALID") || text.contains("PHONE_CODE_EMPTY") { return .badCode }
        if text.contains("PHONE_CODE_EXPIRED") { return .codeExpired }
        if text.contains("PASSWORD_HASH_INVALID") || lower.contains("invalid password") { return .badPassword }
        if lower.contains("sign up") || text.contains("PHONE_NUMBER_UNOCCUPIED") { return .noAccount }
        if text.contains("FLOOD_WAIT") || text.contains("PHONE_NUMBER_FLOOD") || text.contains("FLOOD_PREMIUM_WAIT") {
            let seconds = text.range(of: #"FLOOD_(?:PREMIUM_)?WAIT[ _(]*(\d+)"#, options: .regularExpression)
                .flatMap { Int(text[$0].filter(\.isNumber)) }
            return .tooManyTries(seconds: seconds)
        }
        guard let line = errorLine(in: text) else { return nil }
        return .failed(line)
    }

    /// tdl's "Error: ..." report on one line, without the Go call-site lines.
    static func errorLine(in text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let start = lines.firstIndex(where: { $0.hasPrefix("Error:") }) else { return nil }
        let parts = lines[start...].compactMap { line -> String? in
            if line.hasPrefix("github.com/") || line.hasPrefix("golang.org/") || line.contains(".go:") { return nil }
            let cleaned = line.replacingOccurrences(of: "Error:", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -:"))
            return cleaned.isEmpty || cleaned == "callback" ? nil : cleaned
        }
        return parts.isEmpty ? "tdl reported an error." : String(parts.joined(separator: ": ").prefix(300))
    }
}

// MARK: - TelegramBridge

extension TelegramTool: TelegramBridge {
    public func isSignedIn() async throws -> Bool {
        // The cheapest command that needs the account: who am I talking to
        // in my own Saved Messages, one message.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("eider-tdl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let finished = try await run(["chat", "export", "-T", "last", "-i", "1", "--all", "-o", scratch.path],
                                     timeout: timeouts.command)
        if finished.status == 0 { return true }
        switch Self.failure(in: finished.text) {
        case .signedOut: return false
        case let error?: throw error
        case nil: throw TelegramError.failed("tdl exited with status \(finished.status).")
        }
    }

    public func beginSignIn(phone: String) async throws -> any TelegramSignInSession {
        let digits = phone.filter(\.isNumber)
        guard (6...15).contains(digits.count) else { throw TelegramError.badPhoneNumber }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let process: ToolProcess
        do {
            process = try ToolProcess(executable: executable, arguments: ["login", "-T", "code"],
                                      environment: environment, terminal: true)
            try process.start()
        } catch let error as ToolProcess.LaunchFailed {
            throw TelegramError.failed("Eider could not run tdl: \(error.reason)")
        }
        let session = TelegramToolSignIn(process: process, timeout: timeouts.prompt)
        do {
            try await session.wait(for: Prompt.phone, after: 0)
            let mark = process.outputLength
            process.type("+" + digits + "\r")
            let step = try await session.nextStep(after: mark, answered: Prompt.phone)
            guard step == .needsCode else {
                throw TelegramError.failed("Telegram did not ask for a login code.")
            }
            return session
        } catch {
            process.terminate()
            throw error
        }
    }

    public func signOut() async throws {
        // tdl has no sign-out command: its saved sign-in is the store itself.
        // The session stays listed under Devices in Telegram until ended there.
        let store = home.appendingPathComponent(".tdl")
        guard FileManager.default.fileExists(atPath: store.path) else { return }
        do {
            try FileManager.default.removeItem(at: store)
        } catch {
            throw TelegramError.failed("Could not remove the saved Telegram sign-in: \(error.localizedDescription)")
        }
    }

    /// Old text-only posts of Telegram's own channel (21 and 22 September 2015),
    /// the messages `forward --edit` re-sends with new text.
    static let templates = ["https://t.me/telegram/3", "https://t.me/telegram/5"]

    public func send(_ text: String, to chat: String) async throws -> Int {
        let before = try await messages(in: chat, last: 1).first?.id ?? 0
        var lastFailure = TelegramError.failed("Telegram did not take the message.")
        for template in Self.templates {
            let finished = try await run(["forward", "--from", template, "--to", chat, "--edit", Self.expression(for: text)],
                                         timeout: timeouts.command)
            if let failure = Self.failure(in: finished.text) {
                if failure == .signedOut || failure == .busy { throw failure }
                lastFailure = failure
            }
            // tdl exits 0 whether or not the send worked: look for the message.
            let sent = try await messages(in: chat, last: 6)
                .first { $0.isOutgoing && $0.id > before && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == text }
            if let sent { return sent.id }
        }
        throw lastFailure
    }

    /// `text` as a string literal of tdl's expression language, whose value tdl
    /// then reads as Telegram HTML.
    static func expression(for text: String) -> String {
        let html = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let literal = html.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + literal + "\""
    }

    public func messages(in chat: String, last count: Int) async throws -> [TelegramMessage] {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("eider-tdl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let finished = try await run(
            ["chat", "export", "-c", chat, "-T", "last", "-i", String(max(count, 1)), "--all", "--with-content", "--raw",
             "-o", scratch.path], timeout: timeouts.command)
        guard finished.status == 0, let data = try? Data(contentsOf: scratch) else {
            throw Self.failure(in: finished.text) ?? .failed("tdl exited with status \(finished.status).")
        }
        return try Self.messages(fromExport: data)
    }

    /// tdl's export: `{"id":…,"messages":[{"id":…,"file":…,"date":…,"text":…,"raw":{…}}]}`.
    /// `raw` is Telegram's own message object in Go's field names.
    static func messages(fromExport data: Data) throws -> [TelegramMessage] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TelegramError.failed("tdl's list of messages was unreadable.")
        }
        let rows = object["messages"] as? [[String: Any]] ?? []
        return rows.compactMap { row -> TelegramMessage? in
            guard let id = (row["id"] as? NSNumber)?.intValue else { return nil }
            let raw = row["raw"] as? [String: Any] ?? [:]
            let media = raw["Media"] as? [String: Any]
            let file = (row["file"] as? String) ?? ""
            var document: TelegramMessage.Document?
            if let found = media?["Document"] as? [String: Any] {
                let attributes = found["Attributes"] as? [[String: Any]] ?? []
                let name = attributes.compactMap { $0["FileName"] as? String }.first { !$0.isEmpty } ?? file
                document = .init(name: name, bytes: (found["Size"] as? NSNumber)?.int64Value ?? 0)
            } else if !file.isEmpty, media?["Photo"] == nil {
                document = .init(name: file, bytes: 0)
            }
            let rowsOfButtons = (raw["ReplyMarkup"] as? [String: Any])?["Rows"] as? [[String: Any]] ?? []
            let links = rowsOfButtons.flatMap { $0["Buttons"] as? [[String: Any]] ?? [] }
                .compactMap { ($0["URL"] as? String).flatMap(URL.init) }
            let text = (row["text"] as? String) ?? (raw["Message"] as? String) ?? ""
            let date = (row["date"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return TelegramMessage(id: id, date: date, text: text, isOutgoing: raw["Out"] as? Bool ?? false,
                                   document: document, buttonURLs: links)
        }
        .sorted { $0.id > $1.id }
    }

    public func download(_ message: TelegramMessage, from chat: String, into directory: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let document = message.document else { throw TelegramError.failed("That message has no file.") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // tdl names the file `<message id>_<name>` here and writes `<that>.tmp` until it is whole.
        let name = "\(message.id)_\(Self.safeFileName(document.name))"
        let destination = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: destination)
        let partial = destination.path + ".tmp"
        let total = Double(document.bytes)
        progress(0)
        let watcher = Task {
            while !Task.isCancelled {
                if total > 0, let size = try? FileManager.default.attributesOfItem(atPath: partial)[.size] as? NSNumber {
                    progress(min(size.doubleValue / total, 0.99))
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { watcher.cancel() }
        // --restart: tdl would otherwise ask, on a terminal, whether to resume an earlier try.
        let finished = try await run(
            ["download", "-u", "https://t.me/\(chat)/\(message.id)", "-d", directory.path, "--restart",
             "--template", "{{ .MessageID }}_{{ filenamify .FileName }}"], timeout: nil)
        // tdl exits 0 on a failed download too: the file is the proof.
        if let whole = Self.downloaded(named: name, messageID: message.id, in: directory) {
            progress(1)
            return whole
        }
        try? FileManager.default.removeItem(atPath: partial)
        throw Self.failure(in: finished.text) ?? .failed("Telegram did not deliver the file.")
    }

    /// The finished file: the name Eider expects, or whatever tdl made of it
    /// (its `filenamify` may differ on unusual names) under the message's id.
    static func downloaded(named name: String, messageID: Int, in directory: URL) -> URL? {
        let fileManager = FileManager.default
        let expected = directory.appendingPathComponent(name)
        if fileManager.fileExists(atPath: expected.path) { return expected }
        let found = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return found.first { $0.hasPrefix("\(messageID)_") && !$0.hasSuffix(".tmp") }
            .map { directory.appendingPathComponent($0) }
    }

    static func safeFileName(_ name: String) -> String {
        let cleaned = name.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "_" : $0 }
        return String(cleaned).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Sign-in

/// tdl's `login -T code`, waiting on its terminal for the code or the password.
/// tdl's sign-in questions, as it words them (app/login/code.go at 0.20.4).
enum Prompt {
    static let phone = "Enter your phone number:"
    static let code = "Enter Code:"
    static let password = "Enter 2FA Password:"
}

final class TelegramToolSignIn: TelegramSignInSession, @unchecked Sendable {
    private let process: ToolProcess
    private let timeout: Duration

    init(process: ToolProcess, timeout: Duration) {
        self.process = process
        self.timeout = timeout
    }

    func submit(code: String) async throws -> TelegramSignInStep {
        try await answer(code.filter(\.isNumber), to: Prompt.code)
    }

    func submit(password: String) async throws -> TelegramSignInStep {
        try await answer(password, to: Prompt.password)
    }

    func cancel() async {
        process.terminate()
    }

    private func answer(_ text: String, to prompt: String) async throws -> TelegramSignInStep {
        let mark = process.outputLength
        // survey reads the terminal in raw mode, where Return arrives as \r.
        process.type(text + "\r")
        do {
            return try await nextStep(after: mark, answered: prompt)
        } catch {
            process.terminate()
            throw error
        }
    }

    func wait(for prompt: String, after mark: Int) async throws {
        do {
            _ = try await process.wait(timeout: timeout) { () -> Bool? in
                if process.output(after: mark).contains(prompt) { return true }
                if let finished = process.finished { throw Self.failure(finished) }
                return nil
            }
        } catch is ToolProcess.TimedOut {
            throw TelegramError.failed("Telegram did not answer in time.")
        }
    }

    /// What tdl does after an answer: asks for the code, asks for the
    /// password, finishes signed in, or fails.
    ///
    /// survey prints an answered prompt once more with its answer ("? Enter
    /// Code: 12345"), so the prompt just answered says nothing about what
    /// comes next; read as a new request, it made the sheet ask for the code
    /// twice (0.1.16). tdl never asks the same thing again: a wrong code or
    /// password ends it with an error.
    func nextStep(after mark: Int, answered: String) async throws -> TelegramSignInStep {
        do {
            return try await process.wait(timeout: timeout) { () -> TelegramSignInStep? in
                let fresh = process.output(after: mark)
                if answered != Prompt.password, fresh.contains(Prompt.password) { return .needsPassword }
                if answered == Prompt.phone, fresh.contains(Prompt.code) { return .needsCode }
                guard let finished = process.finished else { return nil }
                if finished.status == 0 { return .signedIn }
                throw Self.failure(finished)
            }
        } catch is ToolProcess.TimedOut {
            throw TelegramError.failed("Telegram did not answer in time.")
        }
    }

    private static func failure(_ finished: ToolProcess.Finished) -> TelegramError {
        // Only tdl's own error report is read: the terminal's output also
        // holds the phone number and code as survey echoed them.
        TelegramTool.failure(in: finished.text) ?? .failed("tdl exited with status \(finished.status).")
    }
}

// MARK: - One at a time

/// Runs operations strictly one after another: tdl's store allows one process.
actor SerialGate {
    private var tail: Task<Void, Never>?

    func run<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task { () throws -> T in
            await previous?.value
            try Task.checkCancellation()
            return try await operation()
        }
        tail = Task { _ = try? await task.value }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
