import Foundation
import Testing

@testable import OhoCore

// MARK: - Test Helpers

private func makeTempDir(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("oho-repo-tests-\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func sampleSourceScript(id: String = "demo", name: String = "Demo", version: String = "1.0.0") -> Data {
    let text = """
        /* @oho-source
        {
          "id": "\(id)",
          "name": "\(name)",
          "version": "\(version)",
          "apiVersion": 1
        }
        */
        // stub script
        """
    return Data(text.utf8)
}

private actor RepoMockJSRuntime: JSRuntime {
    private let descriptor: JSONValue
    private let loadError: (any Error)?
    private var closed = false
    private(set) var settingChanges: [(String, JSONValue)] = []

    init(descriptor: JSONValue, loadError: (any Error)? = nil) {
        self.descriptor = descriptor
        self.loadError = loadError
    }

    func load(script: String, host: @escaping SourceHostHandler) async throws -> JSONValue {
        if let loadError {
            throw loadError
        }
        return descriptor
    }

    func invoke(method: String, args: SourceHostBridgeValue) async throws -> SourceHostBridgeValue {
        if method == "onSettingChanged", let obj = args.jsonValue?.objectValue,
            let key = obj["key"]?.stringValue
        {
            settingChanges.append((key, obj["value"] ?? .null))
        }
        return .json(.null)
    }

    func close() async {
        closed = true
    }

    var isClosed: Bool { closed }
}

private actor RepoMockJSRuntimeFactory: JSRuntimeFactory {
    var descriptor: JSONValue
    var loadError: (any Error)?
    private(set) var startCount = 0

    init(descriptor: JSONValue, loadError: (any Error)? = nil) {
        self.descriptor = descriptor
        self.loadError = loadError
    }

    func start(sourceId: String) async throws -> any JSRuntime {
        startCount += 1
        return RepoMockJSRuntime(descriptor: descriptor, loadError: loadError)
    }

    func setLoadError(_ error: (any Error)?) {
        loadError = error
    }
}

private final class RepoStubHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (HTTPRequestOptions) async throws -> HTTPResponseData
    private var count = 0

    init(_ handler: @escaping @Sendable (HTTPRequestOptions) async throws -> HTTPResponseData) {
        self.handler = handler
    }

    func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        let current = lock.withLock {
            count += 1
            return handler
        }
        return try await current(request)
    }

    var requestCount: Int {
        lock.withLock { count }
    }
}

private func baseSourceDescriptor(
    methods: [String] = ["getComic", "getChapter", "resolveImage", "onSettingChanged"]
) -> JSONValue {
    .object([
        "methods": .array(methods.map { .string($0) }),
        "readingMode": .string("chapters"),
        "pagination": .string("page"),
        "settings": .array([
            .object([
                "key": .string("server"),
                "label": .string("Server"),
                "type": .string("textfield"),
            ]),
            .object([
                "key": .string("token"),
                "label": .string("Token"),
                "type": .string("textfield"),
                "secret": .bool(true),
            ]),
        ]),
        "explore": .array([]),
    ])
}

private func sampleTagDictionaryData() -> Data {
    let json: JSONValue = .object([
        "version": .int(7),
        "head": .object(["sha": .string("abc123")]),
        "data": .array([
            .object([
                "namespace": .string("female"),
                "frontMatters": .object(["name": .string("女性")]),
                "data": .object([
                    "glasses": .object(["name": .string("眼镜"), "intro": .string("戴眼镜的角色")]),
                    "ponytail": .object(["name": .string("马尾")]),
                ]),
            ]),
            .object([
                "namespace": .string("artist"),
                "frontMatters": .object(["name": .string("作者")]),
                "data": .object([
                    "alice": .object(["name": .string("爱丽丝")])
                ]),
            ]),
        ]),
    ])
    return (try? json.encodeData()) ?? Data()
}

// MARK: - SourceRepository Tests

@Suite("SourceRepository")
struct SourceRepositoryTests {
    @Test("install, replace preserving data, enable, reorder, settings, and remove")
    func lifecycle() async throws {
        let root = try makeTempDir("sources")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let secrets = InMemorySourceSecretsStore()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots, secretsStore: secrets)
        let factory = RepoMockJSRuntimeFactory(descriptor: baseSourceDescriptor())
        let transport = RepoStubHTTPTransport { req in
            HTTPResponseData(statusCode: 200, url: req.url, body: Data())
        }
        let repo = SourceRepository(
            rootDirectory: root,
            registry: registry,
            runtimeFactory: factory,
            httpTransport: transport
        )

