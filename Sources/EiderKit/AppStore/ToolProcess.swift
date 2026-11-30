import Darwin
import Foundation

/// One run of a command-line tool, its output collected as it arrives. With
/// `terminal: true` the tool's stdin, stdout and stderr are one pseudo-terminal,
/// for tools that only prompt on a terminal (tdl's sign-in); everything it
/// writes is then in `output`. Without it stdin is /dev/null and stdout and
/// stderr are pipes.
final class ToolProcess: @unchecked Sendable {
    struct Finished: Sendable {
        var stdout: String
        var stderr: String
        var status: Int32

        /// Both streams, for searching a tool's complaint wherever it wrote it.
        var text: String { stdout + "\n" + stderr }
    }

    struct TimedOut: Error {}
    struct LaunchFailed: Error { let reason: String }

    private let process = Process()
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private var openStreams = 0
    private var exitStatus: Int32?
    private var master: Int32 = -1
    private var reader: DispatchSourceRead?

    init(executable: URL, arguments: [String], environment: [String: String]? = nil, terminal: Bool) throws {
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if terminal {
            var slave: Int32 = -1
            guard openpty(&master, &slave, nil, nil, nil) == 0 else {
                throw LaunchFailed(reason: "could not open a terminal")
            }
            // No echo: what Eider types (a login code, a password) is never
            // written back into the collected output.
            var settings = termios()
            if tcgetattr(slave, &settings) == 0 {
                settings.c_lflag &= ~tcflag_t(ECHO | ECHONL)
                tcsetattr(slave, TCSANOW, &settings)
            }
            var size = winsize(ws_row: 40, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
            _ = ioctl(slave, TIOCSWINSZ, &size)
            let handle = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
            process.standardInput = handle
            process.standardOutput = handle
            process.standardError = handle
            openStreams = 1
            let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: .global())
            source.setEventHandler { [weak self] in self?.readTerminal() }
            reader = source
        } else {
            let out = Pipe(), err = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = out
            process.standardError = err
            openStreams = 2
            out.fileHandleForReading.readabilityHandler = { [weak self] in self?.receive($0, stdout: true) }
            err.fileHandleForReading.readabilityHandler = { [weak self] in self?.receive($0, stdout: false) }
        }
        process.terminationHandler = { [weak self] finished in
            guard let self else { return }
            self.lock.lock()
            self.exitStatus = finished.terminationStatus
            // A terminal has no end of file to wait for: the exit is the end.
            if self.reader != nil { self.openStreams = 0 }
            self.lock.unlock()
        }
    }

    deinit {
        reader?.cancel()
        if master >= 0 { close(master) }
    }

    func start() throws {
        do {
            try process.run()
        } catch {
            throw LaunchFailed(reason: error.localizedDescription)
        }
        reader?.resume()
    }

    private func readTerminal() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(master, &buffer, buffer.count)
        guard count > 0 else { return }
        let chunk = Data(buffer[0..<count])
        lock.lock()
        stdout.append(chunk)
        lock.unlock()
        // Prompt libraries ask the terminal where the cursor is (ESC [ 6 n) and
        // wait for the answer before reading a line; tdl's survey prompts do.
        if chunk.range(of: Data([0x1B, 0x5B, 0x36, 0x6E])) != nil { type("\u{1B}[1;1R") }
    }

    private func receive(_ handle: FileHandle, stdout isStdout: Bool) {
        let data = handle.availableData
        lock.lock()
        defer { lock.unlock() }
        if data.isEmpty {
            handle.readabilityHandler = nil
            openStreams -= 1
        } else if isStdout {
            stdout.append(data)
        } else {
            stderr.append(data)
        }
    }

    /// Writes to the tool's terminal.
    func type(_ text: String) {
        guard master >= 0 else { return }
        var bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeMutableBytes { write(master, $0.baseAddress! + offset, $0.count - offset) }
            if written <= 0 { break }
            offset += written
        }
        // A password may have lived in this buffer; do not leave it in freed memory.
        bytes.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    /// How much the tool has written so far, to look only at what comes after.
    var outputLength: Int {
        lock.lock()
        defer { lock.unlock() }
        return stdout.count
    }

    /// What the tool wrote after `mark`, with terminal escape sequences removed.
    func output(after mark: Int = 0) -> String {
        lock.lock()
        let data = stdout.count > mark ? stdout.suffix(from: stdout.startIndex + mark) : Data()
        lock.unlock()
        return Self.plain(String(decoding: data, as: UTF8.self))
    }

    var finished: Finished? {
        lock.lock()
        defer { lock.unlock() }
        guard let exitStatus, openStreams <= 0 else { return nil }
        return Finished(stdout: Self.plain(String(decoding: stdout, as: UTF8.self)),
                        stderr: Self.plain(String(decoding: stderr, as: UTF8.self)), status: exitStatus)
    }

    /// Polls until `check` returns a value. Throws `TimedOut` or
    /// `CancellationError`, stopping the tool either way.
    func wait<T>(timeout: Duration?, _ check: () throws -> T?) async throws -> T {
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
                throw TimedOut()
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Runs a command that needs no typing and returns everything it wrote.
    static func run(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                    timeout: Duration?) async throws -> Finished {
        let process = try ToolProcess(executable: executable, arguments: arguments, environment: environment, terminal: false)
        try process.start()
        return try await withTaskCancellationHandler {
            try await process.wait(timeout: timeout) { process.finished }
        } onCancel: {
            process.terminate()
        }
    }

    /// Text without CSI and OSC escape sequences or carriage returns.
    static func plain(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var iterator = text.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            guard scalar == "\u{1B}" else {
                if scalar != "\r" { result.append(scalar) }
                continue
            }
            guard let kind = iterator.next() else { break }
            if kind == "[" {
                // CSI: parameters, then one final byte in @ ... ~.
                while let next = iterator.next(), !(0x40...0x7E).contains(next.value) {}
            } else if kind == "]" {
                // OSC: up to BEL or ESC \.
                while let next = iterator.next() {
                    if next == "\u{07}" { break }
                    if next == "\u{1B}" { _ = iterator.next(); break }
                }
            }
        }
        return String(result)
    }
}
