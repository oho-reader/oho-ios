import Foundation
import Testing

@testable import OhoCore

private actor MockHTTPTransport: HTTPTransport {
    typealias Handler = @Sendable (HTTPRequestOptions) async throws -> HTTPResponseData
    private let handler: Handler
    private(set) var recordedRequests: [HTTPRequestOptions] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        recordedRequests.append(request)
        return try await handler(request)
    }
}

@Suite("CookieJar")
struct CookieJarTests {
    @Test("Matches domain, subdomain, path prefix, secure scheme, and prunes expired")
    func matchingRules() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let jar = CookieJar()
        let baseURL = try #require(URL(string: "https://sub.example.com/app/page"))

        try await jar.setCookies(
            [
                StoredCookie(
                    name: "parent",
                    value: "1",
                    domain: ".example.com",
                    path: "/",
                    expiresAt: now.addingTimeInterval(600)
                ),
                StoredCookie(
                    name: "exact",
                    value: "2",
                    domain: "sub.example.com",
                    path: "/app",
                    isSecure: true
                ),
                StoredCookie(
                    name: "deep",
                    value: "3",
                    domain: "sub.example.com",
                    path: "/app/page"
                ),
                StoredCookie(
                    name: "wrongPath",
                    value: "4",
                    domain: "sub.example.com",
                    path: "/app2"
                ),
                StoredCookie(
                    name: "expired",
                    value: "5",
                    domain: "sub.example.com",
                    path: "/",
                    expiresAt: now.addingTimeInterval(-10)
                ),
            ],
            for: baseURL
        )

        let httpsCookies = await jar.cookies(for: baseURL, now: now)
        #expect(httpsCookies.map(\.name) == ["deep", "exact", "parent"])
        let header = await jar.cookieHeader(for: baseURL, now: now)
        #expect(header == "deep=3; exact=2; parent=1")

        let httpURL = try #require(URL(string: "http://sub.example.com/app/page"))
        let httpCookies = await jar.cookies(for: httpURL, now: now)
        #expect(httpCookies.map(\.name) == ["deep", "parent"])

        let siblingURL = try #require(URL(string: "https://other.example.com/"))
        let siblingCookies = await jar.cookies(for: siblingURL, now: now)
        #expect(siblingCookies.map(\.name) == ["parent"])

        let lookalikeURL = try #require(URL(string: "https://badexample.com/"))
        let lookalikeCookies = await jar.cookies(for: lookalikeURL, now: now)
        #expect(lookalikeCookies.isEmpty)

        // Expired cookie should have been pruned
        let exported = await jar.exportCookies()
        #expect(!exported.contains { $0.name == "expired" })
    }

    @Test("Rejects cross-domain cookie injection")
    func crossDomainRejection() async throws {
        let jar = CookieJar()
        let url = try #require(URL(string: "https://comic.example.com/"))

        await #expect(throws: CookieJarError.domainMismatch(cookieDomain: "evil.com", requestHost: "comic.example.com"))
        {
            try await jar.setCookies(
                [StoredCookie(name: "sid", value: "abc", domain: "evil.com")],
                for: url
            )
        }

        // Silent ignore in Set-Cookie headers
        await jar.storeResponseHeaders(
            [
                "evil=1; Domain=evil.com; Path=/",
                "good=2; Domain=.example.com; Path=/",
            ],
            for: url
        )
        let matching = await jar.cookies(for: url)
        #expect(matching.map(\.name) == ["good"])
    }

    @Test("Parses Set-Cookie attributes, Max-Age deletion, and persists JSON")
    func setCookieAndPersistence() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oho-cookie-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let jar = CookieJar(fileURL: tempURL)
        let url = try #require(URL(string: "https://example.com/api/v1/list"))

        await jar.storeResponseHeaders(
            [
                "token=xyz; Path=/; Secure; HttpOnly; Max-Age=3600",
                "temp=1; Path=/",
                "temp=deleted; Path=/; Max-Age=0",
            ],
            for: url,
            now: now
        )

        let cookies = await jar.cookies(for: url, now: now)
        #expect(cookies.count == 1)
        #expect(cookies[0].name == "token")
        #expect(cookies[0].value == "xyz")
        #expect(cookies[0].isSecure == true)
        #expect(cookies[0].isHTTPOnly == true)
        #expect(cookies[0].expiresAt == now.addingTimeInterval(3600))

        // Reload from disk
        let reloaded = CookieJar(fileURL: tempURL)
        let reloadedCookies = await reloaded.cookies(for: url, now: now)
        #expect(reloadedCookies.map(\.name) == ["token"])

        await reloaded.clear()
        let afterClear = await reloaded.exportCookies()
        #expect(afterClear.isEmpty)
    }
}

