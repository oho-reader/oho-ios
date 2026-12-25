import Foundation
import Testing

@testable import OhoCore

// MARK: - Test Helpers

private func makeTempDirectory(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("oho-discovery-tests-\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeScriptData(id: String, name: String, version: String = "1.0.0") -> Data {
    let script = """
        /* @oho-source
        {
          "id": "\(id)",
          "name": "\(name)",
          "version": "\(version)",
          "apiVersion": 1
        }
        */
        """
    return Data(script.utf8)
}

private actor CallCounter {
    private(set) var count = 0
    private(set) var batches: [[String]] = []
    private(set) var log: [String] = []

    func increment() -> Int {
        count += 1
        return count
    }

    func recordBatch(_ batch: [String]) {
        batches.append(batch)
    }

    func append(_ value: String) {
        log.append(value)
    }
}

private func makeFullDescriptor(
    explore: [JSONValue] = [],
    display: SourceDisplay? = nil
) -> JSONValue {
    var obj: [String: JSONValue] = [
        "methods": .array(
            [
                "getComic", "getChapter", "resolveImage",
                "getHome", "getList", "getCategories", "search",
                "getFavoriteFolders", "getFavoriteComics", "getFavoriteStates",
                "setFavorite", "formatTagQuery", "resolveInput",
            ].map { .string($0) }),
        "readingMode": .string("chapters"),
        "pagination": .string("page"),
        "explore": .array(explore),
    ]
    if let display {
        obj["display"] = .object(display.toJSON())
    }
    return .object(obj)
}

private func comicJSON(
    id: String,
    title: String,
    tags: [String] = []
) -> JSONValue {
    var fields: [String: JSONValue] = [:]
    if !tags.isEmpty {
        fields["tags"] = .object([
            "state": .string("value"),
            "items": .array(tags.map { .object(["text": .string($0)]) }),
        ])
    }
    return .object([
        "id": .string(id),
        "title": .string(title),
        "fields": .object(fields),
    ])
}

// MARK: - AppResources Tests

@Suite("AppResources")
struct AppResourcesTests {
    @Test("runs cleanups in LIFO order, continues on errors, rethrows first, and is idempotent")
    func lifoIdempotentErrorPropagation() async throws {
        struct BoomA: Error {}
        struct BoomB: Error {}

        let order = CallCounter()
        let resources = AppResources()

        try await resources.own { await order.append("first") }
        try await resources.own {
            await order.append("second-throws-B")
            throw BoomB()
        }
        try await resources.own {
            await order.append("third-throws-A")
            throw BoomA()
        }

        do {
            try await resources.close()
            Issue.record("Expected BoomA to be thrown")
        } catch is BoomA {
            // Expected first error in LIFO order.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(await order.log == ["third-throws-A", "second-throws-B", "first"])

        // Subsequent close is idempotent and does not re-run cleanups or rethrow.
        try await resources.close()
        #expect(await order.log.count == 3)

        // Registering after close is rejected.
        await #expect(throws: LibraryValidationError.self) {
            try await resources.own { await order.append("late") }
        }
    }
}

// MARK: - ComicRepository & ReadingSession Tests

@Suite("ComicRepository & ReadingSession")
struct ComicAndReadingTests {
    @Test("resolves local, downloaded, and remote chapter content in priority order")
    func unifiedChapterResolution() async throws {
        let root = try makeTempDirectory("chapters")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let transport = StubHTTPTransport { req in
            if req.url.absoluteString.contains("remote-page") {
                return HTTPResponseData(statusCode: 200, url: req.url, body: Data("REMOTE".utf8))
            }
            return HTTPResponseData(statusCode: 200, url: req.url, body: Data("OK".utf8))
        }

        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeFullDescriptor()],
            handlers: [
                "alpha": { method, _ in
                    switch method {
                    case "getComic":
                        return .object([
                            "id": .string("c1"),
                            "title": .string("Remote Comic"),
                            "chapters": .array([
                                .object(["id": .string("ch1"), "title": .string("Ch 1"), "order": .double(1)]),
                                .object(["id": .string("ch2"), "title": .string("Ch 2"), "order": .double(2)]),
                            ]),
                        ])
                    case "getChapter":
                        return .object([
                            "pages": .array([.object(["url": .string("https://example.com/remote-page.jpg")])])
                        ])
                    case "resolveImage":
                        return .object(["url": .string("https://example.com/remote-page.jpg")])
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources", isDirectory: true),
            registry: registry,
            runtimeFactory: factory,
            httpTransport: transport
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let localFiles = ImportedComicFileStore(baseDirectory: root)
        let localRepo = ImportedComicsRepository(store: db.importedComics, files: localFiles, historyStore: db.history)
        let importResult = try await localRepo.importCandidates(
            [
                ImportCandidate(title: "Local Comic", chapters: [(title: "Local Ch 1", pages: [Data("LOCAL".utf8)])])
            ], replaceConflicts: true)
        let localComic = try #require(importResult.imported.first)

        let downloadFiles = DownloadFileStore(
            rootDirectory: root.appendingPathComponent("downloads", isDirectory: true))
        let downloadCovers = DownloadCoverStore(
            rootDirectory: root.appendingPathComponent("dlcovers", isDirectory: true))
        let downloadRepo = DownloadRepository(
            store: db.downloads,
            fileStore: downloadFiles,
            coverStore: downloadCovers,
            preferences: DownloadPreferences(store: prefs),
            chapterLoader: { _, _ in
                DownloadLoadedChapter(pages: [.string("p0")]) { _ in Data("DOWNLOADED".utf8) }
            }
        )
        let remoteSummary = ComicSummary(sourceId: "alpha", id: "c1", title: "Remote Comic")
        _ = try await downloadRepo.enqueue(
            comic: remoteSummary,
            chapter: ChapterInfo(id: "ch1", title: "Ch 1", order: 1),
            pageCount: 1
        )
        await downloadRepo.runNextIfPossible()
        await downloadRepo.waitForActiveTasks()

        let comicRepo = ComicRepository(
            sourceRepository: sourceRepo,
            importedComicsRepository: localRepo,
            downloadRepository: downloadRepo,
            comicCache: ComicCache(),
            coverCache: CoverCache()
        )

        // 1. Local comic
        let localContent = try await comicRepo.chapter(comic: localComic.summary, chapterId: localComic.chapters[0].id)
        #expect(try await localContent.readPage(0) == Data("LOCAL".utf8))

        // 2. Downloaded remote chapter (takes precedence over remote)
        let downloadedContent = try await comicRepo.chapter(comic: remoteSummary, chapterId: "ch1")
        #expect(try await downloadedContent.readPage(0) == Data("DOWNLOADED".utf8))

        // 3. Remote-only chapter
        let remoteContent = try await comicRepo.chapter(comic: remoteSummary, chapterId: "ch2")
        #expect(try await remoteContent.readPage(0) == Data("REMOTE".utf8))
    }

    @Test("singleflight refresh deduplicates concurrent getComic calls")
    func singleflightRefresh() async throws {
        let root = try makeTempDirectory("singleflight")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let counter = CallCounter()

        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeFullDescriptor()],
            handlers: [
                "alpha": { method, _ in
                    if method == "getComic" {
                        let count = await counter.increment()
                        try await Task.sleep(nanoseconds: 50_000_000)
                        return .object([
                            "id": .string("c1"),
                            "title": .string("Refresh \(count)"),
                            "chapters": .array([]),
                        ])
                    }
                    return .null
                }
            ]
        )
        let sourceRepo = SourceRepository(
            rootDirectory: root,
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let comicRepo = ComicRepository(sourceRepository: sourceRepo)
        let identity = ComicIdentity("alpha", "c1")

        async let first = comicRepo.refreshInformation(identity: identity)
        async let second = comicRepo.refreshInformation(identity: identity)
        let (d1, d2) = try await (first, second)

        #expect(await counter.count == 1)
        #expect(d1.summary.title == d2.summary.title)
    }

    @Test("cover resolves missing coverUrl via details, retries 503, and caches explicit no-cover")
    func coverResolutionAndRetry() async throws {
        let root = try makeTempDirectory("cover-resolve")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let detailCalls = CallCounter()
        let coverAttempts = CallCounter()

        let transport = StubHTTPTransport { req in
            if req.url.absoluteString == "https://example.com/resolved-cover.jpg" {
                let attempt = await coverAttempts.increment()
                if attempt == 1 {
                    return HTTPResponseData(statusCode: 503, url: req.url, body: Data())
                }
                return HTTPResponseData(statusCode: 200, url: req.url, body: Data("COVER_BYTES".utf8))
            }
            return HTTPResponseData(statusCode: 404, url: req.url, body: Data())
        }

        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeFullDescriptor()],
            handlers: [
                "alpha": { method, args in
                    if method == "getComic" {
                        _ = await detailCalls.increment()
                        let comicId = args.objectValue?["comicId"]?.stringValue ?? ""
                        if comicId == "c-with-cover" {
                            return .object([
                                "id": .string("c-with-cover"),
                                "title": .string("Imported Comic"),
                                "coverUrl": .string("https://example.com/resolved-cover.jpg"),
                                "chapters": .array([]),
                            ])
                        }
                        return .object([
                            "id": .string(comicId),
                            "title": .string("No Cover Comic"),
                            "chapters": .array([]),
                        ])
                    }
                    return .null
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources", isDirectory: true),
            registry: registry,
            runtimeFactory: factory,
            httpTransport: transport
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let snapshotRepo = ComicSnapshotRepository(store: db.snapshots)
        let comicRepo = ComicRepository(
            sourceRepository: sourceRepo,
            comicCache: ComicCache(),
            coverCache: CoverCache(),
            snapshotRepository: snapshotRepo,
            coverRetryDelay: { _ in }
        )

        // 1. Imported favorite with nil coverUrl resolves via getComic and retries transient 503.
        let importedWithoutCover = ComicSummary(sourceId: "alpha", id: "c-with-cover", title: "Imported Comic")
        let bytes = try await comicRepo.cover(for: importedWithoutCover)
        #expect(bytes == Data("COVER_BYTES".utf8))
        #expect(await coverAttempts.count == 2)

        // 2. Subsequent cover call hits CoverCache via persisted snapshot without extra network calls.
        let cachedBytes = try await comicRepo.cover(for: importedWithoutCover)
        #expect(cachedBytes == Data("COVER_BYTES".utf8))
        #expect(await coverAttempts.count == 2)

        // 3. Comic explicitly returning no coverUrl is recorded so it does not re-fetch details repeatedly.
        let noCoverComic = ComicSummary(sourceId: "alpha", id: "c-no-cover", title: "No Cover Comic")
        let firstNil = try await comicRepo.cover(for: noCoverComic)
        #expect(firstNil == nil)
        let callsAfterFirst = await detailCalls.count
        let secondNil = try await comicRepo.cover(for: noCoverComic)
        #expect(secondNil == nil)
        #expect(await detailCalls.count == callsAfterFirst)
    }

    @Test("ReadingSession.prepare resumes saved history or falls back per policy")
    func readingSessionResumePolicies() async throws {
        let db = try InMemoryOhoDatabase()
        let historyRepo = HistoryRepository(store: db.history)
        let comicRepo = ComicRepository()

        let summary = ComicSummary(sourceId: "alpha", id: "c1", title: "Story")
        let chapters = [
            ChapterInfo(id: "ch1", title: "Ch 1", order: 1),
            ChapterInfo(id: "ch2", title: "Ch 2", order: 2),
        ]
        let details = ComicDetails(summary, chapters: chapters)

        // Save history pointing to valid ch2 at page 5.
        try await historyRepo.save(
            HistoryEntry(
                identity: summary.identity,
                chapterId: "ch2",
                chapterNumber: 2,
                hasMultipleChapters: true,
                title: "Ch 2",
                pageCount: 10,
                position: ReadingPosition(pageIndex: 5, pageOffset: 0.4, completed: false),
                lastReadAt: Date()
            )
        )

        let resumed = try await ReadingSession.prepare(
            comic: summary,
            details: details,
            policy: .requireSavedChapter,
            comicRepository: comicRepo,
            historyRepository: historyRepo
        )
        #expect(resumed.initialChapter.id == "ch2")
        #expect(resumed.initialPosition.pageIndex == 5)

        // Save history pointing to removed chapter.
        try await historyRepo.save(
            HistoryEntry(
                identity: summary.identity,
                chapterId: "ch-gone",
                chapterNumber: 3,
                hasMultipleChapters: true,
                title: "Gone",
                pageCount: 10,
                position: ReadingPosition(pageIndex: 2),
                lastReadAt: Date()
            )
        )

        await #expect(throws: SourceException.self) {
            _ = try await ReadingSession.prepare(
                comic: summary,
                details: details,
                policy: .requireSavedChapter,
                comicRepository: comicRepo,
                historyRepository: historyRepo
            )
        }

        let fallback = try await ReadingSession.prepare(
            comic: summary,
            details: details,
            policy: .firstAvailableChapter,
            comicRepository: comicRepo,
            historyRepository: historyRepo
        )
        #expect(fallback.initialChapter.id == "ch1")
        #expect(fallback.initialPosition.pageIndex == 0)
    }

    @Test("FavoriteOpenAction resolves menu, details, read, offline, and local decisions")
    func favoriteOpenActionResolution() {
        #expect(
            FavoriteOpenAction.details.resolveOpenDecision(isLocal: false, hasDownloads: false)
                == .openDetails
        )
        #expect(
            FavoriteOpenAction.read.resolveOpenDecision(isLocal: false, hasDownloads: true)
                == .openReader(isOffline: false, resumePolicy: .requireSavedChapter)
        )
        #expect(
            FavoriteOpenAction.offline.resolveOpenDecision(isLocal: false, hasDownloads: true)
                == .openReader(isOffline: true, resumePolicy: .firstAvailableChapter)
        )
        #expect(
            FavoriteOpenAction.offline.resolveOpenDecision(isLocal: false, hasDownloads: false)
                == .menu(actions: [.details, .read, .offline], offlineEnabled: false)
        )
        #expect(
            FavoriteOpenAction.menu.resolveOpenDecision(isLocal: false, hasDownloads: true)
                == .menu(actions: [.details, .read, .offline], offlineEnabled: true)
        )
        #expect(
            FavoriteOpenAction.details.resolveOpenDecision(isLocal: true, hasDownloads: false)
                == .openReader(isOffline: false, resumePolicy: .firstAvailableChapter)
        )
        #expect(
            FavoriteOpenAction.offline.resolveOpenDecision(isLocal: true, hasDownloads: false, showActions: true)
                == .menu(actions: [.read], offlineEnabled: false)
        )
    }

    @Test("ReadingSession.prepare in offline mode only uses downloaded chapters")
    func readingSessionOfflineOnly() async throws {
        let root = try makeTempDirectory("offline-session")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let historyRepo = HistoryRepository(store: db.history)
        let downloadRepo = DownloadRepository(
            store: db.downloads,
            fileStore: DownloadFileStore(rootDirectory: root.appendingPathComponent("downloads")),
            coverStore: DownloadCoverStore(rootDirectory: root.appendingPathComponent("covers")),
            preferences: DownloadPreferences(store: prefs),
            chapterLoader: { _, _ in
                DownloadLoadedChapter(
                    pages: [.string("p1")],
                    fetchPage: { _ in Data("offline-page".utf8) }
                )
            }
        )
        let summary = ComicSummary(sourceId: "alpha", id: "c1", title: "Offline Story")
        let downloadedChapter = ChapterInfo(id: "ch2", title: "Ch 2", order: 2)
        _ = try await downloadRepo.enqueue(comic: summary, chapter: downloadedChapter, pageCount: 1)
        await downloadRepo.waitForActiveTasks()

        let comicRepo = ComicRepository(downloadRepository: downloadRepo)

        // History points to undownloaded ch1; offline mode should restrict directory to ch2 and fall back to ch2.
        try await historyRepo.save(
            HistoryEntry(
                identity: summary.identity,
                chapterId: "ch1",
                chapterNumber: 1,
                hasMultipleChapters: true,
                title: "Ch 1",
                pageCount: 10,
                position: ReadingPosition(pageIndex: 3),
                lastReadAt: Date()
            )
        )

        let session = try await ReadingSession.prepare(
            comic: summary,
            policy: .firstAvailableChapter,
            isOffline: true,
            comicRepository: comicRepo,
            historyRepository: historyRepo
        )
        #expect(session.isOffline == true)
        #expect(session.initialChapter.id == "ch2")
        let dirItems = await session.directory.items
        #expect(dirItems.map(\.id) == ["ch2"])

        let content = try await comicRepo.chapter(comic: summary, chapterId: "ch2", offlineOnly: true)
        #expect(try await content.readPage(0) == Data("offline-page".utf8))

        await #expect(throws: SourceException.self) {
            _ = try await comicRepo.chapter(comic: summary, chapterId: "ch1", offlineOnly: true)
        }
    }
}