        // Install two sources.
        let m1 = try await repo.install(scriptData: sampleSourceScript(id: "alpha", name: "Alpha", version: "1.0.0"))
        let m2 = try await repo.install(scriptData: sampleSourceScript(id: "beta", name: "Beta", version: "1.0.0"))
        #expect(m1.id == "alpha")
        #expect(m2.id == "beta")

        var installed = try await repo.listInstalled()
        #expect(installed.map(\.manifest.id) == ["alpha", "beta"])

        // Persist settings (regular + secret) and state.
        try await repo.setSetting(sourceId: "alpha", key: "server", value: .string("https://example.com"))
        try await repo.setSetting(sourceId: "alpha", key: "token", value: .string("s3cr3t"))
        try await registry.saveState(sourceId: "alpha", key: "cursor", value: .string("p2"))

        // Load instance so `onSettingChanged` hook receives updates.
        let instance = try await repo.load(sourceId: "alpha")
        #expect(await instance.manifest.id == "alpha")
        try await repo.setSetting(sourceId: "alpha", key: "server", value: .string("https://v2.example.com"))

        // Replace preserves settings, secrets, and state.
        _ = try await repo.install(scriptData: sampleSourceScript(id: "alpha", name: "Alpha v2", version: "2.0.0"))
        installed = try await repo.listInstalled()
        #expect(installed.first { $0.manifest.id == "alpha" }?.manifest.version == "2.0.0")
        let loadedSettings = try await repo.settings(sourceId: "alpha")
        #expect(loadedSettings["server"] == .string("https://v2.example.com"))
        #expect(try await registry.loadState(sourceId: "alpha")["cursor"] == .string("p2"))

        // Reorder and toggle enabled.
        try await repo.reorder(ids: ["beta", "alpha"])
        installed = try await repo.listInstalled()
        #expect(installed.map(\.manifest.id) == ["beta", "alpha"])

        try await repo.setEnabled(sourceId: "beta", enabled: false)
        installed = try await repo.listInstalled()
        #expect(installed.first { $0.manifest.id == "beta" }?.enabled == false)

        // Remove clears metadata, settings, state, secrets, and script files.
        try await repo.remove(sourceId: "alpha")
        installed = try await repo.listInstalled()
        #expect(installed.map(\.manifest.id) == ["beta"])
        #expect(try await repo.settings(sourceId: "alpha").isEmpty)
        #expect(try await registry.loadState(sourceId: "alpha").isEmpty)
        #expect(try await secrets.exportSource(sourceId: "alpha").isEmpty)

        await repo.close()
    }

    @Test("failed runtime validation does not persist source")
    func failedInstallValidation() async throws {
        let root = try makeTempDir("sources-fail")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = RepoMockJSRuntimeFactory(
            descriptor: baseSourceDescriptor(),
            loadError: SourceException(code: "invalidPlugin", message: "boom")
        )
        let transport = RepoStubHTTPTransport { req in
            HTTPResponseData(statusCode: 200, url: req.url, body: Data())
        }
        let repo = SourceRepository(
            rootDirectory: root,
            registry: registry,
            runtimeFactory: factory,
            httpTransport: transport
        )

        await #expect(throws: SourceException.self) {
            _ = try await repo.install(scriptData: sampleSourceScript(id: "bad-src"))
        }
        #expect(try await repo.listInstalled().isEmpty)
    }
}

// MARK: - DownloadRepository Tests