@Suite("SourceHTTPClient")
struct SourceHTTPClientTests {
    @Test("Follows redirect, strips sensitive headers cross-origin, converts 302 POST to GET")
    func redirectHandling() async throws {
        let startURL = try #require(URL(string: "https://origin-a.test/submit"))
        let targetURL = try #require(URL(string: "https://origin-b.test/done"))

        let transport = MockHTTPTransport { request in
            if request.url == startURL {
                return HTTPResponseData(
                    statusCode: 302,
                    url: startURL,
                    headers: [
                        "Location": [targetURL.absoluteString],
                        "Set-Cookie": ["session=fromA; Path=/"],
                    ],
                    body: Data()
                )
            }
            return HTTPResponseData(
                statusCode: 200,
                url: targetURL,
                headers: ["Content-Type": ["text/plain"]],
                body: Data("ok".utf8)
            )
        }

        let client = SourceHTTPClient(transport: transport)
        let response = try await client.send(
            HTTPRequestOptions(
                url: startURL,
                method: "POST",
                headers: [
                    "Authorization": "Bearer secret",
                    "Proxy-Authorization": "Basic abc",
                    "Cookie": "manual=1",
                    "Content-Type": "application/json",
                    "Content-Length": "2",
                    "X-Custom": "keep",
                ],
                body: Data("{}".utf8)
            )
        )

        #expect(response.statusCode == 200)
        #expect(response.url == targetURL)
        #expect(String(data: response.body, encoding: .utf8) == "ok")

        let recorded = await transport.recordedRequests
        #expect(recorded.count == 2)

        let second = recorded[1]
        #expect(second.method == "GET")
        #expect(second.body == nil)
        #expect(second.headers["Authorization"] == nil)
        #expect(second.headers["Proxy-Authorization"] == nil)
        #expect(second.headers["Cookie"] == nil)
        #expect(second.headers["Content-Type"] == nil)
        #expect(second.headers["Content-Length"] == nil)
        #expect(second.headers["X-Custom"] == "keep")
    }

    @Test("Throws tooManyRedirects after 5 hops")
    func maxRedirects() async throws {
        let transport = MockHTTPTransport { request in
            let nextHop =
                request.url.path == "/loop/6" ? "/loop/0" : "/loop/\((Int(request.url.lastPathComponent) ?? 0) + 1)"
            let nextURL = URL(string: "https://example.test\(nextHop)")!
            return HTTPResponseData(
                statusCode: 302,
                url: request.url,
                headers: ["Location": [nextURL.absoluteString]]
            )
        }

        let client = SourceHTTPClient(transport: transport)
        let start = try #require(URL(string: "https://example.test/loop/0"))

        await #expect(throws: HTTPClientError.tooManyRedirects(maxRedirects: 5)) {
            try await client.send(HTTPRequestOptions(url: start))
        }
    }

    @Test("Rejects embedded URL credentials and unsupported schemes")
    func urlValidation() async throws {
        let transport = MockHTTPTransport { request in
            HTTPResponseData(statusCode: 200, url: request.url)
        }
        let client = SourceHTTPClient(transport: transport)

        let credURL = try #require(URL(string: "https://user:pass@example.test/"))
        await #expect(throws: HTTPClientError.embeddedCredentials) {
            try await client.send(HTTPRequestOptions(url: credURL))
        }

        let ftpURL = try #require(URL(string: "ftp://example.test/file"))
        await #expect(throws: HTTPClientError.unsupportedScheme("ftp")) {
            try await client.send(HTTPRequestOptions(url: ftpURL))
        }
    }

    @Test("CookieJar splits comma-joined Set-Cookie headers with Expires dates")
    func combinedSetCookieHeader() async throws {
        let jar = CookieJar()
        let url = try #require(URL(string: "https://exhentai.org/"))
        let combined =
            "igneous=abc123; expires=Wed, 21 Dec 2033 00:00:00 GMT; path=/; domain=.exhentai.org, sk=xyz789; expires=Thu, 22 Dec 2033 00:00:00 GMT; path=/; domain=.exhentai.org"
        await jar.storeResponseHeaders([combined], for: url)
        let stored = await jar.cookies(for: url)
        let byName = Dictionary(uniqueKeysWithValues: stored.map { ($0.name, $0) })
        #expect(byName["igneous"]?.value == "abc123")
        #expect(byName["igneous"]?.domain == "exhentai.org")
        #expect(byName["sk"]?.value == "xyz789")
        #expect(byName["sk"]?.domain == "exhentai.org")
    }
}

