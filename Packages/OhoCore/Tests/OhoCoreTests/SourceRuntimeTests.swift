import Foundation
import Testing

@testable import OhoCore

// MARK: - Test Doubles

private final class StubHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (HTTPRequestOptions) async throws -> HTTPResponseData
    private var recordedRequests: [HTTPRequestOptions] = []

    init(_ handler: @escaping @Sendable (HTTPRequestOptions) async throws -> HTTPResponseData) {
        self.handler = handler
    }

    func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        let currentHandler = lock.withLock {
            recordedRequests.append(request)
            return handler
        }
        return try await currentHandler(request)
    }

    var requests: [HTTPRequestOptions] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }
}

private actor MockWebViewService: SourceWebViewService {
    private let budget: SourceCallBudget
    private(set) var wasPausedDuringOpen = false
    private(set) var lastOptions: WebViewOpenOptions?
    private let response: WebViewOpenResult

    init(budget: SourceCallBudget, response: WebViewOpenResult) {
        self.budget = budget
        self.response = response
    }

    func open(sourceId: String, options: WebViewOpenOptions) async throws -> WebViewOpenResult {
        lastOptions = options
        wasPausedDuringOpen = await budget.isPaused
        return response
    }
}

private actor MockJSRuntime: JSRuntime {
    private let descriptorJSON: JSONValue
    private let invokeHandler:
        @Sendable (
            _ method: String,
            _ args: SourceHostBridgeValue,
            _ host: SourceHostHandler?
        ) async throws -> SourceHostBridgeValue
    private var hostHandler: SourceHostHandler?
    private var closed = false
    private(set) var invokedMethods: [String] = []

    init(
        descriptor: JSONValue,
        invokeHandler:
            @escaping @Sendable (
                _ method: String,
                _ args: SourceHostBridgeValue,
                _ host: SourceHostHandler?
            ) async throws -> SourceHostBridgeValue
    ) {
        self.descriptorJSON = descriptor
        self.invokeHandler = invokeHandler
    }

    func load(script: String, host: @escaping SourceHostHandler) async throws -> JSONValue {
        self.hostHandler = host
        return descriptorJSON
    }

    func invoke(method: String, args: SourceHostBridgeValue) async throws -> SourceHostBridgeValue {
        invokedMethods.append(method)
        return try await invokeHandler(method, args, hostHandler)
    }

    func close() async {
        closed = true
    }

    var isClosed: Bool {
        closed
    }
}

private struct MockJSRuntimeFactory: JSRuntimeFactory {
    let runtime: MockJSRuntime

    func start(sourceId: String) async throws -> any JSRuntime {
        runtime
    }
}

// MARK: - Helpers

private func makeManifest(id: String = "demo") -> SourceManifest {
    SourceManifest([
        "id": .string(id),
        "name": .string("Demo Source"),
        "version": .string("1.0.0"),
        "apiVersion": .int(1),
    ])
}

private func makeBaseDescriptor(
    methods: [String] = ["getComic", "getChapter", "resolveImage"],
    readingMode: String = "chapters",
    pagination: String = "page"
) -> JSONValue {
    .object([
        "methods": .array(methods.map { .string($0) }),
        "readingMode": .string(readingMode),
        "pagination": .string(pagination),
        "settings": .array([]),
        "explore": .array([]),
        "searchFilters": .array([]),
        "listFilters": .array([]),
    ])
}

// MARK: - SourceHost Tests

@Suite("SourceHost")
struct SourceHostTests {
    @Test("Rejects host calls while loading with notReady")
    func rejectsWhileLoading() async throws {
        let host = SourceHost(sourceId: "demo")
        #expect(await host.isLoading == true)

        do {
            _ = try await host.handle(method: "settings.get", args: .json(.object(["key": .string("a")])))
            Issue.record("Expected notReady error")
        } catch let error as SourceException {
            #expect(error.code == "notReady")
        }
    }

    @Test("Rejects unknown host methods with unsupported")
    func rejectsUnknownMethod() async throws {
        let host = SourceHost(sourceId: "demo")
        await host.setLoading(false)

        do {
            _ = try await host.handle(method: "unknown.op", args: .json(.object([:])))
            Issue.record("Expected unsupported error")
        } catch let error as SourceException {
            #expect(error.code == "unsupported")
        }
    }

