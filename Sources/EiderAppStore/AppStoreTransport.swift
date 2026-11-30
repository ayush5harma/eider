import Foundation

// The HTTP seam of the App Store client. ipatool sends through a shared client
// and cookie jar (pkg/http); here the transport is a protocol so tests answer
// with canned responses, and the cookies live in the account's session instead
// of a jar on disk.

public struct AppStoreHTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: String = "GET", url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct AppStoreHTTPResponse: Sendable, Equatable {
    public var statusCode: Int
    /// As the server sent them; look names up with `header(_:)`. Several Set-Cookie
    /// headers arrive joined by commas, as `HTTPURLResponse.allHeaderFields` joins them.
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public protocol AppStoreTransport: Sendable {
    /// Sends one request. Must not follow redirects (sign-in follows Apple's pod
    /// redirects itself, keeping the body) and must not store or add cookies.
    func send(_ request: AppStoreHTTPRequest) async throws -> AppStoreHTTPResponse

    /// One request whose answer must have `status` and a body of at most
    /// `maxBodyBytes`, checked before the body is read: range reads go through it,
    /// so a server that ignores Range cannot make the client buffer a whole IPA.
    func send(_ request: AppStoreHTTPRequest, expectingStatus status: Int, maxBodyBytes: Int) async throws
        -> AppStoreHTTPResponse

    /// Streams a GET to `file` without holding the body in memory. When `file`
    /// already has bytes it asks for the rest with a Range header and appends on
    /// 206; on 200 it starts the file over. Reports bytes in the file and the
    /// expected total (-1 when unknown).
    func download(_ request: AppStoreHTTPRequest, to file: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws
}

extension AppStoreTransport {
    /// For transports that answer from memory (tests): the checks without the early stop.
    public func send(_ request: AppStoreHTTPRequest, expectingStatus status: Int, maxBodyBytes: Int) async throws
        -> AppStoreHTTPResponse {
        let response = try await send(request)
        guard response.statusCode == status, response.body.count <= maxBodyBytes else {
            throw URLError(.badServerResponse)
        }
        return response
    }
}

/// Descriptions name the endpoint, the header names and the body size only:
/// requests carry X-Token, cookies and, on sign-in, the password.
extension AppStoreHTTPRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "\(method) \(url.scheme ?? "")://\(url.host ?? "")\(url.path) headers: \(headers.keys.sorted()) "
            + "body: \(body?.count ?? 0) bytes"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["request": description], displayStyle: .struct)
    }
}