@Suite("DownloadRepository")
struct DownloadRepositoryTests {
    @Test("enqueue, deduplicate, Wi-Fi gating, offline read, and delete")
    func downloadWorkflow() async throws {
        let root = try makeTempDir("downloads")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = DownloadPreferences(store: InMemoryPreferencesStore())
        let fileStore = DownloadFileStore(rootDirectory: root.appendingPathComponent("pages"))
        let coverStore = DownloadCoverStore(rootDirectory: root.appendingPathComponent("covers"))

        let pageBytes: [Data] = [Data([0x01, 0x02]), Data([0x03, 0x04, 0x05])]
        let repo = DownloadRepository(
            store: db.downloads,
            fileStore: fileStore,
            coverStore: coverStore,
            preferences: prefs,
            chapterLoader: { _, _ in
                DownloadLoadedChapter(
                    pages: [.object(["i": .int(0)]), .object(["i": .int(1)])],
                    fetchPage: { index in pageBytes[index] }
                )
            },
            initialConnectivity: .cellular
        )

        try await repo.initialize()
        try await repo.setWifiOnly(true)

        let comic = ComicSummary(sourceId: "demo", id: "c1", title: "Comic One")
        let chapter = ChapterInfo(id: "ch1", title: "Chapter 1", order: 1)

        // Enqueue and deduplicate.
        let r1 = try await repo.enqueue(comic: comic, chapter: chapter, pageCount: 2)
        #expect(r1 == DownloadEnqueueResult(added: 1, alreadyQueued: 0, alreadyDownloaded: 0))
        let r2 = try await repo.enqueue(comic: comic, chapter: chapter, pageCount: 2)
        #expect(r2 == DownloadEnqueueResult(added: 0, alreadyQueued: 1, alreadyDownloaded: 0))

        // On cellular with wifiOnly=true, task remains queued.
        await repo.runNextIfPossible()
        await repo.waitForActiveTasks()
        let queuedTasks = await repo.tasks()
        #expect(queuedTasks.count == 1)
        #expect(queuedTasks[0].state == .queued)

        // Switch to Wi-Fi -> task executes and publishes to downloaded.
        await repo.updateNetwork(.wifi)
        await repo.waitForActiveTasks()
        #expect(await repo.tasks().isEmpty)
        let downloaded = await repo.downloaded()
        #expect(downloaded.count == 1)
        #expect(await repo.contains(comic: comic.identity, chapterId: "ch1"))

        // Duplicate enqueue now reports alreadyDownloaded.
        let r3 = try await repo.enqueue(comic: comic, chapter: chapter, pageCount: 2)
        #expect(r3 == DownloadEnqueueResult(added: 0, alreadyQueued: 0, alreadyDownloaded: 1))

        // Read offline ChapterContent.
        let content = await repo.chapterContent(downloadId: downloaded[0].id)
        #expect(content != nil)
        #expect(content?.pageCount == 2)
        #expect(try await content?.readPage(0) == pageBytes[0])
        #expect(try await content?.readPage(1) == pageBytes[1])

        // Delete removes metadata and offline files.
        try await repo.deleteChapters(ids: [downloaded[0].id])
        #expect(await repo.downloaded().isEmpty)
        #expect(await fileStore.hasPage(downloadId: downloaded[0].id, pageIndex: 0) == false)

        await repo.close()
    }

    @Test("enqueue and resume automatically start downloads without manual trigger")
    func autoStartOnEnqueueAndResume() async throws {
        let root = try makeTempDir("downloads-autostart")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = DownloadPreferences(store: InMemoryPreferencesStore())
        let fileStore = DownloadFileStore(rootDirectory: root.appendingPathComponent("pages"))
        let coverStore = DownloadCoverStore(rootDirectory: root.appendingPathComponent("covers"))

        let pageData = Data([0xAA, 0xBB])
        let repo = DownloadRepository(
            store: db.downloads,
            fileStore: fileStore,
            coverStore: coverStore,
            preferences: prefs,
            chapterLoader: { _, _ in
                DownloadLoadedChapter(
                    pages: [.object(["i": .int(0)])],
                    fetchPage: { _ in pageData }
                )
            },
            initialConnectivity: .wifi
        )

        let comic = ComicSummary(sourceId: "demo", id: "c2", title: "Comic Two")
        let ch1 = ChapterInfo(id: "ch1", title: "Chapter 1", order: 1)
        let ch2 = ChapterInfo(id: "ch2", title: "Chapter 2", order: 2)

        // Enqueue on Wi-Fi starts downloading immediately without calling runNextIfPossible().
        let r1 = try await repo.enqueue(comic: comic, chapter: ch1, pageCount: 1)
        #expect(r1.added == 1)
        await repo.waitForActiveTasks()
        #expect(await repo.tasks().isEmpty)
        #expect(await repo.contains(comic: comic.identity, chapterId: "ch1"))

        // Enqueue offline -> stays queued; pause then go online -> stays paused; resume -> starts and completes.
        await repo.updateNetwork(.none)
        _ = try await repo.enqueue(comic: comic, chapter: ch2, pageCount: 1)
        let queuedId = try #require(await repo.tasks().first?.id)
        try await repo.pause(taskId: queuedId)
        await repo.updateNetwork(.wifi)
        #expect(await repo.tasks().first?.state == .paused)

        try await repo.resume(taskId: queuedId)
        await repo.waitForActiveTasks()
        #expect(await repo.tasks().isEmpty)
        #expect(await repo.contains(comic: comic.identity, chapterId: "ch2"))

        await repo.close()
    }

