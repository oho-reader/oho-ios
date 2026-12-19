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
}

// MARK: - BackupRepository Tests

@Suite("BackupRepository")
struct BackupRepositoryTests {
    @Test("encrypted .ohobackup and plain .ohofavorites export, inspect, merge, and overwrite")
    func backupRoundtrip() async throws {
        let rootA = try makeTempDir("backup-a")
        let rootB = try makeTempDir("backup-b")
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        // Source environment A.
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

        let listId = try await dbA.favorites.createList(name: "Favs")
        let comic1 = ComicSummary(sourceId: "src1", id: "100", title: "Book One")
        try await dbA.favorites.addComic(
            FavoriteItem(identity: comic1.identity, title: comic1.title, summary: comic1), to: [listId])

        let backupA = BackupRepository(backupStore: dbA.backup, preferencesStore: prefsA, sourceRepository: sourcesA)
        let coordinatorA = BackupCoordinator(repository: backupA)

        // Export encrypted app backup with low iterations for fast test.
        let appData = try await coordinatorA.exportBackup(kind: .app, password: "correct-password", iterations: 100)
        #expect(BackupEncryption.isEncrypted(appData))

        let summary = try await coordinatorA.inspectBackup(data: appData, password: "correct-password", iterations: 100)
        #expect(summary.kind == .app)
        #expect(summary.comics == 1)
        #expect(summary.lists == 1)
        #expect(summary.sources == 1)

        // Wrong password fails.
        await #expect(throws: BackupEncryptionError.self) {
            _ = try await coordinatorA.inspectBackup(data: appData, password: "wrong-password", iterations: 100)
        }

        // Export plain favorites backup.
        let favData = try await coordinatorA.exportBackup(kind: .favorites)
        #expect(!BackupEncryption.isEncrypted(favData))
        let favSummary = try await coordinatorA.inspectBackup(data: favData)
        #expect(favSummary.kind == .favorites)
        #expect(favSummary.comics == 1)
        #expect(favSummary.sources == 0)

        // Target environment B with pre-existing comic.
        let dbB = try InMemoryOhoDatabase()
        let prefsB = InMemoryPreferencesStore()
        let registryB = SourceRegistry(sourcesStore: dbB.sources, snapshotsStore: dbB.snapshots)
        let sourcesB = SourceRepository(
            rootDirectory: rootB,
            registry: registryB,
            runtimeFactory: factory,
            httpTransport: transport
        )
        let existingList = try await dbB.favorites.createList(name: "Existing")
        let comic2 = ComicSummary(sourceId: "src2", id: "200", title: "Book Two")
        try await dbB.favorites.addComic(
            FavoriteItem(identity: comic2.identity, title: comic2.title, summary: comic2),
            to: [existingList]
        )

        let backupB = BackupRepository(backupStore: dbB.backup, preferencesStore: prefsB, sourceRepository: sourcesB)

        // Merge keeps existing comic and adds backed-up comic + source.
        _ = try await backupB.restore(data: appData, password: "correct-password", mode: .merge, iterations: 100)
        let afterMerge = try await dbB.favorites.loadSnapshot()
        #expect(afterMerge.comics.count == 2)
        #expect(try await sourcesB.listInstalled().map(\.manifest.id) == ["src1"])
        #expect(await prefsB.getBool(.downloadsWifiOnly) == true)

        // Overwrite replaces everything with backup contents.
        _ = try await backupB.restore(data: favData, mode: .overwrite)
        let afterOverwrite = try await dbB.favorites.loadSnapshot()
        #expect(afterOverwrite.comics.count == 1)
        #expect(afterOverwrite.comics.first?.comicId == "100")

        await sourcesA.close()
        await sourcesB.close()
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