// MARK: - FollowingCheckCoordinator Tests

@Suite("FollowingCheckCoordinator")
struct FollowingCheckCoordinatorTests {
    @Test("batches checks and claims daily automatic check once per day")
    func followingCheckAndAutoClaim() async throws {
        let root = try makeTempDirectory("following")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let followingPrefs = FollowingPreferences(store: prefs)
        try await followingPrefs.setEnabled(true)

        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeFullDescriptor()],
            handlers: [
                "alpha": { method, args in
                    if method == "getComic" {
                        let id =
                            args.objectValue?["comicId"]?.stringValue
                            ?? args.objectValue?["id"]?.stringValue
                            ?? "c1"
                        return .object([
                            "id": .string(id),
                            "title": .string("Comic \(id)"),
                            "chapters": .array([
                                .object(["id": .string("ch1"), "title": .string("Ch 1"), "order": .double(1)]),
                                .object(["id": .string("ch2"), "title": .string("Ch 2"), "order": .double(2)]),
                            ]),
                        ])
                    }
                    return .null
                }
            ]
        )

        let sourceRepo = SourceRepository(rootDirectory: root, registry: registry, runtimeFactory: factory)
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let followingRepo = FollowingRepository(store: db.following)
        for index in 1...5 {
            let summary = ComicSummary(sourceId: "alpha", id: "c\(index)", title: "Comic c\(index)")
            try await followingRepo.add(
                summary: summary,
                chapters: [ChapterInfo(id: "ch1", title: "Ch 1", order: 1)]
            )
        }

        let comicRepo = ComicRepository(sourceRepository: sourceRepo, followingRepository: followingRepo)
        let coordinator = FollowingCheckCoordinator(
            followingRepository: followingRepo,
            comicRepository: comicRepo,
            preferences: followingPrefs
        )

        let fixedDate = Date(timeIntervalSince1970: 1_735_689_600)
        let firstRun = try await coordinator.checkAutomatically(now: fixedDate)
        #expect(firstRun?.count == 5)
        let entries = try await followingRepo.list()
        #expect(entries.allSatisfy { $0.unread.count == 1 })

        // Second automatic check on the same day returns nil.
        let secondRun = try await coordinator.checkAutomatically(now: fixedDate)
        #expect(secondRun == nil)
    }
}