/// The real transport, on an ephemeral URLSession with cookies off.
public final class URLSessionAppStoreTransport: AppStoreTransport, @unchecked Sendable {
    // URLSession is thread-safe; the class holds nothing else that changes.
    private let session: URLSession
    private let configuration: URLSessionConfiguration

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let configuration = configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.configuration = configuration
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: AppStoreHTTPRequest) async throws -> AppStoreHTTPResponse {
        let (data, response) = try await session.data(for: Self.urlRequest(request), delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return AppStoreHTTPResponse(statusCode: http.statusCode, headers: Self.headers(of: http), body: data)
    }

    public func send(_ request: AppStoreHTTPRequest, expectingStatus status: Int, maxBodyBytes: Int) async throws
        -> AppStoreHTTPResponse {
        let (bytes, response) = try await session.bytes(for: Self.urlRequest(request), delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse, http.statusCode == status,
              http.expectedContentLength <= Int64(maxBodyBytes) else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        // Small bodies only (a ZIP tail, central directory or Info.plist), so byte-wise reading is cheap here.
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count > maxBodyBytes {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
        }
        return AppStoreHTTPResponse(statusCode: http.statusCode, headers: Self.headers(of: http), body: body)
    }

    public func download(_ request: AppStoreHTTPRequest, to file: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let offset = Int64(try handle.seekToEnd())

        var urlRequest = Self.urlRequest(request)
        // Byte counts only add up on the raw body.
        urlRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { urlRequest.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }

        // A data delegate gets the body in the chunks URLSession receives, so a
        // multi-GB IPA goes to disk without passing through memory as a whole or
        // byte by byte (URLSession.AsyncBytes iterates single bytes).
        let writer = StreamingWriter(handle: handle, offset: offset, progress: progress)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let downloads = URLSession(configuration: configuration, delegate: writer, delegateQueue: queue)
        defer { downloads.finishTasksAndInvalidate() }
        let outcome = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                writer.start(downloads.dataTask(with: urlRequest), continuation: continuation)
            }
        } onCancel: {
            writer.cancel()
        }
        if outcome == .restart {
            try handle.truncate(atOffset: 0)
            try handle.close()
            try await download(request, to: file, progress: progress)
        }
    }

    private static func urlRequest(_ request: AppStoreHTTPRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.httpShouldHandleCookies = false
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        return urlRequest
    }

    private static func headers(of response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String { headers[key] = "\(value)" }
        }
        return headers
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// Writes a download's body to a file as it arrives. URLSession calls it on one
/// serial queue; `cancel` comes from the task's cancellation handler, so the
/// shared state is behind a lock.
private final class StreamingWriter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome { case done, restart }

    private let handle: FileHandle
    private let offset: Int64
    private let progress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<Outcome, Error>?
    private var cancelled = false
    private var failure: Error?
    private var outcome = Outcome.done
    private var written: Int64 = 0
    private var total: Int64 = -1

    init(handle: FileHandle, offset: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.handle = handle
        self.offset = offset
        self.progress = progress
    }

    func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Outcome, Error>) {
        lock.lock()
        self.task = task
        self.continuation = continuation
        let cancelled = self.cancelled
        lock.unlock()
        if cancelled { task.cancel() } else { task.resume() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            fail(URLError(.badServerResponse))
            return completionHandler(.cancel)
        }
        let range = ContentRange(http.value(forHTTPHeaderField: "Content-Range"))
        switch http.statusCode {
        case 206 where range?.start == offset:
            written = offset
            total = range?.total ?? -1
        case 200:
            do { try handle.truncate(atOffset: 0) } catch {
                fail(error)
                return completionHandler(.cancel)
            }
            written = 0
            total = http.expectedContentLength
        case 416 where offset > 0:
            // Asked past the end: done when the file is exactly the resource, else start over.
            if let size = range?.total, size == offset {
                progress(size, size)
            } else {
                outcome = .restart
            }
            return completionHandler(.cancel)
        default:
            fail(URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
            return completionHandler(.cancel)
        }
        progress(written, total)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
        } catch {
            fail(error)
            return dataTask.cancel()
        }
        written += Int64(data.count)
        progress(written, total)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let failure = self.failure
        let cancelled = self.cancelled
        lock.unlock()
        if cancelled {
            continuation?.resume(throwing: CancellationError())
        } else if let failure {
            continuation?.resume(throwing: failure)
        } else if let error, (error as? URLError)?.code != .cancelled {
            continuation?.resume(throwing: error)
        } else if error == nil, total >= 0, written != total {
            continuation?.resume(throwing: URLError(.networkConnectionLost))
        } else {
            continuation?.resume(returning: outcome)
        }
    }

    private func fail(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        lock.unlock()
    }
}

/// `Content-Range: bytes 0-0/1234` or `bytes */1234`.
struct ContentRange: Equatable {
    let start: Int64?
    let end: Int64?
    let total: Int64?

    init?(_ header: String?) {
        guard let header = header?.trimmingCharacters(in: .whitespaces), header.hasPrefix("bytes ") else { return nil }
        let parts = header.dropFirst("bytes ".count).split(separator: "/", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        total = parts[1] == "*" ? nil : Int64(parts[1])
        if parts[0] == "*" {
            start = nil
            end = nil
            return
        }
        let bounds = parts[0].split(separator: "-", maxSplits: 1)
        guard bounds.count == 2, let first = Int64(bounds[0]), let last = Int64(bounds[1]), first <= last else {
            return nil
        }
        start = first
        end = last
    }
}