    @Test("automatically retries HTTP 503 imageServerError and transient errors with backoff")
    func retriesImageServerErrorAndTransientFailures() async throws {
        let root = try makeTempDir("downloads-retry")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = DownloadPreferences(store: InMemoryPreferencesStore())
        let fileStore = DownloadFileStore(rootDirectory: root.appendingPathComponent("pages"))
        let coverStore = DownloadCoverStore(rootDirectory: root.appendingPathComponent("covers"))

        actor AttemptRecorder {
            var callsByPage: [Int: Int] = [:]
            var delaysNs: [UInt64] = []

            func nextAttempt(for page: Int) -> Int {
                let next = (callsByPage[page] ?? 0) + 1
                callsByPage[page] = next
                return next
            }

            func recordDelay(_ ns: UInt64) {
                delaysNs.append(ns)
            }
        }

        let recorder = AttemptRecorder()
        let repo = DownloadRepository(
            store: db.downloads,
            fileStore: fileStore,
            coverStore: coverStore,
            preferences: prefs,
            chapterLoader: { _, _ in
                DownloadLoadedChapter(
                    pages: [.object(["i": .int(0)]), .object(["i": .int(1)])],
                    fetchPage: { index in
                        let attempt = await recorder.nextAttempt(for: index)
                        if index == 0 && attempt <= 3 {
                            throw SourceException.imageHttp(503)
                        }
                        if index == 1 && attempt == 1 {
                            throw SourceException.imageHttp(502)
                        }
                        return Data([UInt8(index + 1), 0xFF])
                    }
                )
            },
            initialConnectivity: .wifi,
            retryDelay: { ns in
                await recorder.recordDelay(ns)
            }
        )

        let comic = ComicSummary(sourceId: "hitomi", id: "h1", title: "Hitomi Gallery")
        let chapter = ChapterInfo(id: "gallery", title: "Gallery", order: 0)
        _ = try await repo.enqueue(comic: comic, chapter: chapter, pageCount: 2)
        await repo.waitForActiveTasks()

        #expect(await repo.tasks().isEmpty)
        #expect(await repo.contains(comic: comic.identity, chapterId: "gallery"))
        #expect(await recorder.callsByPage[0] == 4)
        #expect(await recorder.callsByPage[1] == 2)
        let delays = await recorder.delaysNs
        #expect(delays.count == 4)
        // 503 backoff sequence: 2s, 4s, 8s (+ <=250ms jitter), then 502 backoff: 1s (+ <=250ms jitter).
        #expect(delays[0] >= 2_000_000_000 && delays[0] <= 2_250_000_000)
        #expect(delays[1] >= 4_000_000_000 && delays[1] <= 4_250_000_000)
        #expect(delays[2] >= 8_000_000_000 && delays[2] <= 8_250_000_000)
        #expect(delays[3] >= 1_000_000_000 && delays[3] <= 1_250_000_000)

        await repo.close()
    }

    @Test("resuming a failed download skips already-downloaded pages on disk")
    func resumeSkipsExistingCheckpointedPages() async throws {
        let root = try makeTempDir("downloads-resume")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = DownloadPreferences(store: InMemoryPreferencesStore())
        let fileStore = DownloadFileStore(rootDirectory: root.appendingPathComponent("pages"))
        let coverStore = DownloadCoverStore(rootDirectory: root.appendingPathComponent("covers"))

        actor FetchController {
            var failPage2 = true
            var fetchedIndices: [Int] = []

            func fetch(_ index: Int) throws -> Data {
                fetchedIndices.append(index)
                if index == 2 && failPage2 {
                    // Non-retryable 404 forces task failure after pages 0 and 1 are checkpointed.
                    throw SourceException.imageHttp(404)
                }
                return Data([0x10, UInt8(index)])
            }

            func allowPage2() {
                failPage2 = false
            }
        }

        let controller = FetchController()
        let repo = DownloadRepository(
            store: db.downloads,
            fileStore: fileStore,
            coverStore: coverStore,
            preferences: prefs,
            chapterLoader: { _, _ in
                DownloadLoadedChapter(
                    pages: [
                        .object(["i": .int(0)]),
                        .object(["i": .int(1)]),
                        .object(["i": .int(2)]),
                        .object(["i": .int(3)]),
                    ],
                    fetchPage: { index in
                        try await controller.fetch(index)
                    }
                )
            },
            initialConnectivity: .wifi,
            retryDelay: { _ in }
        )

        let comic = ComicSummary(sourceId: "hitomi", id: "h2", title: "Resume Gallery")
        let chapter = ChapterInfo(id: "gallery", title: "Gallery", order: 0)
        _ = try await repo.enqueue(comic: comic, chapter: chapter, pageCount: 4)
        await repo.waitForActiveTasks()

        let failedTasks = await repo.tasks()
        #expect(failedTasks.count == 1)
        #expect(failedTasks[0].state == .failed)
        #expect(failedTasks[0].completed == 2)
        #expect(await controller.fetchedIndices == [0, 1, 2])

        // Resume after fixing page 2 -> should only fetch pages 2 and 3, never re-downloading 0 and 1.
        await controller.allowPage2()
        try await repo.resume(taskId: failedTasks[0].id)
        await repo.waitForActiveTasks()

        #expect(await repo.tasks().isEmpty)
        #expect(await repo.contains(comic: comic.identity, chapterId: "gallery"))
        #expect(await controller.fetchedIndices == [0, 1, 2, 2, 3])

        let downloaded = try #require(await repo.downloaded().first)
        let content = try #require(await repo.chapterContent(downloadId: downloaded.id))
        #expect(content.pageCount == 4)
        for i in 0..<4 {
            #expect(try await content.readPage(i) == Data([0x10, UInt8(i)]))
        }

        await repo.close()
    }
}

