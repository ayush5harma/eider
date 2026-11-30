import Darwin
import Foundation
import ZIPFoundation

// Drives ipatool 2.x (majd/ipatool). Commands that need no typing run with
// --non-interactive --format json: ipatool then writes one zerolog JSON object
// per line to stdout, and the last one carrying "success" is the result.
//
// Sign-in is the exception. ipatool reads the password with term.MakeRaw on its
// stdin, which fails on a pipe, so it runs interactive with stdin on a
// pseudo-terminal and Eider answers each prompt. The email and password never go
// on ipatool's command line, where any local process could read them with ps.
// Prompts come on stderr; JSON results on stdout. Each prompt is answered only
// once it has appeared: ipatool reads every prompt with a fresh bufio.Reader,
// which would swallow an answer written ahead of its prompt.

extension IPATool {
    /// How long each wait may take. The first sign-in on a Mac is slow: ipatool
    /// fetches and prepares the components it makes Apple's device proofs with.
    struct Timeouts: Sendable {
        var prompt: Duration = .seconds(60)
        var signIn: Duration = .seconds(20 * 60)
        var code: Duration = .seconds(5 * 60)
        var command: Duration = .seconds(2 * 60)
        static let standard = Timeouts()
    }
}

extension IPATool: AppStoreDownloading {
    public func account() async throws -> IPAToolAccount? {
        let run = try await IPAToolProcess.run(executable, ["auth", "info"] + Self.jsonFlags, timeout: timeouts.command)
        if let result = IPAToolOutput.result(run.stdout), result["success"] as? Bool == true {
            return IPAToolOutput.account(result)
        }
        let message = IPAToolOutput.failure(run)
        if IPAToolOutput.isSignedOut(message) { return nil }
        throw IPAToolOutput.error(message)
    }

    public func beginSignIn(email: String, password: String) async throws -> (IPAToolSignInStep, IPAToolSignInSession?) {
        let process = try IPAToolProcess(executable: executable, arguments: ["auth", "login", "--format", "json"], terminal: true)
        try process.start()
        do {
            try await process.waitForPrompt("enter Apple ID", timeout: timeouts.prompt)
            process.type(email + "\n")
            try await process.waitForPrompt("enter password", timeout: timeouts.prompt)
            // ipatool reads the password in raw mode, where Return arrives as \r.
            process.type(password + "\r")
            let step = try await process.signInStep(after: process.stderrLength, timeout: timeouts.signIn)
            if step == .needsCode {
                return (step, IPAToolPTYSignIn(process: process, timeout: timeouts.code))
            }
            return (step, nil)
        } catch {
            process.terminate()
            throw error
        }
    }

    public func signOut() async throws {
        let run = try await IPAToolProcess.run(executable, ["auth", "revoke"] + Self.jsonFlags, timeout: timeouts.command)
        if IPAToolOutput.result(run.stdout)?["success"] as? Bool == true { return }
        let message = IPAToolOutput.failure(run)
        // Nothing saved is the state signing out is for.
        if IPAToolOutput.isSignedOut(message) { return }
        throw IPAToolOutput.error(message)
    }