// MARK: - Discovery & SourceFavorites Tests

@Suite("Discovery & SourceFavorites Repositories")
struct DiscoveryRepositoriesTests {
    @Test("Explore, Category, Search (with local SearchFilterRule), and SourceFavorites batch size 4")
    func discoveryAndFavorites() async throws {
        let root = try makeTempDirectory("discovery")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let batchRecorder = CallCounter()

        let display = SourceDisplay(
            fields: ["tags": SourceDisplayField(label: "Tags", type: "text", action: "search")],
            list: SourceListDisplay(["tags": ["tags"]]),
            detail: ["tags"],
            capabilities: [:]
        )
        let exploreEntries: [JSONValue] = [
            .object([
                "id": .string("hot"),
                "title": .string("Hot"),
                "target": .object(["kind": .string("hot")]),
            ])
        ]

        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeFullDescriptor(explore: exploreEntries, display: display)],
            handlers: [
                "alpha": { method, args in
                    switch method {
                    case "getHome":
                        return .object([
                            "sections": .array([
                                .object([
                                    "id": .string("s1"),
                                    "title": .string("Top"),
                                    "comics": .array([comicJSON(id: "1", title: "Home One")]),
                                ])
                            ])
                        ])
                    case "getList":
                        return .object([
                            "items": .array([comicJSON(id: "2", title: "List One")]),
                            "totalPages": .int(1),
                        ])
                    case "getCategories":
                        return .object([
                            "groups": .array([
                                .object([
                                    "title": .string("Genre"),
                                    "items": .array([
                                        .object([
                                            "title": .string("Action"),
                                            "target": .object(["genre": .string("action")]),
                                        ])
                                    ]),
                                ])
                            ])
                        ])
                    case "search":
                        return .object([
                            "items": .array([
                                comicJSON(id: "1", title: "Good Comic", tags: ["safe"]),
                                comicJSON(id: "2", title: "Blocked Title", tags: ["safe"]),
                                comicJSON(id: "3", title: "Tagged Out", tags: ["spoiler"]),
                            ]),
                            "totalPages": .int(1),
                        ])
                    case "getFavoriteStates":
                        let ids = args.objectValue?["comicIds"]?.arrayValue?.compactMap(\.stringValue) ?? []
                        await batchRecorder.recordBatch(ids)
                        return .array(
                            ids.map { id in
                                .object([
                                    "comicId": .string(id),
                                    "isFavorited": .bool(true),
                                ])
                            })
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(rootDirectory: root, registry: registry, runtimeFactory: factory)
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let cache = ComicCache()

        // ExploreRepository
        let exploreRepo = ExploreRepository(
            sourceRepository: sourceRepo,
            preferences: ExplorePreferences(store: prefs),
            comicCache: cache
        )
        let entries = try await exploreRepo.entries()
        #expect(entries.count == 1)
        let sections = try await exploreRepo.getHome(entry: entries[0])
        #expect(sections.first?.comics.first?.title == "Home One")
        let explorePage = try await exploreRepo.getPage(entry: entries[0])
        #expect(explorePage.items.first?.title == "List One")

        // CategoryRepository
        let categoryRepo = CategoryRepository(
            sourceRepository: sourceRepo,
            preferences: CategoryPreferences(store: prefs),
            comicCache: cache
        )
        let catSources = try await categoryRepo.sources()
        #expect(catSources.map(\.id) == ["alpha"])
        try await categoryRepo.select(sourceId: "alpha")
        #expect(await categoryRepo.selectedSourceId() == "alpha")
        let groups = try await categoryRepo.getCategories(sourceId: "alpha")
        #expect(groups.first?.items.first?.title == "Action")
        let catPage = try await categoryRepo.getPage(entry: groups[0].items[0])
        #expect(catPage.items.first?.title == "List One")

        // SearchRepository with local SearchFilterRule filtering
        let filterPrefs = SearchFilterPreferences(store: prefs)
        try await filterPrefs.add(try SearchFilterRule(keyword: "Blocked", scope: .title, match: .contains))
        try await filterPrefs.add(try SearchFilterRule(keyword: "spoiler", scope: .tags, match: .exact))

        let tagRepo = TagTranslationRepository(
            preferencesStore: prefs,
            cacheFileURL: root.appendingPathComponent("tags.json")
        )
        let searchRepo = SearchRepository(
            sourceRepository: sourceRepo,
            preferences: SearchPreferences(store: prefs),
            filterPreferences: filterPrefs,
            tagTranslationRepository: tagRepo,
            comicCache: cache
        )
        try await searchRepo.addHistory("hero")
        #expect(await searchRepo.history() == ["hero"])

        let filtered = try await searchRepo.getPage(sourceId: "alpha", query: "hero")
        #expect(filtered.items.map(\.id) == ["1"])

        let unfiltered = try await searchRepo.getPage(sourceId: "alpha", query: "hero", applyLocalFilters: false)
        #expect(unfiltered.items.count == 3)

        // SourceFavoritesRepository batch size 4
        let favRepo = SourceFavoritesRepository(sourceRepository: sourceRepo, comicCache: cache)
        let ids = (1...10).map { "id-\($0)" }
        let states = try await favRepo.states(sourceId: "alpha", comicIds: ids)
        #expect(states.count == 10)
        #expect(await batchRecorder.batches.map(\.count) == [4, 4, 2])
    }

    @Test("SourceFavoritesRepository resolves multi-folder and single-container options")
    func testSourceFavoritesFolderData() async throws {
        let root = try makeTempDirectory("favorites-folder-data")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)

        let multiDescriptor: JSONValue = .object([
            "methods": .array([
                .string("getComic"),
                .string("getChapter"),
                .string("resolveImage"),
                .string("getFavoriteFolders"),
                .string("getFavoriteComics"),
                .string("createFavoriteFolder"),
            ]),
            "favorites": .object([
                "folders": .bool(true),
                "create": .bool(true),
                "membership": .string("multiple"),
            ]),
        ])

        let singleDescriptor: JSONValue = .object([
            "methods": .array([
                .string("getComic"),
                .string("getChapter"),
                .string("resolveImage"),
                .string("getFavoriteFolders"),
                .string("getFavoriteComics"),
            ]),
            "favorites": .object([
                "folders": .bool(false),
                "membership": .string("single"),
            ]),
        ])

        let factory = ScriptedJSRuntimeFactory(
            descriptors: [
                "multi": multiDescriptor,
                "single": singleDescriptor,
            ],
            handlers: [
                "multi": { method, _ in
                    if method == "getFavoriteFolders" {
                        return .array([
                            .object([
                                "id": .string("f1"),
                                "name": .string("Folder 1"),
                                "count": .int(3),
                                "capabilities": .array([.string("rename"), .string("delete"), .string("remove")]),
                            ]),
                            .object([
                                "id": .string("f2"),
                                "name": .string("Folder 2"),
                                "capabilities": .array([.string("remove")]),
                            ]),
                        ])
                    }
                    return .null
                },
                "single": { method, _ in
                    if method == "getFavoriteFolders" {
                        return .array([
                            .object([
                                "id": .string("default"),
                                "name": .string("Favorites"),
                                "capabilities": .array([.string("remove")]),
                            ])
                        ])
                    }
                    return .null
                },
            ]
        )

        let sourceRepo = SourceRepository(rootDirectory: root, registry: registry, runtimeFactory: factory)
        try await sourceRepo.install(scriptData: makeScriptData(id: "multi", name: "Multi Source"))
        try await sourceRepo.install(scriptData: makeScriptData(id: "single", name: "Single Source"))

        let favRepo = SourceFavoritesRepository(sourceRepository: sourceRepo)

        let multiData = try await favRepo.folderData(sourceId: "multi")
        #expect(multiData.options.hasFolders == true)
        #expect(multiData.options.canCreate == true)
        #expect(multiData.options.singleMembership == false)
        #expect(multiData.folders.map { $0.id } == ["f1", "f2"])
        #expect(multiData.folders.first?.count == 3)

        let singleData = try await favRepo.folderData(sourceId: "single")
        #expect(singleData.options.hasFolders == false)
        #expect(singleData.options.canCreate == false)
        #expect(singleData.options.singleMembership == true)
        #expect(singleData.folders.map { $0.id } == ["default"])
    }
}