// MARK: - BackupRepository Tests

@Suite("BackupRepository")
struct BackupRepositoryTests {
    @Test("plain .ohobackup and .ohofavorites export, inspect, merge, and overwrite without credentials")
    func backupRoundtrip() async throws {
        let rootA = try makeTempDir("backup-a")
        let rootB = try makeTempDir("backup-b")
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        // Source environment A with non-secret setting, secret setting, secret credential, cookie, and auth/shared state.
        let dbA = try InMemoryOhoDatabase()
        let prefsA = InMemoryPreferencesStore()
        try await prefsA.setBool(.downloadsWifiOnly, true)
        let registryA = SourceRegistry(sourcesStore: dbA.sources, snapshotsStore: dbA.snapshots)
        let factory = RepoMockJSRuntimeFactory(descriptor: baseSourceDescriptor())
        let transport = RepoStubHTTPTransport { req in
            HTTPResponseData(statusCode: 200, url: req.url, body: Data())
        }
        let sourcesA = SourceRepository(
            rootDirectory: rootA,
            registry: registryA,
            runtimeFactory: factory,
            httpTransport: transport
        )
        _ = try await sourcesA.install(scriptData: sampleSourceScript(id: "src1", name: "Src 1"))
        try await dbA.sources.saveSetting(
            sourceId: "src1", key: "server", value: .string("https://a.example"), secret: false
        )
        try await dbA.sources.saveSetting(sourceId: "src1", key: "password", value: nil, secret: true)
        try await registryA.secretsStore.set(sourceId: "src1", key: "password", value: "old-secret-pw")
        try await registryA.secretsStore.set(sourceId: "src1", key: "credentials", value: "old-token")
        try await registryA.saveState(sourceId: "src1", key: "uid", value: .string("old-uid"))
        try await registryA.saveSharedFilters(sourceId: "src1", filters: ["lang": .string("zh")])
        await sourcesA.cookieJar(for: "src1").importCookies([
            StoredCookie(name: "sid", value: "old-cookie", domain: "a.example", path: "/")
        ])

        let listId = try await dbA.favorites.createList(name: "Favs")
        let comic1 = ComicSummary(sourceId: "src1", id: "100", title: "Book One")
        try await dbA.favorites.addComic(
            FavoriteItem(identity: comic1.identity, title: comic1.title, summary: comic1), to: [listId])

        let backupA = BackupRepository(backupStore: dbA.backup, preferencesStore: prefsA, sourceRepository: sourcesA)
        let coordinatorA = BackupCoordinator(repository: backupA)

        // Export unencrypted app backup.
        let appData = try await coordinatorA.exportBackup(kind: .app)
        let entries = try ZIPArchive.read(appData)
        let manifestData = try #require(entries.first(where: { $0.path == BackupRepository.manifestEntryPath })?.data)
        let manifestText = String(decoding: manifestData, as: UTF8.self)
        #expect(!manifestText.contains("old-secret-pw"))
        #expect(!manifestText.contains("old-token"))
        #expect(!manifestText.contains("old-uid"))
        #expect(!manifestText.contains("old-cookie"))
        #expect(manifestText.contains("a.example"))

        let summary = try await coordinatorA.inspectBackup(data: appData)
        #expect(summary.kind == .app)
        #expect(summary.comics == 1)
        #expect(summary.lists == 1)
        #expect(summary.sources == 1)

        // Legacy encrypted archive is rejected cleanly.
        let legacyEncrypted = Data([0x4F, 0x48, 0x4F, 0x45, 0x4E, 0x43, 0x01]) + Data(repeating: 0, count: 64)
        await #expect(throws: BackupError.self) {
            _ = try await coordinatorA.inspectBackup(data: legacyEncrypted)
        }

