import Foundation
import Testing

@testable import OhoCore

private struct MockRemoteHTTPTransport: HTTPTransport {
    let responses: [String: Data]

    func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        guard let body = responses[request.url.absoluteString] else {
            return HTTPResponseData(statusCode: 404, url: request.url)
        }
        return HTTPResponseData(statusCode: 200, url: request.url, body: body)
    }
}

private actor MutableRemoteHTTPTransport: HTTPTransport {
    private var responses: [String: Data] = [:]

    func set(_ url: String, text: String) {
        responses[url] = Data(text.utf8)
    }

    func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        guard let body = responses[request.url.absoluteString] else {
            return HTTPResponseData(statusCode: 404, url: request.url)
        }
        return HTTPResponseData(statusCode: 200, url: request.url, body: body)
    }
}

private func makeSampleScript(id: String, name: String, version: String, apiVersion: Int = 1) -> String {
    """
    /* @oho-source
    {
      "id": "\(id)",
      "name": "\(name)",
      "version": "\(version)",
      "apiVersion": \(apiVersion)
    }
    */
    defineSource({});
    """
}

private func makeSampleEntryJSON(
    id: String,
    name: String,
    version: String,
    path: String,
    script: String,
    apiVersion: Int = 1
) throws -> JSONValue {
    let data = Data(script.utf8)
    let sha = try CryptoEncoding.decode(SHA256.hash(data), encoding: .hex).lowercased()
    return .object([
        "id": .string(id),
        "name": .string(name),
        "version": .string(version),
        "apiVersion": .int(Int64(apiVersion)),
        "path": .string(path),
        "size": .int(Int64(data.count)),
        "sha256": .string(sha),
    ])
}

