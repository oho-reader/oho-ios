import Foundation

/// Dispatches all `globalThis.oho.*` host calls for a single isolated source instance.
public actor SourceHost {
    public static let maxKeyLength = 128
    public static let maxJSONBytes = 256 * 1024

    public let sourceId: String
    public let httpClient: SourceHTTPClient
    public let htmlService: CachedHTMLQueryService
    public let cookieJar: CookieJar
    public let secretsStore: any SourceSecretsStore
    public let stateStore: any SourceStateStore
    public let cryptoService: SourceCryptoService
    public let imageService: (any ImageHostService)?
    public let webViewService: (any SourceWebViewService)?
    public let budget: SourceCallBudget
    public let log: AppLog?

    private let settingsReader: @Sendable (_ key: String) async throws -> JSONValue?
    private let logHandler: @Sendable (_ message: String, _ fields: [String: JSONValue]) async -> Void
    private var loading = true

    public init(
        sourceId: String,
        httpClient: SourceHTTPClient? = nil,
        htmlService: CachedHTMLQueryService = CachedHTMLQueryService(),
        cookieJar: CookieJar = CookieJar(),
        secretsStore: any SourceSecretsStore = InMemorySourceSecretsStore(),
        stateStore: any SourceStateStore = InMemorySourceStateStore(),
        cryptoService: SourceCryptoService = .shared,
        imageService: (any ImageHostService)? = nil,
        webViewService: (any SourceWebViewService)? = nil,
        budget: SourceCallBudget = SourceCallBudget(),
        log: AppLog? = nil,
        settingsReader: @escaping @Sendable (_ key: String) async throws -> JSONValue? = { _ in nil },
        logHandler: @escaping @Sendable (_ message: String, _ fields: [String: JSONValue]) async -> Void = { _, _ in }
    ) {
        self.sourceId = sourceId
        self.cookieJar = cookieJar
        self.httpClient = httpClient ?? SourceHTTPClient(cookieJar: cookieJar)
        self.htmlService = htmlService
        self.secretsStore = secretsStore
        self.stateStore = stateStore
        self.cryptoService = cryptoService
        self.imageService = imageService
        self.webViewService = webViewService
        self.budget = budget
        self.log = log
        self.settingsReader = settingsReader
        self.logHandler = logHandler
    }

    public var isLoading: Bool {
        loading
    }

    public func setLoading(_ value: Bool) {
        loading = value
    }

    /// Handles a single host call coming from the JS bridge.
    public func handle(method: String, args: SourceHostBridgeValue) async throws -> SourceHostBridgeValue {
        if loading {
            throw SourceException(
                code: "notReady",
                message: "Host calls are not allowed during source load"
            )
        }

        let payload = args.jsonValue?.objectValue ?? [:]

        switch method {
        case "http.request":
            return try await handleHTTPRequest(payload)
        case "html.select":
            return try await handleHTMLSelect(payload)
        case "html.query":
            return try await handleHTMLQuery(payload)
        case "settings.get":
            return try await handleSettingsGet(payload)
        case "store.get":
            return try await handleStoreGet(payload)
        case "store.set":
            return try await handleStoreSet(payload)
        case "store.remove":
            return try await handleStoreRemove(payload)
        case "cookies.get":
            return try await handleCookiesGet(payload)
        case "cookies.set":
            return try await handleCookiesSet(payload)
        case "cookies.clear":
            await cookieJar.clear()
            return .json(.null)
        case "webview.open":
            return try await handleWebViewOpen(payload)
        case "crypto.encode":
            return try await handleCryptoEncode(payload)
        case "crypto.decode":
            return try await handleCryptoDecode(payload, rawBytes: args.bytesValue)
        case "crypto.md5":
            return try await handleCryptoMD5(payload, rawBytes: args.bytesValue)
        case "crypto.sha256":
            return try await handleCryptoSHA256(payload, rawBytes: args.bytesValue)
        case "crypto.hmacSha256":
            return try await handleCryptoHMACSHA256(payload)
        case "crypto.aesEcbDecrypt":
            return try await handleCryptoAESECBDecrypt(payload)
        case "image.info":
            return try await handleImageInfo(payload, rawBytes: args.bytesValue)
        case "image.compose":
            return try await handleImageCompose(payload)
        case "log":
            return await handleLog(payload)
        default:
            throw SourceException(code: "unsupported", message: "Unsupported host method: \(method)")
        }
    }

    // MARK: - HTTP

    private func handleHTTPRequest(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let rawURL = try SourceConstraints.sourceString(payload["url"], label: "http.url")
        guard let url = URL(string: rawURL) else {
            throw SourceException(code: "invalidData", message: "Invalid HTTP URL: \(rawURL)")
        }
        let method = payload["method"]?.stringValue?.uppercased() ?? "GET"
        var headers: [String: String] = [:]
        if let rawHeaders = payload["headers"]?.objectValue {
            for (k, v) in rawHeaders {
                if let str = v.stringValue {
                    headers[k] = str
                }
            }
        }
        let bodyData = try extractOptionalBody(payload["body"])
        let timeoutSeconds: TimeInterval
        if let rawTimeoutMs = payload["timeoutMs"], !rawTimeoutMs.isNull {
            guard let ms = rawTimeoutMs.intValue, (1...25_000).contains(ms) else {
                throw SourceException(code: "invalidData", message: "http.timeoutMs must be an integer between 1 and 25000")
            }
            timeoutSeconds = Double(ms) / 1000.0
        } else {
            timeoutSeconds = HTTPRequestOptions.defaultTimeoutSeconds
        }
        let responseType = payload["responseType"]?.stringValue?.lowercased() ?? "text"
        let maxResponseBytes =
            responseType == "bytes"
            ? HTTPRequestOptions.maxBinaryResponseBytes
            : HTTPRequestOptions.defaultMaxResponseBytes

        let request = HTTPRequestOptions(
            url: url,
            method: method,
            headers: headers,
            body: bodyData,
            timeoutSeconds: timeoutSeconds,
            maxResponseBytes: maxResponseBytes
        )

        let startedAt = Date()
        let response: HTTPResponseData
        do {
            response = try await httpClient.send(request)
        } catch let error as HTTPClientError {
            let mapped = mapHTTPError(error)
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            await log?.error(
                tag: "http",
                message: "HTTP \(method) failed (\(mapped.code))",
                sourceId: sourceId,
                fields: [
                    "method": method,
                    "url": rawURL,
                    "code": mapped.code,
                    "durationMs": "\(elapsedMs)",
                ],
                error: mapped.message
            )
            throw mapped
        }

        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        if response.statusCode >= 400 {
            await log?.warning(
                tag: "http",
                message: "HTTP \(method) \(response.statusCode)",
                sourceId: sourceId,
                fields: [
                    "method": method,
                    "url": response.url.absoluteString,
                    "status": "\(response.statusCode)",
                    "bytes": "\(response.body.count)",
                    "durationMs": "\(elapsedMs)",
                ]
            )
        } else {
            await log?.debug(
                tag: "http",
                message: "HTTP \(method) \(response.statusCode)",
                sourceId: sourceId,
                fields: [
                    "method": method,
                    "url": response.url.absoluteString,
                    "status": "\(response.statusCode)",
                    "bytes": "\(response.body.count)",
                    "durationMs": "\(elapsedMs)",
                ]
            )
        }

        var responseHeaders: [String: JSONValue] = [:]
        for (key, values) in response.headers {
            responseHeaders[key.lowercased()] = .array(values.map { .string($0) })
        }

        switch responseType {
        case "bytes":
            let bodyBase64 = response.body.base64EncodedString()
            return .json(
                .object([
                    "status": .int(Int64(response.statusCode)),
                    "url": .string(response.url.absoluteString),
                    "headers": .object(responseHeaders),
                    "bodyBase64": .string(bodyBase64),
                    "body": .object(["__ohoBytes__": .string(bodyBase64)]),
                ]))
        case "json":
            let parsedBody: JSONValue
            if response.body.isEmpty {
                throw SourceException(code: "invalidData", message: "Response is not valid JSON")
            } else {
                do {
                    parsedBody = try JSONValue.parse(data: response.body)
                } catch {
                    throw SourceException(code: "invalidData", message: "Response is not valid JSON")
                }
            }
            return .json(
                .object([
                    "status": .int(Int64(response.statusCode)),
                    "url": .string(response.url.absoluteString),
                    "headers": .object(responseHeaders),
                    "body": parsedBody,
                    "data": parsedBody,
                ]))
        default:
            let text = String(decoding: response.body, as: UTF8.self)
            return .json(
                .object([
                    "status": .int(Int64(response.statusCode)),
                    "url": .string(response.url.absoluteString),
                    "headers": .object(responseHeaders),
                    "body": .string(text),
                    "text": .string(text),
                ]))
        }
    }

    private func extractOptionalBody(_ raw: JSONValue?) throws -> Data? {
        guard let raw, !raw.isNull else { return nil }
        if let taggedBytes = extractTaggedBytes(raw) {
            return taggedBytes
        }
        if let str = raw.stringValue {
            return Data(str.utf8)
        }
        if let bytes = tryExtractBytes(raw) {
            return bytes
        }
        if case .object = raw {
            return try raw.encodeData()
        }
        if case .array = raw {
            return try raw.encodeData()
        }
        throw SourceException(code: "invalidData", message: "Unsupported HTTP request body")
    }

    private func mapHTTPError(_ error: HTTPClientError) -> SourceException {
        switch error {
        case .timeout:
            return SourceException(code: "timeout", message: "HTTP request timed out")
        case .limitExceeded(let message):
            return SourceException(code: "busy", message: message)
        case .invalidURL(let raw):
            return SourceException(code: "invalidData", message: "Invalid URL: \(raw)")
        case .unsupportedScheme(let scheme):
            return SourceException(code: "invalidData", message: "Unsupported URL scheme: \(scheme)")
        case .embeddedCredentials:
            return SourceException(code: "invalidData", message: "URL must not contain embedded credentials")
        case .unsupportedMethod(let method):
            return SourceException(code: "invalidData", message: "Unsupported HTTP method: \(method)")
        case .requestBodyTooLarge(let limit, let actual):
            return SourceException(
                code: "limitExceeded",
                message: "Request body \(actual) exceeds limit \(limit)"
            )
        case .responseBodyTooLarge(let limit, let actual):
            return SourceException(
                code: "limitExceeded",
                message: "Response body \(actual) exceeds limit \(limit)"
            )
        case .tooManyRedirects(let max):
            return SourceException(code: "networkError", message: "Too many redirects (max \(max))")
        case .invalidRedirectLocation(let loc):
            return SourceException(code: "networkError", message: "Invalid redirect location: \(loc)")
        case .networkError(let message):
            return SourceException(code: "networkError", message: message)
        }
    }

    // MARK: - HTML

    private func handleHTMLSelect(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let html = payload["html"]?.stringValue ?? ""
        let selector = try SourceConstraints.sourceString(payload["selector"], label: "html.selector")
        let includeHTML = payload["includeHtml"]?.boolValue ?? payload["includeHTML"]?.boolValue ?? true
        let limit = payload["limit"]?.intValue ?? HTMLQuerySpec.maxLimit
        let spec = HTMLQuerySpec(selector: selector, includeHTML: includeHTML, limit: limit)
        do {
            let results = try await htmlService.select(html: html, spec: spec)
            return .json(.array(results.map(Self.encodeHTMLNode)))
        } catch let error as HTMLQueryError {
            throw mapHTMLError(error)
        }
    }

    private func handleHTMLQuery(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let html = payload["html"]?.stringValue ?? ""
        let rawQueries = try SourceConstraints.sourceList(payload["queries"], label: "html.queries")
        let defaultIncludeHTML = payload["includeHtml"]?.boolValue ?? payload["includeHTML"]?.boolValue ?? true
        let defaultLimit = payload["limit"]?.intValue ?? HTMLQuerySpec.maxLimit
        var specs: [HTMLQuerySpec] = []
        specs.reserveCapacity(rawQueries.count)
        for item in rawQueries {
            if let selector = item.stringValue {
                specs.append(
                    HTMLQuerySpec(
                        selector: selector,
                        includeHTML: defaultIncludeHTML,
                        limit: defaultLimit
                    ))
            } else if let obj = item.objectValue {
                let selector = try SourceConstraints.sourceString(obj["selector"], label: "html.selector")
                let includeHTML =
                    obj["includeHtml"]?.boolValue
                    ?? obj["includeHTML"]?.boolValue
                    ?? defaultIncludeHTML
                let limit = obj["limit"]?.intValue ?? defaultLimit
                specs.append(HTMLQuerySpec(selector: selector, includeHTML: includeHTML, limit: limit))
            } else {
                throw SourceException(code: "invalidData", message: "Invalid html.query item")
            }
        }
        do {
            let results = try await htmlService.query(html: html, specs: specs)
            return .json(.array(results.map { .array($0.map(Self.encodeHTMLNode)) }))
        } catch let error as HTMLQueryError {
            throw mapHTMLError(error)
        }
    }

    private static func encodeHTMLNode(_ node: HTMLNodeResult) -> JSONValue {
        var attrs: [String: JSONValue] = [:]
        for (k, v) in node.attributes {
            attrs[k] = .string(v)
        }
        var object: [String: JSONValue] = [
            "text": .string(node.text),
            "attributes": .object(attrs),
        ]
        if let html = node.html {
            object["html"] = .string(html)
        }
        return .object(object)
    }

    private func mapHTMLError(_ error: HTMLQueryError) -> SourceException {
        switch error {
        case .inputTooLarge(let limit, let actual):
            return SourceException(
                code: "limitExceeded",
                message: "HTML input \(actual) exceeds limit \(limit)"
            )
        case .invalidSelector(let selector):
            return SourceException(code: "invalidData", message: "Invalid CSS selector: \(selector)")
        }
    }

    // MARK: - Settings & Store

    private func handleSettingsGet(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let key = try validateKey(payload["key"], label: "settings.key")
        let value = try await settingsReader(key)
        return .json(value ?? .null)
    }

    private func handleStoreGet(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let namespace = try validateStoreNamespace(payload["namespace"])
        let key = try validateKey(payload["key"], label: "store.key")
        let raw: String?
        if namespace == "secret" {
            raw = try await secretsStore.get(sourceId: sourceId, key: key)
        } else {
            raw = try await stateStore.get(sourceId: sourceId, key: key)
        }
        guard let raw else { return .json(.null) }
        if let parsed = try? JSONValue.parse(string: raw) {
            return .json(parsed)
        }
        return .json(.string(raw))
    }

    private func handleStoreSet(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let namespace = try validateStoreNamespace(payload["namespace"])
        let key = try validateKey(payload["key"], label: "store.key")
        let value = payload["value"] ?? .null
        let encoded = try encodeBoundedJSON(value, label: "store.value")
        if namespace == "secret" {
            try await secretsStore.set(sourceId: sourceId, key: key, value: encoded)
        } else {
            try await stateStore.set(sourceId: sourceId, key: key, value: encoded)
        }
        return .json(.null)
    }

    private func handleStoreRemove(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let namespace = try validateStoreNamespace(payload["namespace"])
        let key = try validateKey(payload["key"], label: "store.key")
        if namespace == "secret" {
            try await secretsStore.remove(sourceId: sourceId, key: key)
        } else {
            try await stateStore.remove(sourceId: sourceId, key: key)
        }
        return .json(.null)
    }

    private func validateStoreNamespace(_ raw: JSONValue?) throws -> String {
        guard let ns = raw?.stringValue, ns == "state" || ns == "secret" else {
            throw SourceException(code: "invalidData", message: "store.namespace must be 'state' or 'secret'")
        }
        return ns
    }

    private func validateKey(_ raw: JSONValue?, label: String) throws -> String {
        let key = try SourceConstraints.sourceString(raw, label: label)
        if key.count > Self.maxKeyLength {
            throw SourceException(
                code: "invalidData",
                message: "\(label) exceeds maximum length of \(Self.maxKeyLength)"
            )
        }
        return key
    }

    private func encodeBoundedJSON(_ value: JSONValue, label: String) throws -> String {
        let data: Data
        do {
            data = try value.encodeData()
        } catch {
            throw SourceException(code: "invalidData", message: "\(label) must be valid JSON")
        }
        if data.count > Self.maxJSONBytes {
            throw SourceException(
                code: "limitExceeded",
                message: "\(label) exceeds maximum size of \(Self.maxJSONBytes) bytes"
            )
        }
        return String(data: data, encoding: .utf8) ?? "null"
    }

    // MARK: - Cookies

    private func handleCookiesGet(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let rawURL = try SourceConstraints.sourceString(payload["url"], label: "cookies.url")
        guard let url = URL(string: rawURL) else {
            throw SourceException(code: "invalidData", message: "Invalid cookie URL: \(rawURL)")
        }
        let cookies = await cookieJar.cookies(for: url)
        return .json(.array(cookies.map(Self.encodeCookie)))
    }

    private func handleCookiesSet(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let rawURL = try SourceConstraints.sourceString(payload["url"], label: "cookies.url")
        guard let url = URL(string: rawURL) else {
            throw SourceException(code: "invalidData", message: "Invalid cookie URL: \(rawURL)")
        }
        let rawCookies = try SourceConstraints.sourceList(payload["cookies"], label: "cookies.cookies")
        let defaultDomain = url.host?.lowercased() ?? ""
        var parsed: [StoredCookie] = []
        parsed.reserveCapacity(rawCookies.count)
        for item in rawCookies {
            let obj = try SourceConstraints.sourceObject(item, label: "cookie")
            let name = try SourceConstraints.sourceString(obj["name"], label: "cookie.name")
            let value = obj["value"]?.stringValue ?? ""
            let domain = obj["domain"]?.stringValue ?? defaultDomain
            let path = obj["path"]?.stringValue ?? "/"
            let isSecure = obj["secure"]?.boolValue ?? obj["isSecure"]?.boolValue ?? false
            let isHTTPOnly = obj["httpOnly"]?.boolValue ?? obj["isHTTPOnly"]?.boolValue ?? false
            var expiresAt: Date?
            if let expStr = obj["expires"]?.stringValue ?? obj["expiresAt"]?.stringValue {
                expiresAt = SourceConstraints.parseISODate(expStr)
            }
            parsed.append(
                StoredCookie(
                    name: name,
                    value: value,
                    domain: domain,
                    path: path,
                    isSecure: isSecure,
                    isHTTPOnly: isHTTPOnly,
                    expiresAt: expiresAt
                ))
        }
        do {
            try await cookieJar.setCookies(parsed, for: url)
        } catch let error as CookieJarError {
            throw SourceException(code: "invalidData", message: "Cookie error: \(error)")
        }
        return .json(.null)
    }

    private static func encodeCookie(_ cookie: StoredCookie) -> JSONValue {
        var obj: [String: JSONValue] = [
            "name": .string(cookie.name),
            "value": .string(cookie.value),
            "domain": .string(cookie.domain),
            "path": .string(cookie.path),
            "secure": .bool(cookie.isSecure),
            "httpOnly": .bool(cookie.isHTTPOnly),
        ]
        if let expiresAt = cookie.expiresAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            obj["expires"] = .string(formatter.string(from: expiresAt))
        }
        return .object(obj)
    }

    private static func encodeWebCookie(_ cookie: StoredCookie, fallbackURL: String) -> JSONValue {
        var obj = encodeCookie(cookie).objectValue ?? [:]
        let trimmedDomain = cookie.domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bareDomain = trimmedDomain.hasPrefix(".") ? String(trimmedDomain.dropFirst()) : trimmedDomain
        let resolvedURL: String
        if let parsed = URL(string: fallbackURL),
            let fallbackHost = parsed.host?.lowercased(),
            !bareDomain.isEmpty,
            fallbackHost == bareDomain
                || (trimmedDomain.hasPrefix(".") && fallbackHost.hasSuffix("." + bareDomain))
        {
            resolvedURL = fallbackURL
        } else if !bareDomain.isEmpty {
            let scheme = cookie.isSecure ? "https" : (URL(string: fallbackURL)?.scheme ?? "https")
            let path = cookie.path.hasPrefix("/") ? cookie.path : "/"
            resolvedURL = "\(scheme)://\(bareDomain)\(path)"
        } else {
            resolvedURL = fallbackURL
        }
        obj["url"] = .string(resolvedURL)
        return .object(obj)
    }

    // MARK: - WebView

    private func handleWebViewOpen(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        guard let webViewService else {
            throw SourceException(code: "unsupported", message: "WebView service is not available")
        }
        let url = try SourceConstraints.sourceString(payload["url"], label: "webview.url")
        try SourceConstraints.validateSourceUrl(.string(url))
        let options = WebViewOpenOptions(
            url: url,
            title: payload["title"]?.stringValue,
            completionScript: payload["completionScript"]?.stringValue
        )

        await budget.pause()
        let result: WebViewOpenResult
        do {
            result = try await webViewService.open(sourceId: sourceId, options: options)
        } catch {
            await budget.resume()
            throw error
        }
        await budget.resume()

        let jsonObj: [String: JSONValue] = [
            "url": .string(result.url),
            "result": result.result.map { .object($0) } ?? .null,
            "cookies": .array(result.cookies.map { Self.encodeWebCookie($0, fallbackURL: result.url) }),
            "userAgent": .string(result.userAgent),
        ]
        let value = JSONValue.object(jsonObj)
        _ = try encodeBoundedJSON(value, label: "webview.result")
        return .json(value)
    }

    // MARK: - Crypto

    private func handleCryptoEncode(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let text = payload["text"]?.stringValue ?? ""
        let encoding = try parseEncoding(payload["encoding"]?.stringValue)
        do {
            let data = try await cryptoService.encode(text, encoding: encoding)
            return .bytes(data)
        } catch let error as CryptoError {
            throw mapCryptoError(error)
        }
    }

    private func handleCryptoDecode(
        _ payload: [String: JSONValue],
        rawBytes: Data?
    ) async throws -> SourceHostBridgeValue {
        let data = try extractRequiredBytes(payload["bytes"], rawBytes: rawBytes, label: "crypto.bytes")
        let encoding = try parseEncoding(payload["encoding"]?.stringValue)
        do {
            let text = try await cryptoService.decode(data, encoding: encoding)
            return .json(.string(text))
        } catch let error as CryptoError {
            throw mapCryptoError(error)
        }
    }

    private func handleCryptoMD5(
        _ payload: [String: JSONValue],
        rawBytes: Data?
    ) async throws -> SourceHostBridgeValue {
        let data = try extractRequiredBytes(payload["bytes"], rawBytes: rawBytes, label: "crypto.bytes")
        do {
            return .bytes(try await cryptoService.md5(data))
        } catch let error as CryptoError {
            throw mapCryptoError(error)
        }
    }

    private func handleCryptoSHA256(
        _ payload: [String: JSONValue],
        rawBytes: Data?
    ) async throws -> SourceHostBridgeValue {
        let data = try extractRequiredBytes(payload["bytes"], rawBytes: rawBytes, label: "crypto.bytes")
        do {
            return .bytes(try await cryptoService.sha256(data))
        } catch let error as CryptoError {
            throw mapCryptoError(error)
        }
    }

    private func handleCryptoHMACSHA256(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let data = try extractRequiredBytes(payload["bytes"] ?? payload["data"], rawBytes: nil, label: "crypto.bytes")
        let key = try extractRequiredBytes(payload["key"], rawBytes: nil, label: "crypto.key")
        do {
            return .bytes(try await cryptoService.hmacSHA256(data, key: key))
        } catch let error as CryptoError {
            throw mapCryptoError(error)
        }
    }

    private func handleCryptoAESECBDecrypt(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        let data = try extractRequiredBytes(payload["bytes"] ?? payload["data"], rawBytes: nil, label: "crypto.bytes")
        let key = try extractRequiredBytes(payload["key"], rawBytes: nil, label: "crypto.key")
        let paddingRaw = payload["padding"]?.stringValue?.lowercased() ?? "pkcs7"
        guard let padding = AESPadding(rawValue: paddingRaw) else {
            throw SourceException(code: "invalidData", message: "Unsupported AES padding: \(paddingRaw)")
        }
        do {
            return .bytes(try await cryptoService.aesECBDecrypt(data, key: key, padding: padding))
        } catch let error as CryptoError {
            throw mapCryptoError(error)
        }
    }

    private func parseEncoding(_ raw: String?) throws -> TextEncoding {
        let value = raw?.lowercased() ?? "utf8"
        guard let encoding = TextEncoding(rawValue: value) else {
            throw SourceException(code: "invalidData", message: "Unsupported encoding: \(value)")
        }
        return encoding
    }

    private func mapCryptoError(_ error: CryptoError) -> SourceException {
        switch error {
        case .busy:
            return SourceException(code: "busy", message: "Crypto service busy")
        case .limitExceeded(let message):
            return SourceException(code: "limitExceeded", message: message)
        case .cancelled:
            return SourceException(code: "cancelled", message: "Crypto operation cancelled")
        case .invalidData(let message):
            return SourceException(code: "invalidData", message: message)
        default:
            return SourceException(code: "invalidData", message: "Crypto error: \(error)")
        }
    }

    // MARK: - Image

    private func handleImageInfo(
        _ payload: [String: JSONValue],
        rawBytes: Data?
    ) async throws -> SourceHostBridgeValue {
        guard let imageService else {
            throw SourceException(code: "unsupported", message: "Image host service is not available")
        }
        let bytes = try extractRequiredBytes(payload["bytes"], rawBytes: rawBytes, label: "image.bytes")
        do {
            try ImageHostValidator.validateBytes(bytes)
            let dims = try await imageService.info(bytes: bytes)
            return .json(
                .object([
                    "width": .int(Int64(dims.width)),
                    "height": .int(Int64(dims.height)),
                ]))
        } catch let error as ImageHostError {
            throw mapImageError(error)
        }
    }

    private func handleImageCompose(_ payload: [String: JSONValue]) async throws -> SourceHostBridgeValue {
        guard let imageService else {
            throw SourceException(code: "unsupported", message: "Image host service is not available")
        }
        let bytes = try extractRequiredBytes(payload["bytes"], rawBytes: nil, label: "image.bytes")
        guard let width = payload["width"]?.intValue,
            let height = payload["height"]?.intValue
        else {
            throw SourceException(code: "invalidData", message: "image.compose requires width and height")
        }
        let rawPieces = try SourceConstraints.sourceList(payload["pieces"], label: "image.pieces")
        let pieces = try rawPieces.map { item -> ImageComposePiece in
            let obj = try SourceConstraints.sourceObject(item, label: "image.piece")
            guard let sx = obj["sx"]?.intValue,
                let sy = obj["sy"]?.intValue,
                let w = obj["width"]?.intValue,
                let h = obj["height"]?.intValue,
                let dx = obj["dx"]?.intValue,
                let dy = obj["dy"]?.intValue
            else {
                throw SourceException(code: "invalidData", message: "Invalid image.compose piece")
            }
            return ImageComposePiece(sx: sx, sy: sy, width: w, height: h, dx: dx, dy: dy)
        }
        let format = payload["format"]?.stringValue ?? "jpeg"
        let quality = payload["quality"]?.intValue ?? 90
        let request = ImageComposeRequest(
            bytes: bytes,
            width: width,
            height: height,
            pieces: pieces,
            format: format,
            quality: quality
        )
        do {
            try ImageHostValidator.validateComposeRequest(request)
            let composed = try await imageService.compose(request)
            return .bytes(composed)
        } catch let error as ImageHostError {
            throw mapImageError(error)
        }
    }

    private func mapImageError(_ error: ImageHostError) -> SourceException {
        switch error {
        case .inputTooLarge, .imageTooLarge, .sideTooLarge, .copiedAreaTooLarge, .outputTooLarge:
            return SourceException(code: "limitExceeded", message: "Image error: \(error)")
        case .unsupportedFormat:
            return SourceException(code: "unsupported", message: "Image error: \(error)")
        case .busy:
            return SourceException(code: "busy", message: "Image service busy")
        case .invalidDimensions, .invalidPieceCount, .invalidPieceBounds, .invalidFormat, .invalidQuality:
            return SourceException(code: "invalidData", message: "Image error: \(error)")
        }
    }

    // MARK: - Log

    private func handleLog(_ payload: [String: JSONValue]) async -> SourceHostBridgeValue {
        let message = payload["message"]?.stringValue ?? ""
        let fields = payload["fields"]?.objectValue ?? [:]
        await logHandler(message, fields)
        return .json(.null)
    }

    // MARK: - Byte Conversion Helpers

    private func extractRequiredBytes(
        _ raw: JSONValue?,
        rawBytes: Data?,
        label: String
    ) throws -> Data {
        if let rawBytes {
            return rawBytes
        }
        if let extracted = tryExtractBytes(raw) {
            return extracted
        }
        throw SourceException(code: "invalidData", message: "\(label) must be bytes (array, base64, or Data)")
    }

    private func extractTaggedBytes(_ raw: JSONValue?) -> Data? {
        guard let obj = raw?.objectValue,
            obj.count == 1,
            let base64 = obj["__ohoBytes__"]?.stringValue
        else {
            return nil
        }
        return Data(base64Encoded: base64)
    }

    private func tryExtractBytes(_ raw: JSONValue?) -> Data? {
        guard let raw else { return nil }
        if let tagged = extractTaggedBytes(raw) {
            return tagged
        }
        if let array = raw.arrayValue {
            var data = Data()
            data.reserveCapacity(array.count)
            for item in array {
                guard let value = item.intValue, (0...255).contains(value) else {
                    return nil
                }
                data.append(UInt8(value))
            }
            return data
        }
        if let str = raw.stringValue, let decoded = Data(base64Encoded: str) {
            return decoded
        }
        return nil
    }
}