        // Export plain favorites backup.
        let favData = try await coordinatorA.exportBackup(kind: .favorites)
        let favSummary = try await coordinatorA.inspectBackup(data: favData)
        #expect(favSummary.kind == .favorites)
        #expect(favSummary.comics == 1)
        #expect(favSummary.sources == 0)

        // Target environment B with pre-existing comic and newer credentials for src1.
        let dbB = try InMemoryOhoDatabase()
        let prefsB = InMemoryPreferencesStore()
        let registryB = SourceRegistry(sourcesStore: dbB.sources, snapshotsStore: dbB.snapshots)
        let sourcesB = SourceRepository(
            rootDirectory: rootB,
            registry: registryB,
            runtimeFactory: factory,
            httpTransport: transport
        )
        _ = try await sourcesB.install(scriptData: sampleSourceScript(id: "src1", name: "Src 1"))
        try await dbB.sources.saveSetting(sourceId: "src1", key: "password", value: nil, secret: true)
        try await registryB.secretsStore.set(sourceId: "src1", key: "password", value: "new-secret-pw")
        try await registryB.secretsStore.set(sourceId: "src1", key: "credentials", value: "new-token")
        try await registryB.saveState(sourceId: "src1", key: "uid", value: .string("new-uid"))
        await sourcesB.cookieJar(for: "src1").importCookies([
            StoredCookie(name: "sid", value: "new-cookie", domain: "a.example", path: "/")
        ])

        let existingList = try await dbB.favorites.createList(name: "Existing")
        let comic2 = ComicSummary(sourceId: "src2", id: "200", title: "Book Two")
        try await dbB.favorites.addComic(
            FavoriteItem(identity: comic2.identity, title: comic2.title, summary: comic2),
            to: [existingList]
        )

        let backupB = BackupRepository(backupStore: dbB.backup, preferencesStore: prefsB, sourceRepository: sourcesB)

        // Merge keeps existing comic + existing credentials, and merges backed-up non-secret settings & shared filters.
        _ = try await backupB.restore(data: appData, mode: .merge)
        let afterMerge = try await dbB.favorites.loadSnapshot()
        #expect(afterMerge.comics.count == 2)
        #expect(try await sourcesB.listInstalled().map(\.manifest.id) == ["src1"])
        #expect(await prefsB.getBool(.downloadsWifiOnly) == true)
        #expect(try await registryB.loadSettings(sourceId: "src1")["server"] == .string("https://a.example"))
        #expect(try await registryB.secretsStore.get(sourceId: "src1", key: "password") == "new-secret-pw")
        #expect(try await registryB.secretsStore.get(sourceId: "src1", key: "credentials") == "new-token")
        #expect(try await registryB.loadState(sourceId: "src1")["uid"] == .string("new-uid"))
        #expect(try await registryB.loadSharedFilters(sourceId: "src1") == ["lang": .string("zh")])
        #expect(await sourcesB.cookieJar(for: "src1").exportCookies().first?.value == "new-cookie")

        // Overwrite replaces sources and clears old credentials so user must re-login; never restores old credentials.
        _ = try await backupB.restore(data: appData, mode: .overwrite)
        #expect(try await registryB.loadSettings(sourceId: "src1")["server"] == .string("https://a.example"))
        #expect(try await registryB.secretsStore.exportSource(sourceId: "src1").isEmpty)
        #expect(try await registryB.loadState(sourceId: "src1")["uid"] == nil)
        #expect(try await registryB.loadSharedFilters(sourceId: "src1") == ["lang": .string("zh")])
        #expect(await sourcesB.cookieJar(for: "src1").exportCookies().isEmpty)

        // Overwrite with favorites-only backup replaces favorites.
        _ = try await backupB.restore(data: favData, mode: .overwrite)
        let afterOverwrite = try await dbB.favorites.loadSnapshot()
        #expect(afterOverwrite.comics.count == 1)
        #expect(afterOverwrite.comics.first?.comicId == "100")