@Suite("HTMLQueryService")
struct HTMLQueryServiceTests {
    private let sampleHTML = """
        <!DOCTYPE html>
        <html>
          <body>
            <div id="main" class="container wide">
              <ul class="list">
                <li class="item" data-id="1"><a href="/c/1">One &amp; Only</a></li>
                <li class="item featured" data-id="2"><a href="/c/2">Two</a></li>
              </ul>
              <p class="note">Direct child</p>
              <div><p class="note">Nested</p></div>
            </div>
          </body>
        </html>
        """

    @Test("Supports tag, #id, .class, [attr], descendant, child, and comma selectors")
    func selectors() throws {
        let engine = BasicHTMLQueryEngine()

        let byID = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "#main"))
        #expect(byID.count == 1)
        #expect(byID[0].attributes["class"] == "container wide")

        let byClass = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "li.item"))
        #expect(byClass.count == 2)
        #expect(byClass[0].text == "One & Only")
        #expect(byClass[1].attributes["data-id"] == "2")

        let byAttr = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "li[data-id=\"2\"] a"))
        #expect(byAttr.count == 1)
        #expect(byAttr[0].attributes["href"] == "/c/2")
        #expect(byAttr[0].text == "Two")

        let childOnly = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "#main > p.note"))
        #expect(childOnly.count == 1)
        #expect(childOnly[0].text == "Direct child")

        let descendant = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "#main p.note"))
        #expect(descendant.count == 2)

        let comma = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "li.featured, p.note"))
        #expect(comma.count == 3)

        let noHTML = try engine.select(
            html: sampleHTML, spec: HTMLQuerySpec(selector: "li.featured", includeHTML: false))
        #expect(noHTML.count == 1)
        #expect(noHTML[0].html == nil)

        let limited = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "li.item", limit: 1))
        #expect(limited.count == 1)

        let zeroLimit = try engine.select(html: sampleHTML, spec: HTMLQuerySpec(selector: "li.item", limit: 0))
        #expect(zeroLimit.isEmpty)
    }

    @Test("CachedHTMLQueryService maintains 4-entry LRU cache and enforces 8 MiB limit")
    func cacheAndLimit() async throws {
        let basicService = CachedHTMLQueryService(engine: BasicHTMLQueryEngine())
        let spec = HTMLQuerySpec(selector: "p")

        for i in 1...4 {
            _ = try await basicService.select(html: "<p>\(i)</p>", spec: spec)
        }
        #expect(await basicService.cachedEntryCount == 4)

        // Touch entry 1 so entry 2 becomes LRU
        let r1 = try await basicService.select(html: "<p>1</p>", spec: spec)
        #expect(r1.first?.text == "1")

        // Adding entry 5 should keep count at 4
        _ = try await basicService.select(html: "<p>5</p>", spec: spec)
        #expect(await basicService.cachedEntryCount == 4)

        let oversized = String(repeating: "a", count: CachedHTMLQueryService.maxHTMLBytes + 1)
        await #expect(
            throws: HTMLQueryError.inputTooLarge(
                limitBytes: CachedHTMLQueryService.maxHTMLBytes,
                actualBytes: CachedHTMLQueryService.maxHTMLBytes + 1
            )
        ) {
            try await basicService.select(html: oversized, spec: spec)
        }
    }
}