    @Test("Dispatches http.request for text, json, and bytes")
    func httpRequestModes() async throws {
        let transport = StubHTTPTransport { request in
            if request.url.path == "/json" {
                return HTTPResponseData(
                    statusCode: 200,
                    url: request.url,
                    headers: ["Content-Type": ["application/json"]],
                    body: Data(#"{"ok":true,"count":3}"#.utf8)
                )
            }
            if request.url.path == "/bytes" {
                return HTTPResponseData(
                    statusCode: 200,
                    url: request.url,
                    body: Data([0xDE, 0xAD, 0xBE, 0xEF])
                )
            }
            return HTTPResponseData(
                statusCode: 200,
                url: request.url,
                body: Data("hello".utf8)
            )
        }
        let client = SourceHTTPClient(transport: transport)
        let host = SourceHost(sourceId: "demo", httpClient: client)
        await host.setLoading(false)

        let textRes = try await host.handle(
            method: "http.request",
            args: .json(.object(["url": .string("https://example.com/text"), "responseType": .string("text")]))
        )
        #expect(textRes.jsonValue?["body"]?.stringValue == "hello")

        let jsonRes = try await host.handle(
            method: "http.request",
            args: .json(.object(["url": .string("https://example.com/json"), "responseType": .string("json")]))
        )
        #expect(jsonRes.jsonValue?["body"]?["ok"]?.boolValue == true)
        #expect(jsonRes.jsonValue?["body"]?["count"]?.intValue == 3)

        let bytesRes = try await host.handle(
            method: "http.request",
            args: .json(.object(["url": .string("https://example.com/bytes"), "responseType": .string("bytes")]))
        )
        #expect(bytesRes.jsonValue?["bodyBase64"]?.stringValue == Data([0xDE, 0xAD, 0xBE, 0xEF]).base64EncodedString())
    }

    @Test("Dispatches html.select and html.query")
    func htmlSelectAndQuery() async throws {
        let host = SourceHost(sourceId: "demo")
        await host.setLoading(false)
        let html = #"<div><a class="item" href="/1">One</a><a class="item" href="/2">Two</a></div>"#

        let selectRes = try await host.handle(
            method: "html.select",
            args: .json(
                .object([
                    "html": .string(html),
                    "selector": .string("a.item"),
                ]))
        )
        let nodes = selectRes.jsonValue?.arrayValue ?? []
        #expect(nodes.count == 2)
        #expect(nodes[0]["text"]?.stringValue == "One")
        #expect(nodes[0]["attributes"]?["href"]?.stringValue == "/1")

        let queryRes = try await host.handle(
            method: "html.query",
            args: .json(
                .object([
                    "html": .string(html),
                    "queries": .array([.string("a.item")]),
                ]))
        )
        #expect(queryRes.jsonValue?.arrayValue?.first?.arrayValue?.count == 2)
    }

    @Test("Dispatches crypto md5, sha256, hmacSha256, and aesEcbDecrypt")
    func cryptoOperations() async throws {
        let host = SourceHost(sourceId: "demo")
        await host.setLoading(false)
        let input = Data("hello".utf8)

        let md5Res = try await host.handle(
            method: "crypto.md5",
            args: .bytes(input)
        )
        let md5Hex = try CryptoEncoding.decode(try #require(md5Res.bytesValue), encoding: .hex)
        #expect(md5Hex == "5d41402abc4b2a76b9719d911017c592")

        let shaRes = try await host.handle(
            method: "crypto.sha256",
            args: .bytes(input)
        )
        let shaHex = try CryptoEncoding.decode(try #require(shaRes.bytesValue), encoding: .hex)
        #expect(shaHex == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")

        let key = Data("secret-key".utf8)
        let hmacRes = try await host.handle(
            method: "crypto.hmacSha256",
            args: .json(
                .object([
                    "bytes": .string(input.base64EncodedString()),
                    "key": .string(key.base64EncodedString()),
                ]))
        )
        let expectedHmac = HMACSHA256.authenticate(input, key: key)
        #expect(hmacRes.bytesValue == expectedHmac)

        let aesKey = Data("0123456789abcdef".utf8)
        let plaintext = Data("hello oho reader".utf8)
        let ciphertext = try AES.ecbEncrypt(data: plaintext, key: aesKey, padding: .pkcs7)
        let decryptRes = try await host.handle(
            method: "crypto.aesEcbDecrypt",
            args: .json(
                .object([
                    "bytes": .string(ciphertext.base64EncodedString()),
                    "key": .string(aesKey.base64EncodedString()),
                    "padding": .string("pkcs7"),
                ]))
        )
        #expect(decryptRes.bytesValue == plaintext)
    }

    @Test("Dispatches cookies set, get, and clear")
    func cookiesLifecycle() async throws {
        let host = SourceHost(sourceId: "demo")
        await host.setLoading(false)

        _ = try await host.handle(
            method: "cookies.set",
            args: .json(
                .object([
                    "url": .string("https://example.com/"),
                    "cookies": .array([
                        .object(["name": .string("sid"), "value": .string("abc123")])
                    ]),
                ]))
        )
        let got = try await host.handle(
            method: "cookies.get",
            args: .json(.object(["url": .string("https://example.com/page")]))
        )
        #expect(got.jsonValue?.arrayValue?.count == 1)
        #expect(got.jsonValue?.arrayValue?.first?["value"]?.stringValue == "abc123")

        _ = try await host.handle(method: "cookies.clear", args: .json(.object([:])))
        let afterClear = try await host.handle(
            method: "cookies.get",
            args: .json(.object(["url": .string("https://example.com/page")]))
        )
        #expect(afterClear.jsonValue?.arrayValue?.isEmpty == true)
    }

    @Test("Decodes malformed UTF-8 HTTP text lossily and derives per-domain WebView cookie URLs")
    func httpLossyUTF8AndWebViewCookieURLs() async throws {
        struct StubTransport: HTTPTransport {
            func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
                // Valid HTML containing a single invalid UTF-8 byte (0xFF)
                var body = Data("<html><body><div id=\"nb\">OK</div>".utf8)
                body.append(0xFF)
                body.append(Data("</body></html>".utf8))
                return HTTPResponseData(statusCode: 200, url: request.url, headers: [:], body: body)
            }
        }
        struct StubWebView: SourceWebViewService {
            func open(sourceId: String, options: WebViewOpenOptions) async throws -> WebViewOpenResult {
                WebViewOpenResult(
                    url: "https://forums.e-hentai.org/index.php",
                    cookies: [
                        StoredCookie(name: "ipb_member_id", value: "12345", domain: ".e-hentai.org", path: "/", isSecure: true),
                        StoredCookie(name: "ipb_pass_hash", value: "deadbeef", domain: "e-hentai.org", path: "/", isSecure: true),
                        StoredCookie(name: "igneous", value: "abcd", domain: ".exhentai.org", path: "/", isSecure: true),
                    ],
                    userAgent: "TestUA"
                )
            }
        }
        let client = SourceHTTPClient(transport: StubTransport())
        let host = SourceHost(sourceId: "ehentai", httpClient: client, webViewService: StubWebView())
        await host.setLoading(false)

        let httpRes = try await host.handle(
            method: "http.request",
            args: .json(.object(["url": .string("https://e-hentai.org/")]))
        )
        let bodyText = httpRes.jsonValue?["body"]?.stringValue ?? ""
        #expect(bodyText.contains("id=\"nb\""))

        let webRes = try await host.handle(
            method: "webview.open",
            args: .json(.object(["url": .string("https://forums.e-hentai.org/index.php?act=Login&CODE=00")]))
        )
        let cookies = webRes.jsonValue?["cookies"]?.arrayValue ?? []
        let urlByName = Dictionary(uniqueKeysWithValues: cookies.compactMap { item -> (String, String)? in
            guard let name = item["name"]?.stringValue, let url = item["url"]?.stringValue else { return nil }
            return (name, url)
        })
        #expect(urlByName["ipb_member_id"] == "https://forums.e-hentai.org/index.php")
        #expect(urlByName["ipb_pass_hash"] == "https://e-hentai.org/")
        #expect(urlByName["igneous"] == "https://exhentai.org/")
    }

    @Test("Dispatches store operations for state and secret namespaces")
    func storeNamespaces() async throws {
        let secrets = InMemorySourceSecretsStore()
        let state = InMemorySourceStateStore()
        let host = SourceHost(sourceId: "demo", secretsStore: secrets, stateStore: state)
        await host.setLoading(false)

        _ = try await host.handle(
            method: "store.set",
            args: .json(
                .object([
                    "namespace": .string("state"),
                    "key": .string("cursor"),
                    "value": .string("page-2"),
                ]))
        )
        _ = try await host.handle(
            method: "store.set",
            args: .json(
                .object([
                    "namespace": .string("secret"),
                    "key": .string("token"),
                    "value": .string("xyz"),
                ]))
        )

        let stateVal = try await host.handle(
            method: "store.get",
            args: .json(.object(["namespace": .string("state"), "key": .string("cursor")]))
        )
        let secretVal = try await host.handle(
            method: "store.get",
            args: .json(.object(["namespace": .string("secret"), "key": .string("token")]))
        )
        #expect(stateVal.jsonValue?.stringValue == "page-2")
        #expect(secretVal.jsonValue?.stringValue == "xyz")
        #expect(try await secrets.exportSource(sourceId: "demo")["token"] == "\"xyz\"")

        _ = try await host.handle(
            method: "store.remove",
            args: .json(.object(["namespace": .string("secret"), "key": .string("token")]))
        )
        let removed = try await host.handle(
            method: "store.get",
            args: .json(.object(["namespace": .string("secret"), "key": .string("token")]))
        )
        #expect(removed.jsonValue?.isNull == true)
    }

    @Test("Dispatches settings.get")
    func settingsGet() async throws {
        let host = SourceHost(
            sourceId: "demo",
            settingsReader: { key in
                key == "mirror" ? .string("cdn1") : nil
            }
        )
        await host.setLoading(false)

        let res = try await host.handle(
            method: "settings.get",
            args: .json(.object(["key": .string("mirror")]))
        )
        #expect(res.jsonValue?.stringValue == "cdn1")

        let missing = try await host.handle(
            method: "settings.get",
            args: .json(.object(["key": .string("other")]))
        )
        #expect(missing.jsonValue?.isNull == true)
    }

    @Test("Pauses call budget during webview.open and resumes afterwards")
    func webViewPausesBudget() async throws {
        let budget = SourceCallBudget()
        let webView = MockWebViewService(
            budget: budget,
            response: WebViewOpenResult(
                url: "https://example.com/done",
                result: ["ok": .bool(true)],
                cookies: [StoredCookie(name: "cf", value: "1", domain: "example.com")],
                userAgent: "OhoTest/1.0"
            )
        )
        let host = SourceHost(sourceId: "demo", webViewService: webView, budget: budget)
        await host.setLoading(false)

        let res = try await host.handle(
            method: "webview.open",
            args: .json(.object(["url": .string("https://example.com/login"), "title": .string("Login")]))
        )

        #expect(await webView.wasPausedDuringOpen == true)
        #expect(await budget.isPaused == false)
        #expect(res.jsonValue?["url"]?.stringValue == "https://example.com/done")
        #expect(res.jsonValue?["userAgent"]?.stringValue == "OhoTest/1.0")
    }
}

// MARK: - SourceDescriptor & SourceInstance Tests

@Suite("SourceInstance")
struct SourceInstanceTests {
    @Test("SourceMethod lists all 32 official hooks")
    func all32MethodsPresent() {
        #expect(SourceMethod.allCases.count == 32)
    }

    @Test("Rejects legacy getChapters hook")
    func rejectsLegacyGetChapters() {
        let descriptor = makeBaseDescriptor(methods: ["getComic", "getChapters", "getChapter", "resolveImage"])
        do {
            _ = try SourceDescriptor.parse(descriptor)
            Issue.record("Expected invalidPlugin for getChapters")
        } catch let error as SourceException {
            #expect(error.code == "invalidPlugin")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Validates required hooks for chapters and gallery modes")
    func validatesRequiredHooks() throws {
        let missingChapter = makeBaseDescriptor(methods: ["getComic", "resolveImage"], readingMode: "chapters")
        #expect(throws: SourceException.self) {
            _ = try SourceDescriptor.parse(missingChapter)
        }

        let missingGallery = makeBaseDescriptor(
            methods: ["getComic", "getChapter", "resolveImage"], readingMode: "gallery")
        #expect(throws: SourceException.self) {
            _ = try SourceDescriptor.parse(missingGallery)
        }

        let validGallery = makeBaseDescriptor(
            methods: ["getComic", "getGallery", "resolveImage"], readingMode: "gallery")
        let parsed = try SourceDescriptor.parse(validGallery)
        #expect(parsed.readingMode == "gallery")
        #expect(parsed.declaredMethods.contains(.getGallery))
    }

    @Test("Bootstrap script exposes oho API v1 contract")
    func bootstrapContract() {
        #expect(SourceBootstrapJS.script.contains("apiVersion: 1"))
        #expect(SourceBootstrapJS.script.contains("defineSource"))
        #expect(SourceBootstrapJS.script.contains("__ohoLoad"))
        #expect(SourceBootstrapJS.script.contains("__ohoInvoke"))
        #expect(SourceBootstrapJS.script.contains("getChapters"))
    }

    @Test("Executes getComic, search, getChapter, resolveImage + onImageError retry + transformImage")
    func executesHooksAndImagePipeline() async throws {
        let originalBytes = Data([0x01, 0x02, 0x03, 0x04])
        let transformedBytes = Data([0x04, 0x03, 0x02, 0x01])
        let transport = StubHTTPTransport { request in
            if request.url.path == "/fail1.jpg" {
                return HTTPResponseData(statusCode: 503, url: request.url)
            }
            if request.url.path == "/ok.jpg" {
                return HTTPResponseData(statusCode: 200, url: request.url, body: originalBytes)
            }
            return HTTPResponseData(statusCode: 404, url: request.url)
        }
        let client = SourceHTTPClient(transport: transport)
        let host = SourceHost(sourceId: "demo", httpClient: client)

        let descriptor = makeBaseDescriptor(
            methods: ["getComic", "search", "getChapter", "resolveImage", "onImageError", "transformImage"]
        )
        let runtime = MockJSRuntime(descriptor: descriptor) { method, args, _ in
            switch method {
            case "getComic":
                return .json(
                    .object([
                        "id": .string("c1"),
                        "title": .string("Sample Comic"),
                        "chapters": .array([
                            .object(["id": .string("ch1"), "title": .string("Ch 1"), "order": .double(1)])
                        ]),
                    ]))
            case "search":
                return .json(
                    .object([
                        "items": .array([
                            .object(["id": .string("c1"), "title": .string("Sample Comic")])
                        ]),
                        "totalPages": .int(2),
                    ]))
            case "getChapter":
                return .json(
                    .object([
                        "pages": .array([.object(["id": .string("p1")])])
                    ]))
            case "resolveImage":
                return .json(
                    .object([
                        "url": .string("https://cdn.example.com/fail1.jpg"),
                        "headers": .object(["Referer": .string("https://example.com/")]),
                        "transform": .object(["reverse": .bool(true)]),
                    ]))
            case "onImageError":
                return .json(
                    .object([
                        "url": .string("https://cdn.example.com/ok.jpg"),
                        "headers": .object([:]),
                        "transform": .object(["reverse": .bool(true)]),
                    ]))
            case "transformImage":
                return .bytes(transformedBytes)
            default:
                throw SourceException(code: "unsupported", message: method)
            }
        }

        let instance = try await SourceInstance.load(
            manifest: makeManifest(),
            script: "// mock",
            runtimeFactory: MockJSRuntimeFactory(runtime: runtime),
            host: host
        )
        #expect(await host.isLoading == false)

        let comic = try await instance.getComic(id: "c1")
        #expect(comic.summary.title == "Sample Comic")
        #expect(comic.chapters.count == 1)

        let page = try await instance.search(query: "sample", page: 1)
        #expect(page.items.count == 1)
        #expect(page.totalPages == 2)

        let unit = try await instance.getChapter(comicId: "c1", chapterId: "ch1")
        #expect(unit.pages.count == 1)

        let imageData = try await instance.fetchImagePage(page: unit.pages[0], maxRetries: 3)
        #expect(imageData == transformedBytes)
        #expect(transport.requests.count == 2)

        await instance.close()
        #expect(await runtime.isClosed == true)
    }
}
