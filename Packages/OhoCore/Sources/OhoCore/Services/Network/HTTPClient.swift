import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Errors thrown by `SourceHTTPClient` and `HTTPTransport` implementations.
public enum HTTPClientError: Error, Sendable, Equatable {
    case invalidURL(String)
    case unsupportedScheme(String)
    case embeddedCredentials
    case unsupportedMethod(String)
    case requestBodyTooLarge(limitBytes: Int, actualBytes: Int)
    case responseBodyTooLarge(limitBytes: Int, actualBytes: Int)
    case tooManyRedirects(maxRedirects: Int)
    case invalidRedirectLocation(String)
    case limitExceeded(String)
    case timeout
    case networkError(String)
}

/// Request parameters for `HTTPTransport` and `SourceHTTPClient`.
public struct HTTPRequestOptions: Sendable {
    public static let allowedMethods: Set<String> = [
        "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS",
    ]
    public static let minTimeoutSeconds: TimeInterval = 0.001
    public static let maxTimeoutSeconds: TimeInterval = 25.0
    public static let defaultTimeoutSeconds: TimeInterval = 25.0
    public static let maxRequestBodyBytes: Int = 8 * 1024 * 1024
    public static let defaultMaxResponseBytes: Int = 8 * 1024 * 1024
    public static let maxBinaryResponseBytes: Int = 64 * 1024 * 1024

    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    public var timeoutSeconds: TimeInterval
    public var maxResponseBytes: Int

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeoutSeconds: TimeInterval = Self.defaultTimeoutSeconds,
        maxResponseBytes: Int = Self.defaultMaxResponseBytes
    ) {
        self.url = url
        self.method = method.uppercased()
        self.headers = headers
        self.body = body
        self.timeoutSeconds = min(max(timeoutSeconds, Self.minTimeoutSeconds), Self.maxTimeoutSeconds)
        self.maxResponseBytes = max(0, maxResponseBytes)
    }
}

/// Raw HTTP response returned by `HTTPTransport` and `SourceHTTPClient`.
public struct HTTPResponseData: Sendable {
    public var statusCode: Int
    public var url: URL
    public var headers: [String: [String]]
    public var body: Data

    public init(
        statusCode: Int,
        url: URL,
        headers: [String: [String]] = [:],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.url = url
        self.headers = headers
        self.body = body
    }

    /// Returns all header values matching `name` case-insensitively.
    public func headerValues(for name: String) -> [String] {
        let lower = name.lowercased()
        var results: [String] = []
        for (key, values) in headers where key.lowercased() == lower {
            results.append(contentsOf: values)
        }
        return results
    }
}

/// Underlying transport abstraction for sending a single HTTP request without automatic redirects.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData
}