@Suite("RemoteSourceRepository")
struct RemoteSourceRepositoryTests {
    @Test("URL, relative path, and SemVer validation")
    func validationRules() throws {
        let https = try RemoteSourceValidation.validateRepositoryIndexURL(
            "https://raw.githubusercontent.com/oho-reader/oho-sources/main/index.json"
        )
        #expect(https.scheme == "https")
        _ = try RemoteSourceValidation.validateRepositoryIndexURL("http://localhost:8080/index.json")
        _ = try RemoteSourceValidation.validateRepositoryIndexURL("http://127.0.0.1:8080/index.json")

        #expect(throws: SourceException.self) {
            _ = try RemoteSourceValidation.validateRepositoryIndexURL("http://example.com/index.json")
        }
        #expect(throws: SourceException.self) {
            _ = try RemoteSourceValidation.validateRepositoryIndexURL("https://user:pass@example.com/index.json")
        }
        #expect(throws: SourceException.self) {
            _ = try RemoteSourceValidation.validateRepositoryIndexURL("https://example.com/index.json#frag")
        }

        let base = URL(string: "https://example.com/repo/index.json")!
        let resolved = try RemoteSourceValidation.resolveRemoteScriptURL(indexURL: base, relativePath: "sources/demo.js")
        #expect(resolved.absoluteString == "https://example.com/repo/sources/demo.js")
        for bad in ["/sources/demo.js", "../evil.js", "sources/../demo.js", "https://evil.com/demo.js", "sources/demo.txt"] {
            #expect(throws: SourceException.self) {
                _ = try RemoteSourceValidation.resolveRemoteScriptURL(indexURL: base, relativePath: bad)
            }
        }

        #expect(RemoteSourceValidation.isNewerVersion("0.2.0", than: "0.1.0"))
        #expect(RemoteSourceValidation.isNewerVersion("1.0.0", than: "1.0.0-beta.1"))
        #expect(RemoteSourceValidation.isNewerVersion("1.0.0-beta.2", than: "1.0.0-beta.1"))
        #expect(!RemoteSourceValidation.isNewerVersion("0.1.0", than: "0.1.0"))
        #expect(!RemoteSourceValidation.isNewerVersion("0.1.0", than: "0.2.0"))
        #expect(!RemoteSourceValidation.isNewerVersion("invalid", than: "0.1.0"))
    }

    @Test("Preview, add, install, same-origin update, tamper rejection, and backup round-trip")
    func fullLifecycle() async throws {
        let db = try InMemoryOhoDatabase()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oho-ios-remote-source-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let registry = SourceRegistry(
            sourcesStore: db.sources,
            snapshotsStore: db.snapshots,
            secretsStore: InMemorySourceSecretsStore()
        )
        let demoDescriptor: JSONValue = .object([
            "readingMode": .string("gallery"),
            "methods": .array([.string("getComic"), .string("getGallery"), .string("resolveImage")]),
            "settings": .array([]),
            "filters": .array([]),
            "explore": .array([]),
            "display": .object([
                "fields": .object([:]),
                "list": .object([:]),
                "detail": .array([]),
                "capabilities": .object(["getComic": .array([])]),
            ]),
        ])
        let runtimeFactory = ScriptedJSRuntimeFactory(
            descriptors: ["demo": demoDescriptor],
            handlers: ["demo": { _, _ in .null }]
        )
        let sourceRepo = SourceRepository(
            rootDirectory: tempDir,
            registry: registry,
            runtimeFactory: runtimeFactory
        )
        try await sourceRepo.initialize()

        let transport = MutableRemoteHTTPTransport()
        let remoteRepo = RemoteSourceRepository(
            store: db.sourceRepositories,
            sourceRepository: sourceRepo,
            client: RemoteSourceCatalogClient(httpTransport: transport)
        )
        try await remoteRepo.initialize()

        let repoURL = "https://example.com/oho/index.json"
        let scriptURL = "https://example.com/oho/sources/demo.js"
        let scriptV1 = makeSampleScript(id: "demo", name: "Demo", version: "0.1.0")
        let scriptV2 = makeSampleScript(id: "demo", name: "Demo", version: "0.2.0")

        await transport.set(scriptURL, text: scriptV1)
        let indexV1 = try JSONValue.object([
            "formatVersion": .int(1),
            "name": .string("Official Test Repo"),
            "sources": .array([
                try makeSampleEntryJSON(id: "demo", name: "Demo", version: "0.1.0", path: "sources/demo.js", script: scriptV1),
                try makeSampleEntryJSON(
                    id: "future",
                    name: "Future",
                    version: "1.0.0",
                    path: "sources/future.js",
                    script: makeSampleScript(id: "future", name: "Future", version: "1.0.0", apiVersion: 2),
                    apiVersion: 2
                ),
            ]),
        ]).encodeString()
        await transport.set(repoURL, text: indexV1)

        let preview = try await remoteRepo.previewRepository(urlString: repoURL)
        #expect(preview.name == "Official Test Repo")
        #expect(preview.sources.count == 2)
        #expect(try await remoteRepo.listRepositories().isEmpty)

        try await remoteRepo.addRepository(preview)
        #expect(try await remoteRepo.listRepositories().count == 1)

        _ = try await remoteRepo.install(entry: preview.sources[0], replaceExisting: false)
        let installedAfterV1 = try await sourceRepo.listInstalled()
        #expect(installedAfterV1.count == 1)
        #expect(installedAfterV1[0].repositoryUrl == repoURL)
        #expect(await remoteRepo.status(of: preview.sources[1], installed: installedAfterV1) == .incompatible)

        // Publish v0.2.0
        await transport.set(scriptURL, text: scriptV2)
        let indexV2 = try JSONValue.object([
            "formatVersion": .int(1),
            "name": .string("Official Test Repo"),
            "sources": .array([
                try makeSampleEntryJSON(id: "demo", name: "Demo", version: "0.2.0", path: "sources/demo.js", script: scriptV2)
            ]),
        ]).encodeString()
        await transport.set(repoURL, text: indexV2)

        await remoteRepo.refreshAll()
        let updates = await remoteRepo.availableUpdates()
        #expect(updates["demo"]?.version == "0.2.0")

        let updatedCount = try await remoteRepo.updateAll()
        #expect(updatedCount == 1)
        let installedAfterV2 = try await sourceRepo.listInstalled()
        #expect(installedAfterV2[0].manifest.version == "0.2.0")
        #expect(await remoteRepo.availableUpdates().isEmpty)

        // Tampered script bytes must fail SHA-256 check
        await transport.set(scriptURL, text: scriptV2 + "//tampered")
        do {
            _ = try await remoteRepo.install(entry: updates["demo"]!, replaceExisting: true)
            Issue.record("Expected integrityFailed error for tampered script")
        } catch let error as SourceException {
            #expect(error.code == "integrityFailed")
        }

        // Portable backup round-trip preserves repositoryUrl & sourceRepositories
        let prefs = InMemoryPreferencesStore()
        let backupRepo = BackupRepository(
            backupStore: db.backup,
            preferencesStore: prefs,
            sourceRepository: sourceRepo,
            remoteSourceRepository: remoteRepo
        )
        let archive = try await backupRepo.export(kind: .app, password: "secret-password", iterations: 1000)
        try await remoteRepo.removeRepository(url: repoURL)
        #expect(try await remoteRepo.listRepositories().isEmpty)
        _ = try await backupRepo.restore(data: archive, password: "secret-password", mode: .overwrite, iterations: 1000)
        let restoredRepos = try await remoteRepo.listRepositories()
        #expect(restoredRepos.map(\.url) == [repoURL])
        let restoredInstalled = try await sourceRepo.listInstalled()
        #expect(restoredInstalled.first?.repositoryUrl == repoURL)
    }
}