        await sourcesA.close()
        await sourcesB.close()
    }

    @Test("imports Flutter oho portable .ohobackup and .ohofavorites without formatVersion")
    func flutterPortableBackupImport() async throws {
        let root = try makeTempDir("backup-flutter")
        defer { try? FileManager.default.removeItem(at: root) }

        let flutterFavPayload: JSONValue = .object([
            "type": .string("oho-favorites-backup"),
            "createdAt": .string("2026-12-19T12:00:00.123456Z"),
            "data": .object([
                "images": .array([]),
                "following": .array([]),
                "lists": .array([
                    .object(["id": .int(1), "name": .string("默认"), "sortOrder": .int(0)])
                ]),
                "comics": .array([
                    .object([
                        "source": .string("demo"),
                        "comicId": .string("c42"),
                        "title": .string("Flutter Comic"),
                        "metadata": .null,
                        "addedAt": .int(1_700_000_000_000),
                    ])
                ]),
                "memberships": .array([
                    .object([
                        "listId": .int(1),
                        "source": .string("demo"),
                        "comicId": .string("c42"),
                        "sortOrder": .int(0),
                        "addedAt": .int(1_700_000_000_000),
                    ])
                ]),
                "views": .array([]),
                "settings": .array([.object(["id": .int(0), "lastVisitedListId": .int(1)])]),
                "history": .array([]),
                "readLater": .array([]),
                "snapshots": .array([]),
                "displays": .array([]),
            ]),
            "preferences": .object([:]),
        ])
        let favZip = try ZIPArchive.write(entries: [
            (path: "backup.json", data: try flutterFavPayload.encodeData())
        ])

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let backup = BackupRepository(backupStore: db.backup, preferencesStore: prefs)

        let summary = try await backup.inspect(data: favZip)
        #expect(summary.kind == .favorites)
        #expect(summary.comics == 1)
        #expect(summary.lists == 1)

        _ = try await backup.restore(data: favZip, mode: .merge)
        let restored = try await db.favorites.loadSnapshot()
        #expect(restored.comics.count == 1)
        #expect(restored.comics.first?.title == "Flutter Comic")

        // Also test portable app backup with preferences and source script; credentials & auth state are ignored.
        let flutterAppPayload: JSONValue = .object([
            "type": .string("oho-app-backup"),
            "createdAt": .string("2026-12-19T12:00:00Z"),
            "data": flutterFavPayload["data"]!,
            "preferences": .object([
                "downloads.wifiOnly": .bool(true)
            ]),
            "sources": .array([
                .object([
                    "script": .string(String(decoding: sampleSourceScript(id: "fl-src", name: "Flutter Src"), as: UTF8.self)),
                    "enabled": .bool(true),
                    "order": .int(0),
                    "state": .object([
                        "settings": .array([
                            .object(["key": .string("server"), "value": .string("https://fl.example"), "secret": .bool(false)]),
                            .object(["key": .string("apiKey"), "value": .string("should-ignore"), "secret": .bool(true)]),
                        ]),
                        "state": .object([
                            "cursor": .string("abc"),
                            "uid": .string("stale-uid"),
                            SourceRegistry.sharedFiltersKey: .object(["sort": .string("new")]),
                        ]),
                    ]),
                    "secrets": .object(["token": .string("tok123")]),
                    "cookies": .object([:]),
                ])
            ]),
        ])
        let appZip = try ZIPArchive.write(entries: [
            (path: "backup.json", data: try flutterAppPayload.encodeData())
        ])

        let db2 = try InMemoryOhoDatabase()
        let prefs2 = InMemoryPreferencesStore()
        let registry2 = SourceRegistry(sourcesStore: db2.sources, snapshotsStore: db2.snapshots)
        let factory = RepoMockJSRuntimeFactory(descriptor: baseSourceDescriptor())
        let transport = RepoStubHTTPTransport { req in
            HTTPResponseData(statusCode: 200, url: req.url, body: Data())
        }
        let sources2 = SourceRepository(
            rootDirectory: root,
            registry: registry2,
            runtimeFactory: factory,
            httpTransport: transport
        )
        let backup2 = BackupRepository(backupStore: db2.backup, preferencesStore: prefs2, sourceRepository: sources2)
        let appSummary = try await backup2.restore(
            data: appZip,
            mode: .overwrite
        )
        #expect(appSummary.kind == .app)
        #expect(appSummary.comics == 1)
        #expect(appSummary.sources == 1)
        #expect(await prefs2.getBool(.downloadsWifiOnly) == true)
        #expect(try await sources2.listInstalled().map(\.manifest.id) == ["fl-src"])
        #expect(try await registry2.loadSettings(sourceId: "fl-src")["server"] == .string("https://fl.example"))
        #expect(try await registry2.loadSettings(sourceId: "fl-src")["apiKey"] == nil)
        #expect(try await registry2.secretsStore.exportSource(sourceId: "fl-src").isEmpty)
        #expect(try await registry2.loadState(sourceId: "fl-src")["uid"] == nil)
        #expect(try await registry2.loadState(sourceId: "fl-src")["cursor"] == nil)
        #expect(try await registry2.loadSharedFilters(sourceId: "fl-src") == ["sort": .string("new")])
        await sources2.close()
    }

    @Test("logs backup export, restore, and failure events to AppLog")
    func backupLogsEventsAndFailures() async throws {
        struct FailingRestoreBackupStore: BackupStoreProtocol {
            func exportAll() async throws -> DatabaseBackupPayload {
                DatabaseBackupPayload()
            }

            func restoreAll(_ payload: DatabaseBackupPayload, mode: BackupRestoreMode) async throws {
                throw PersistenceError("SQLite exec failed: simulated error")
            }
        }

        let log = AppLog(directory: nil, isVerbose: false)
        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let backup = BackupRepository(backupStore: db.backup, preferencesStore: prefs, log: log)

        let favData = try await backup.export(kind: .favorites)
        _ = try await backup.restore(data: favData, mode: .overwrite)

        let failingBackup = BackupRepository(
            backupStore: FailingRestoreBackupStore(),
            preferencesStore: prefs,
            log: log
        )
        await #expect(throws: PersistenceError.self) {
            _ = try await failingBackup.restore(data: favData, mode: .overwrite)
        }

        let entries = await log.snapshot().entries
        #expect(entries.contains { $0.tag == "backup" && $0.level == .info && $0.message.contains("Exported favorites backup") })
        #expect(entries.contains { $0.tag == "backup" && $0.level == .info && $0.message.contains("Restored favorites backup") })
        #expect(
            entries.contains {
                $0.tag == "backup"
                    && $0.level == .error
                    && $0.message == "Restore backup failed"
                    && ($0.error?.contains("simulated error") ?? false)
            })
        #expect(
            entries.contains {
                $0.tag == "backup"
                    && $0.level == .error
                    && $0.message == "Rollback database failed"
            })
    }
}