@Suite("ImageHostService")
struct ImageHostServiceTests {
    @Test("Detects formats and reads PNG/GIF/JPEG/WebP header dimensions")
    func snifferAndDimensions() {
        // Minimal PNG header (128x256)
        let png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D,
            0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x80,
            0x00, 0x00, 0x01, 0x00,
        ])
        #expect(ImageSniffer.detect(png) == .png)
        #expect(ImageSniffer.readDimensions(png) == ImageDimensions(width: 128, height: 256))

        // Minimal GIF89a header (320x240)
        let gif = Data([
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
            0x40, 0x01,
            0xF0, 0x00,
        ])
        #expect(ImageSniffer.detect(gif) == .gif)
        #expect(ImageSniffer.readDimensions(gif) == ImageDimensions(width: 320, height: 240))

        // Minimal JPEG header with SOF0 (640x480)
        let jpeg = Data([
            0xFF, 0xD8,
            0xFF, 0xC0, 0x00, 0x0B, 0x08,
            0x01, 0xE0,
            0x02, 0x80,
            0x01, 0x01, 0x11, 0x00,
        ])
        #expect(ImageSniffer.detect(jpeg) == .jpeg)
        #expect(ImageSniffer.readDimensions(jpeg) == ImageDimensions(width: 640, height: 480))

        // WebP header
        let webp = Data([
            0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00,
            0x57, 0x45, 0x42, 0x50,
        ])
        #expect(ImageSniffer.detect(webp) == .webp)

        // AVIF header
        let avif = Data([
            0x00, 0x00, 0x00, 0x1C, 0x66, 0x74, 0x79, 0x70,
            0x61, 0x76, 0x69, 0x66,
        ])
        #expect(ImageSniffer.detect(avif) == .avif)

        // JXL codestream
        let jxl = Data([0xFF, 0x0A, 0x00, 0x00])
        #expect(ImageSniffer.detect(jxl) == .jxl)
    }

    @Test("Validates ImageComposeRequest limits")
    func composeValidation() throws {
        let valid = ImageComposeRequest(
            bytes: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
            width: 100,
            height: 100,
            pieces: [ImageComposePiece(sx: 0, sy: 0, width: 50, height: 50, dx: 0, dy: 0)],
            format: "jpeg",
            quality: 90
        )
        try ImageHostValidator.validateComposeRequest(valid, sourceDimensions: ImageDimensions(width: 100, height: 100))

        var badPieces = valid
        badPieces.pieces = []
        #expect(throws: ImageHostError.invalidPieceCount(count: 0)) {
            try ImageHostValidator.validateComposeRequest(badPieces)
        }

        var badFormat = valid
        badFormat.format = "gif"
        #expect(throws: ImageHostError.invalidFormat("gif")) {
            try ImageHostValidator.validateComposeRequest(badFormat)
        }

        var badQuality = valid
        badQuality.quality = 101
        #expect(throws: ImageHostError.invalidQuality(101)) {
            try ImageHostValidator.validateComposeRequest(badQuality)
        }

        var sideTooBig = valid
        sideTooBig.width = ImageHostLimits.maxSide + 1
        #expect(
            throws: ImageHostError.sideTooLarge(side: ImageHostLimits.maxSide + 1, limitSide: ImageHostLimits.maxSide)
        ) {
            try ImageHostValidator.validateComposeRequest(sideTooBig)
        }

        var outOfBounds = valid
        outOfBounds.pieces = [ImageComposePiece(sx: 0, sy: 0, width: 60, height: 60, dx: 50, dy: 50)]
        #expect(throws: ImageHostError.invalidPieceBounds(index: 0)) {
            try ImageHostValidator.validateComposeRequest(
                outOfBounds, sourceDimensions: ImageDimensions(width: 100, height: 100))
        }
    }
}