/// Rate-limited, cookie-aware, manual-redirect HTTP client enforcing `oho.http` rules.
public actor SourceHTTPClient {
    public static let maxConcurrentRequests = 8
    public static let maxQueuedRequests = 64
    public static let maxRedirects = 5

    private let transport: HTTPTransport
    public let cookieJar: CookieJar

    private var activeRequests = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(
        transport: HTTPTransport = URLSessionHTTPTransport(),
        cookieJar: CookieJar = CookieJar()
    ) {
        self.transport = transport
        self.cookieJar = cookieJar
    }

    public func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        try Self.validateURL(request.url)

        let method = request.method.uppercased()
        guard HTTPRequestOptions.allowedMethods.contains(method) else {
            throw HTTPClientError.unsupportedMethod(method)
        }

        if let body = request.body, body.count > HTTPRequestOptions.maxRequestBodyBytes {
            throw HTTPClientError.requestBodyTooLarge(
                limitBytes: HTTPRequestOptions.maxRequestBodyBytes,
                actualBytes: body.count
            )
        }

        try await acquireSlot()
        defer { releaseSlot() }

        var currentURL = request.url
        var currentMethod = method
        var currentHeaders = request.headers
        var currentBody = request.body
        let clampedTimeout = min(
            max(request.timeoutSeconds, HTTPRequestOptions.minTimeoutSeconds),
            HTTPRequestOptions.maxTimeoutSeconds
        )

        var redirectCount = 0

        while true {
            var hopHeaders = currentHeaders
            if let cookieHeader = await cookieJar.cookieHeader(for: currentURL) {
                Self.mergeCookieHeader(cookieHeader, into: &hopHeaders)
            }

            let hopRequest = HTTPRequestOptions(
                url: currentURL,
                method: currentMethod,
                headers: hopHeaders,
                body: currentBody,
                timeoutSeconds: clampedTimeout,
                maxResponseBytes: request.maxResponseBytes
            )

            let response = try await transport.send(hopRequest)

            if response.body.count > request.maxResponseBytes {
                throw HTTPClientError.responseBodyTooLarge(
                    limitBytes: request.maxResponseBytes,
                    actualBytes: response.body.count
                )
            }

            let setCookies = response.headerValues(for: "Set-Cookie")
            if !setCookies.isEmpty {
                await cookieJar.storeResponseHeaders(setCookies, for: currentURL)
            }

            guard Self.isRedirectStatus(response.statusCode),
                let rawLocation = response.headerValues(for: "Location").first?.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),
                !rawLocation.isEmpty
            else {
                return response
            }

            if redirectCount >= Self.maxRedirects {
                throw HTTPClientError.tooManyRedirects(maxRedirects: Self.maxRedirects)
            }

            guard let nextURL = URL(string: rawLocation, relativeTo: currentURL)?.absoluteURL else {
                throw HTTPClientError.invalidRedirectLocation(rawLocation)
            }

            try Self.validateURL(nextURL)

            if !Self.isSameOrigin(currentURL, nextURL) {
                Self.stripHeaders(["authorization", "cookie", "proxy-authorization"], from: &currentHeaders)
            }

            if (response.statusCode == 303 && currentMethod != "HEAD")
                || ((response.statusCode == 301 || response.statusCode == 302) && currentMethod == "POST")
            {
                currentMethod = "GET"
                currentBody = nil
                Self.stripHeaders(["content-type", "content-length"], from: &currentHeaders)
            }

            currentURL = nextURL
            redirectCount += 1
        }
    }

    // MARK: - Concurrency Limiter

    private func acquireSlot() async throws {
        if activeRequests < Self.maxConcurrentRequests {
            activeRequests += 1
            return
        }
        if waiters.count >= Self.maxQueuedRequests {
            throw HTTPClientError.limitExceeded(
                "HTTP request queue limit of \(Self.maxQueuedRequests) exceeded."
            )
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeRequests = max(0, activeRequests - 1)
        }
    }

    // MARK: - Validation & Header Helpers

    private static func validateURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased() else {
            throw HTTPClientError.invalidURL(url.absoluteString)
        }
        guard scheme == "http" || scheme == "https" else {
            throw HTTPClientError.unsupportedScheme(scheme)
        }
        guard let host = url.host, !host.isEmpty else {
            throw HTTPClientError.invalidURL(url.absoluteString)
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.user != nil || components.password != nil
        {
            throw HTTPClientError.embeddedCredentials
        }
    }

    private static func isRedirectStatus(_ statusCode: Int) -> Bool {
        statusCode == 301 || statusCode == 302 || statusCode == 303 || statusCode == 307 || statusCode == 308
    }

    private static func effectivePort(for url: URL) -> Int {
        if let port = url.port {
            return port
        }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    private static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && effectivePort(for: lhs) == effectivePort(for: rhs)
    }

    private static func stripHeaders(_ lowerNames: Set<String>, from headers: inout [String: String]) {
        headers = headers.filter { !lowerNames.contains($0.key.lowercased()) }
    }

    private static func mergeCookieHeader(_ jarHeader: String, into headers: inout [String: String]) {
        let existingKey = headers.keys.first { $0.lowercased() == "cookie" }
        guard let existingKey, let existingValue = headers[existingKey], !existingValue.isEmpty else {
            headers["Cookie"] = jarHeader
            return
        }
        headers[existingKey] = "\(existingValue); \(jarHeader)"
    }
}

/// `URLSession`-backed `HTTPTransport` that disables automatic redirects so
/// `SourceHTTPClient` can manage redirects and cookies per hop.
public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    private let delegate: NoRedirectDelegate

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        let delegate = NoRedirectDelegate()
        self.delegate = delegate
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = request.timeoutSeconds
        urlRequest.httpBody = request.body
        urlRequest.httpShouldHandleCookies = false
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        final class TaskBox: @unchecked Sendable {
            private let lock = NSLock()
            private var task: URLSessionDataTask?
            private var cancelled = false

            func set(_ task: URLSessionDataTask) {
                let shouldCancel: Bool = lock.withLock {
                    self.task = task
                    return cancelled
                }
                if shouldCancel {
                    task.cancel()
                }
            }

            func cancel() {
                let active: URLSessionDataTask? = lock.withLock {
                    cancelled = true
                    return task
                }
                active?.cancel()
            }
        }
        let taskBox = TaskBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: urlRequest) { data, response, error in
                    if let error {
                        let nsError = error as NSError
                        if nsError.code == NSURLErrorTimedOut {
                            continuation.resume(throwing: HTTPClientError.timeout)
                        } else {
                            continuation.resume(throwing: HTTPClientError.networkError(error.localizedDescription))
                        }
                        return
                    }
                    guard let httpResponse = response as? HTTPURLResponse else {
                        continuation.resume(throwing: HTTPClientError.networkError("Non-HTTP response received."))
                        return
                    }
                    let headers = Self.extractHeaders(from: httpResponse)
                    let finalURL = httpResponse.url ?? request.url
                    continuation.resume(
                        returning: HTTPResponseData(
                            statusCode: httpResponse.statusCode,
                            url: finalURL,
                            headers: headers,
                            body: data ?? Data()
                        )
                    )
                }
                taskBox.set(task)
                task.resume()
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    private static func extractHeaders(from response: HTTPURLResponse) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            let key = String(describing: rawKey)
            let value = String(describing: rawValue)
            result[key, default: []].append(value)
        }
        return result
    }
}