    public func download(
        _ app: AppStoreApp,
        externalVersionID: String?,
        acquireLicense: Bool,
        into directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AppStoreDownload {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A file path, not the directory: ipatool then uses it as given, so the
        // .tmp it downloads into is known and its size measures progress.
        let destination = directory.appendingPathComponent(Self.packageName(app, externalVersionID: externalVersionID))
        var arguments = ["download", "--app-id", String(app.id), "--output", destination.path]
        if let externalVersionID { arguments += ["--external-version-id", externalVersionID] }
        if acquireLicense { arguments.append("--purchase") }
        arguments += Self.jsonFlags

        let partial = destination.path + ".tmp"
        let total = app.fileSizeBytes.map(Double.init) ?? 0
        progress(0)
        let watcher = Task {
            while !Task.isCancelled {
                if total > 0, let size = try? FileManager.default.attributesOfItem(atPath: partial)[.size] as? NSNumber {
                    // Held under 1 until ipatool finishes patching the package.
                    progress(min(size.doubleValue / total, 0.99))
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { watcher.cancel() }

        // A download has no fixed bound: a large app on a slow line takes long.
        let run = try await IPAToolProcess.run(executable, arguments, timeout: nil)
        guard let result = IPAToolOutput.result(run.stdout), result["success"] as? Bool == true,
              let output = result["output"] as? String, !output.isEmpty else {
            throw IPAToolOutput.error(IPAToolOutput.failure(run))
        }
        progress(1)
        let ipa = URL(fileURLWithPath: output)
        return AppStoreDownload(
            ipa: ipa,
            bundleID: app.bundleID,
            displayVersion: IPAToolOutput.shortVersion(of: ipa) ?? (externalVersionID == nil ? app.version ?? "" : ""),
            externalVersionID: externalVersionID ?? ""
        )
    }

    static let jsonFlags = ["--format", "json", "--non-interactive"]

    /// `<bundle id>-<track id>[-<version id>].ipa`, with anything outside
    /// letters, digits, dot, dash and underscore made a dash.
    static func packageName(_ app: AppStoreApp, externalVersionID: String?) -> String {
        var name = "\(app.bundleID)-\(app.id)"
        if let externalVersionID, !externalVersionID.isEmpty { name += "-\(externalVersionID)" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let safe = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return safe + ".ipa"
    }
}

/// The two-factor step of a sign-in: ipatool waiting on the terminal for the code.
final class IPAToolPTYSignIn: IPAToolSignInSession, @unchecked Sendable {
    private let process: IPAToolProcess
    private let timeout: Duration

    init(process: IPAToolProcess, timeout: Duration) {
        self.process = process
        self.timeout = timeout
    }

    func submit(code: String) async throws -> IPAToolSignInStep {
        let mark = process.stderrLength
        process.type(code.filter(\.isNumber) + "\n")
        do {
            return try await process.signInStep(after: mark, timeout: timeout)
        } catch {
            process.terminate()
            throw error
        }
    }

    func cancel() async {
        process.terminate()
    }
}

// MARK: - Output

enum IPAToolOutput {
    static func objects(_ text: String) -> [[String: Any]] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let data = line.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }

    /// The command's result: the last JSON line that says whether it succeeded.
    static func result(_ stdout: String) -> [String: Any]? {
        objects(stdout).last { $0["success"] != nil }
    }

    static func account(_ object: [String: Any]) -> IPAToolAccount? {
        guard let email = object["email"] as? String, !email.isEmpty else { return nil }
        return IPAToolAccount(email: email, name: object["name"] as? String ?? "")
    }

    /// What went wrong, in ipatool's words: its JSON error line, or failing that
    /// the last thing it wrote to stderr.
    static func failure(_ run: IPAToolProcess.Finished) -> String {
        if let line = objects(run.stdout).last(where: { $0["error"] != nil }), let error = line["error"] as? String {
            return error
        }
        let stderr = run.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty { return String(stderr.suffix(500)) }
        return run.status == 0 ? "ipatool returned no result." : "ipatool exited with status \(run.status)."
    }

    /// ipatool keeps the account in the keychain; no item there means signed out.
    static func isSignedOut(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("could not be found in the keyring") || text.contains("item not found")
    }

    /// ipatool's messages, from pkg/appstore (2.8.1), as the errors the UI explains.
    static func error(_ message: String) -> AppStoreError {
        let text = message.lowercased()
        if text.contains("auth code is required") { return .twoFactorCodeRequired }
        if text.contains("invalid credentials") || text.contains("password has changed") {
            return .invalidCredentials("Apple did not accept that email, password or code.")
        }
        if text.contains("password token is expired") || text.contains("expired session") || text.contains("expired token") {
            return .signInExpired
        }
        if text.contains("license is required") { return .licenseRequired }
        if text.contains("app is paid") { return .paidAppNotOwned }
        if text.contains("app not found") { return .unavailable("The App Store has no such app in this account's country.") }
        return .server(message)
    }

    /// CFBundleShortVersionString from the main app's Info.plist in an IPA.
    static func shortVersion(of ipa: URL) -> String? {
        guard let archive = try? Archive(url: ipa, accessMode: .read, pathEncoding: nil),
              let entry = archive.first(where: { isMainInfoPlist($0.path) }), entry.uncompressedSize < 16 << 20 else { return nil }
        var data = Data()
        guard (try? archive.extract(entry, consumer: { data.append($0) })) != nil,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["CFBundleShortVersionString"] as? String
    }

    /// Payload/<Name>.app/Info.plist, not an extension's or a watch app's.
    static func isMainInfoPlist(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
    }
}

// MARK: - Process

/// One ipatool run, its output collected as it arrives.
final class IPAToolProcess: @unchecked Sendable {
    struct Finished {
        var stdout: String
        var stderr: String
        var status: Int32
    }

    private let process = Process()
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var stdoutClosed = false
    private var stderrClosed = false
    private var exitStatus: Int32?
    private var terminal: (master: Int32, slave: FileHandle)?

    init(executable: URL, arguments: [String], terminal useTerminal: Bool) throws {
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in self?.receive(handle, stdout: true) }
        err.fileHandleForReading.readabilityHandler = { [weak self] handle in self?.receive(handle, stdout: false) }
        if useTerminal {
            var master: Int32 = -1
            var slave: Int32 = -1
            guard openpty(&master, &slave, nil, nil, nil) == 0 else {
                throw AppStoreError.server("Eider could not open a terminal for ipatool.")
            }
            // No echo: what Eider types, the password included, is never written
            // back into the terminal's buffer.
            var settings = termios()
            if tcgetattr(slave, &settings) == 0 {
                settings.c_lflag &= ~tcflag_t(ECHO | ECHONL)
                tcsetattr(slave, TCSANOW, &settings)
            }
            let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
            terminal = (master, slaveHandle)
            process.standardInput = slaveHandle
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        process.terminationHandler = { [weak self] finished in
            guard let self else { return }
            self.lock.lock()
            self.exitStatus = finished.terminationStatus
            self.lock.unlock()
        }
    }

    deinit {
        if let terminal { close(terminal.master) }
    }

    func start() throws {
        do {
            try process.run()
        } catch {
            throw AppStoreError.server("Eider could not run ipatool: \(error.localizedDescription)")
        }
    }

    private func receive(_ handle: FileHandle, stdout isStdout: Bool) {
        let data = handle.availableData
        lock.lock()
        defer { lock.unlock() }
        if data.isEmpty {
            handle.readabilityHandler = nil
            if isStdout { stdoutClosed = true } else { stderrClosed = true }
        } else if isStdout {
            stdout.append(data)
        } else {
            stderr.append(data)
        }
    }

    /// Writes to ipatool's terminal.
    func type(_ text: String) {
        guard let master = terminal?.master else { return }
        var bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeMutableBytes { write(master, $0.baseAddress! + offset, $0.count - offset) }
            if written <= 0 { break }
            offset += written
        }
        // The password lived in this buffer; do not leave it in freed memory.
        bytes.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    var stderrLength: Int {
        lock.lock()
        defer { lock.unlock() }
        return stderr.count
    }

    private func snapshot() -> (stdout: String, stderr: Data, finished: Bool, status: Int32?) {
        lock.lock()
        defer { lock.unlock() }
        let done = exitStatus != nil && stdoutClosed && stderrClosed
        return (String(decoding: stdout, as: UTF8.self), stderr, done, exitStatus)
    }

    /// Polls until `check` returns a value. Throws on timeout or cancellation,
    /// stopping ipatool either way.
    private func wait<T>(timeout: Duration?, _ check: () throws -> T?) async throws -> T {
        let clock = ContinuousClock()
        let deadline = timeout.map { clock.now.advanced(by: $0) }
        while true {
            if let value = try check() { return value }
            if Task.isCancelled {
                terminate()
                throw CancellationError()
            }
            if let deadline, clock.now >= deadline {
                terminate()
                throw AppStoreError.server("ipatool did not answer in time.")
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func waitForPrompt(_ prompt: String, timeout: Duration) async throws {
        _ = try await wait(timeout: timeout) { () -> Bool? in
            let state = snapshot()
            if String(decoding: state.stderr, as: UTF8.self).contains(prompt) { return true }
            if state.finished { throw IPAToolOutput.error(IPAToolOutput.failure(finished(state))) }
            return nil
        }
    }

    /// After the password or the code: signed in, asked for a code (a prompt in
    /// the stderr written after `mark`), or failed.
    func signInStep(after mark: Int, timeout: Duration) async throws -> IPAToolSignInStep {
        try await wait(timeout: timeout) { () -> IPAToolSignInStep? in
            let state = snapshot()
            if let result = IPAToolOutput.result(state.stdout), result["success"] as? Bool == true {
                guard let account = IPAToolOutput.account(result) else {
                    throw AppStoreError.server("ipatool signed in but did not say which account.")
                }
                return .signedIn(account)
            }
            let fresh = state.stderr.count > mark ? state.stderr.suffix(from: state.stderr.startIndex + mark) : Data()
            if String(decoding: fresh, as: UTF8.self).contains("enter 2FA code") { return .needsCode }
            if state.finished { throw IPAToolOutput.error(IPAToolOutput.failure(finished(state))) }
            return nil
        }
    }

    private func finished(_ state: (stdout: String, stderr: Data, finished: Bool, status: Int32?)) -> Finished {
        Finished(stdout: state.stdout, stderr: String(decoding: state.stderr, as: UTF8.self), status: state.status ?? -1)
    }

    /// Runs a command that needs no typing and returns everything it wrote.
    static func run(_ executable: URL, _ arguments: [String], timeout: Duration?) async throws -> Finished {
        let process = try IPAToolProcess(executable: executable, arguments: arguments, terminal: false)
        try process.start()
        return try await withTaskCancellationHandler {
            try await process.wait(timeout: timeout) { () -> Finished? in
                let state = process.snapshot()
                return state.finished ? process.finished(state) : nil
            }
        } onCancel: {
            process.terminate()
        }
    }
}