// MARK: - TagTranslationRepository Tests

@Suite("TagTranslationRepository")
struct TagTranslationRepositoryTests {
    @Test("load, enable, translate, suggestions, and Wi-Fi update gating")
    func tagTranslationFlow() async throws {
        let root = try makeTempDir("tags")
        defer { try? FileManager.default.removeItem(at: root) }

        let dictData = sampleTagDictionaryData()
        let transport = RepoStubHTTPTransport { req in
            HTTPResponseData(statusCode: 200, url: req.url, body: dictData)
        }
        let prefs = InMemoryPreferencesStore()
        let cacheURL = root.appendingPathComponent("db.text.json")
        let repo = TagTranslationRepository(
            preferencesStore: prefs,
            cacheFileURL: cacheURL,
            httpTransport: transport
        )

        try await repo.setEnabled(true)
        #expect(await repo.isEnabled())

        // Cellular connectivity must not trigger update.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let updatedCellular = try await repo.checkForUpdates(connectivity: .cellular, now: now)
        #expect(!updatedCellular)
        #expect(transport.requestCount == 0)

        // Wi-Fi triggers initial download.
        let updatedWifi = try await repo.checkForUpdates(connectivity: .wifi, now: now)
        #expect(updatedWifi)
        #expect(transport.requestCount == 1)

        // Translations and suggestions work.
        #expect(await repo.label(namespace: "female", name: "glasses") == "眼镜")
        #expect(await repo.groupLabel("female") == "女性")
        let suggestions = await repo.suggestions(for: "gla")
        #expect(suggestions.contains { $0.name == "glasses" && $0.translation == "眼镜" })

        // Throttled within 15 minutes.
        let throttled = try await repo.checkForUpdates(connectivity: .wifi, now: now.addingTimeInterval(60))
        #expect(!throttled)
        #expect(transport.requestCount == 1)

        // Weekly interval skips download even after 15-minute throttle expires.
        let withinWeek = try await repo.checkForUpdates(connectivity: .wifi, now: now.addingTimeInterval(3600))
        #expect(!withinWeek)
        #expect(transport.requestCount == 1)

        // After 1 week, Wi-Fi triggers refresh.
        let afterWeek = try await repo.checkForUpdates(
            connectivity: .wifi,
            now: now.addingTimeInterval(7 * 24 * 60 * 60 + 120)
        )
        #expect(afterWeek)
        #expect(transport.requestCount == 2)

        // Disabling suppresses lookups.
        try await repo.setEnabled(false)
        #expect(await repo.label(namespace: "female", name: "glasses") == nil)
    }
}
