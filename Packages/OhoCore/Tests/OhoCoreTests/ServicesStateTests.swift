import Foundation
import Testing

@testable import OhoCore

private func makeTempDirectory(prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private final class LockedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ initial: Date) {
        self.date = initial
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        date = date.addingTimeInterval(seconds)
    }
}

@Suite("Preferences Store & Controllers")
struct PreferencesTests {
    @Test("PrefKey contains all 23 keys and excludes transient tag translation timestamps from backup")
    func prefKeyBackupPolicy() {
        #expect(PrefKey.allCases.count == 23)
        #expect(!PrefKey.tagTranslationLastAttempt.isBackedUp)
        #expect(!PrefKey.tagTranslationLastWifiProbe.isBackedUp)
        #expect(PrefKey.backupKeys.count == 21)
        #expect(PrefKey.themeSettings.isBackedUp)
        #expect(PrefKey.tagTranslationEnabled.isBackedUp)
    }

    @Test("Backup export/import filters excluded keys and rejects disallowed keys")
    func backupExportImport() async throws {
        let store = InMemoryPreferencesStore()
        try await store.setBool(.downloadsWifiOnly, true)
        try await store.setString(.downloadsConcurrency, "3")
        try await store.setString(.tagTranslationLastAttempt, "2026-01-01T00:00:00Z")
        try await store.setString(.tagTranslationLastWifiProbe, "2026-01-01T00:05:00Z")

        let exported = await store.exportBackup()
        #expect(exported[PrefKey.downloadsWifiOnly.rawValue] == .bool(true))
        #expect(exported[PrefKey.downloadsConcurrency.rawValue] == .string("3"))
        #expect(exported[PrefKey.tagTranslationLastAttempt.rawValue] == nil)
        #expect(exported[PrefKey.tagTranslationLastWifiProbe.rawValue] == nil)

        let target = InMemoryPreferencesStore()
        try await target.importBackup(exported)
        #expect(await target.getBool(.downloadsWifiOnly) == true)
        #expect(await target.getString(.downloadsConcurrency) == "3")

        var badBackup = exported
        badBackup[PrefKey.tagTranslationLastAttempt.rawValue] = .string("2026-01-01T00:00:00Z")
        await #expect(throws: PreferencesError.self) {
            try await target.importBackup(badBackup)
        }
    }

    @Test("FilePreferencesStore persists atomically across instances")
    func fileStorePersistence() async throws {
        let dir = try makeTempDirectory(prefix: "oho-prefs")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("prefs.json")

        let writer = FilePreferencesStore(fileURL: fileURL)
        try await writer.setBool(.imageFavoritesMasonry, true)
        try await writer.setStringList(.commentKeywords, ["spam", "ad"])

        let reader = FilePreferencesStore(fileURL: fileURL)
        #expect(await reader.getBool(.imageFavoritesMasonry) == true)
        #expect(await reader.getStringList(.commentKeywords) == ["spam", "ad"])
    }

    @Test("All typed preference controllers round-trip state correctly")
    func typedControllers() async throws {
        let store = InMemoryPreferencesStore()

        // ThemePreferences
        let theme = ThemePreferences(store: store)
        #expect(await theme.load() == ThemePreferencesState(mode: .system, palette: .pink))
        try await theme.setMode(.dark)
        try await theme.setPalette(.teal)
        #expect(await theme.load() == ThemePreferencesState(mode: .dark, palette: .teal))

        // HomePreferences
        let home = HomePreferences(store: store)
        try await home.setVisible(.following, false)
        try await home.setThumbnails(.history, false)
        try await home.reorder(from: 0, to: 1)
        let homeState = await home.load()
        #expect(!homeState.isVisible(.following))
        #expect(!homeState.showsThumbnails(.history))
        #expect(homeState.order[0] == .readLater)
        #expect(homeState.order[1] == .history)

        // ComicCardPreferences
        let cards = ComicCardPreferences(store: store)
        try await cards.setShowFavoriteBadge(false)
        let cardState = await cards.load()
        #expect(!cardState.showFavoriteBadge)
        #expect(cardState.showProgressBadge)

        // ReaderPreferences
        let reader = ReaderPreferences(store: store)
        try await reader.setMode(.continuous)
        try await reader.setPreloadPages(5)
        try await reader.setTapToTurn(true)
        let readerState = await reader.load()
        #expect(readerState.mode == .continuous)
        #expect(readerState.preloadPages == 5)
        #expect(readerState.tapToTurn)

        // SearchPreferences (history limit 50)
        let search = SearchPreferences(store: store)
        for i in 1...55 {
            try await search.recordQuery("query-\(i)")
        }
        try await search.recordQuery("query-10")
        try await search.selectSource("demo")
        let searchState = await search.load()
        #expect(searchState.history.count == 50)
        #expect(searchState.history.first == "query-10")
        #expect(searchState.selectedSourceId == "demo")

        // SearchFilterPreferences
        let searchFilters = SearchFilterPreferences(store: store)
        let rule = try SearchFilterRule(keyword: "blocked", scope: .title, match: .contains)
        try await searchFilters.add(rule)
        let comic = ComicSummary(sourceId: "s", id: "1", title: "A blocked title")
        #expect(await searchFilters.hides(comic))

        // ExplorePreferences
        let explore = ExplorePreferences(store: store)
        try await explore.setOrder(["a", "b", "a"])
        try await explore.setEnabled("b", false)
        try await explore.setFilters(["sort": .string("hot")], for: "a")
        let exploreState = await explore.load()
        #expect(exploreState.order == ["a", "b"])
        #expect(!exploreState.isEnabled("b"))
        #expect(await explore.filters(for: "a")["sort"] == .string("hot"))

        // CategoryPreferences
        let category = CategoryPreferences(store: store)
        try await category.selectSource("s1")
        try await category.setOrder(["s1", "s2"])
        try await category.setEnabled("s2", false)
        let catState = await category.load()
        #expect(catState.selectedSourceId == "s1")
        #expect(catState.order == ["s1", "s2"])
        #expect(!catState.isEnabled("s2"))

        // FollowingPreferences
        let following = FollowingPreferences(store: store)
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(try await following.claimDay(day) == false)
        try await following.setEnabled(true)
        #expect(try await following.claimDay(day) == true)
        #expect(try await following.claimDay(day) == false)

        // ImageFavoritesPreferences
        let imageFavs = ImageFavoritesPreferences(store: store)
        try await imageFavs.setMasonry(true)
        #expect(await imageFavs.loadMasonry() == true)

        // CommentFilterPreferences (trimmed + case-insensitive dedup)
        let comments = CommentFilterPreferences(store: store)
        #expect(try await comments.add("  Spoiler  ") == true)
        #expect(try await comments.add("spoiler") == false)
        #expect(try await comments.add("   ") == false)
        #expect(await comments.loadKeywords() == ["Spoiler"])
        #expect(await comments.hides("major SPOILER inside"))

        // FavoriteOpenActionPreferences
        let favOpen = FavoriteOpenActionPreferences(store: store)
        #expect(await favOpen.openAction() == .menu)
        try await favOpen.setOpenAction(.read)
        #expect(await favOpen.openAction() == .read)

        // DownloadPreferences (clamped 1...6, default 4)
        let downloads = DownloadPreferences(store: store)
        #expect(await downloads.concurrency() == 4)
        try await downloads.setConcurrency(99)
        #expect(await downloads.concurrency() == 6)
        try await downloads.setConcurrency(0)
        #expect(await downloads.concurrency() == 1)
        try await downloads.setWifiOnly(true)
        #expect(await downloads.isWifiOnly() == true)
    }
}

@Suite("Diagnostics AppLog")
struct AppLogTests {
    @Test("LogRedactor strips headers, bearer tokens, passwords, and sensitive URL params")
    func redaction() {
        let msg =
            "Authorization: Bearer supersecret123 cookie: sid=abc password=hunter2 "
            + "https://example.com/api?token=xyz&page=2"
        let redacted = LogRedactor.redactText(msg)
        #expect(!redacted.contains("supersecret123"))
        #expect(!redacted.contains("sid=abc"))
        #expect(!redacted.contains("hunter2"))
        #expect(!redacted.contains("token=xyz"))
        #expect(redacted.contains("page=2"))
        #expect(redacted.contains(LogRedactor.marker))

        let fields = LogRedactor.redactFields([
            "Authorization": "Bearer abc",
            "password": "secret",
            "source": "demo",
        ])
        #expect(fields["Authorization"] == LogRedactor.marker)
        #expect(fields["password"] == LogRedactor.marker)
        #expect(fields["source"] == "demo")
    }

    @Test("AppLog persists JSONL files, supports filtering, verbose toggle, and text export")
    func persistenceAndExport() async throws {
        let dir = try makeTempDirectory(prefix: "oho-logs")
        defer { try? FileManager.default.removeItem(at: dir) }

        let log = AppLog(directory: dir, isVerbose: false)
        await log.debug(tag: "net", message: "hidden debug")
        await log.info(tag: "net", message: "connected", sourceId: "demo", fields: ["token": "secret123"])
        await log.error(tag: "parse", message: "failed once", sourceId: "demo", error: "bad json")
        await log.error(tag: "parse", message: "failed duplicate", sourceId: "demo", error: "bad json")
        await log.setVerbose(true)
        await log.debug(tag: "net", message: "visible debug")
        await log.flush()

        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(files.contains { $0.lastPathComponent.hasPrefix("oho-v4-") && $0.pathExtension == "jsonl" })

        let history = await log.snapshot()
        #expect(history.storageAvailable)
        #expect(history.entries.count == 3)
        #expect(history.entries.contains { $0.message == "visible debug" })
        #expect(!history.entries.contains { $0.message == "hidden debug" })

        let errorExport = await log.exportText(
            filter: LogFilter(levels: [.error], sources: ["demo"]),
            appVersion: "2.0.0"
        )
        #expect(errorExport.contains("App Version: 2.0.0"))
        #expect(errorExport.contains("failed once"))
        #expect(!errorExport.contains("connected"))

        await log.clear()
        let afterClear = await log.snapshot()
        #expect(afterClear.entries.isEmpty)
    }
}

@Suite("Disk Caches & File Stores")
struct DiskCacheTests {
    @Test("ComicCache respects 15-minute TTL and retains library keys on flush")
    func comicCacheTTLAndRetention() async throws {
        let dir = try makeTempDirectory(prefix: "oho-comic-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = LockedDate(Date(timeIntervalSince1970: 1_700_000_000))

        let cache = ComicCache(directory: dir, now: { clock.now() })
        await cache.initialize()
        await cache.putList(key: "list:1", sourceId: "s", data: ["ok": .bool(true)])
        #expect(await cache.isListStale(key: "list:1") == false)
        clock.advance(by: 16 * 60)
        #expect(await cache.isListStale(key: "list:1") == true)

        let kept = ComicIdentity("s", "keep")
        let dropped = ComicIdentity("s", "drop")
        try await cache.putDetail(sourceId: "s", data: ["id": .string("keep"), "title": .string("Kept")])
        try await cache.putDetail(sourceId: "s", data: ["id": .string("drop"), "title": .string("Dropped")])
        await cache.updateRetention([kept.key])
        try await cache.flush()

        let reloaded = ComicCache(directory: dir, now: { clock.now() })
        #expect(await reloaded.getDetail(for: kept)?.summary.title == "Kept")
        #expect(await reloaded.getDetail(for: dropped) == nil)
    }

    @Test("CoverCache evicts LRU unretained entries and tracks byte usage")
    func coverCacheLRU() async throws {
        let dir = try makeTempDirectory(prefix: "oho-cover-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = LockedDate(Date(timeIntervalSince1970: 1_700_000_000))

        let cache = CoverCache(directory: dir, maxBytes: 10, now: { clock.now() })
        await cache.updateRetention(["retained"])

        try await cache.put(key: "retained", data: Data(repeating: 1, count: 4))
        clock.advance(by: 1)
        try await cache.put(key: "old", data: Data(repeating: 2, count: 4))
        clock.advance(by: 1)
        try await cache.put(key: "new", data: Data(repeating: 3, count: 4))

        #expect(await cache.totalBytes() == 8)
        #expect(await cache.get(key: "retained") != nil)
        #expect(await cache.get(key: "old") == nil)
        #expect(await cache.get(key: "new") != nil)
        try await cache.flush()
    }

    @Test("DownloadFileStore, DownloadCoverStore, FavoriteImageStore, and ImportedComicFileStore work atomically")
    func fileStores() async throws {
        let dir = try makeTempDirectory(prefix: "oho-files")
        defer { try? FileManager.default.removeItem(at: dir) }

        let downloads = DownloadFileStore(rootDirectory: dir.appendingPathComponent("downloads"))
        let sample = Data("page-bytes".utf8)
        try await downloads.writePage(downloadId: "dl1", pageIndex: 0, data: sample)
        #expect(await downloads.hasPage(downloadId: "dl1", pageIndex: 0))
        #expect(await downloads.readPage(downloadId: "dl1", pageIndex: 0) == sample)
        await downloads.deleteDownload("dl1")
        #expect(!(await downloads.hasPage(downloadId: "dl1", pageIndex: 0)))

        let covers = DownloadCoverStore(rootDirectory: dir.appendingPathComponent("download_covers"))
        try await covers.writeCover(key: "c1", data: sample)
        #expect(await covers.readCover(key: "c1") == sample)
        await covers.deleteCover(key: "c1")
        #expect(!(await covers.hasCover(key: "c1")))

        let favImages = FavoriteImageStore(baseDirectory: dir)
        try await favImages.save(key: "keep", data: sample)
        try await favImages.save(key: "drop", data: sample)
        await favImages.prune(keeping: ["keep"])
        #expect(await favImages.load(key: "keep") == sample)
        #expect(await favImages.load(key: "drop") == nil)

        let imported = ImportedComicFileStore(baseDirectory: dir)
        let staging = try await imported.createStagingDirectory(token: "t1")
        try sample.write(to: staging.appendingPathComponent("0.page"))
        try await imported.publishStaging(from: staging, comicId: "local1")
        #expect(await imported.readPage(comicId: "local1", chapterId: nil, pageIndex: 0) == sample)
        await imported.deleteComic("local1")
        #expect(await imported.readPage(comicId: "local1", chapterId: nil, pageIndex: 0) == nil)
    }
}

@Suite("Tag Translation Service")
struct TagTranslationTests {
    private static let sampleJSON = """
        {
          "version": 7,
          "repo": "https://github.com/EhTagTranslation/Database",
          "head": { "sha": "0123456789abcdef0123456789abcdef01234567" },
          "data": [
            {
              "namespace": "rows",
              "frontMatters": { "name": "行" },
              "data": {
                "female": { "name": "女性", "intro": "女性标签" },
                "male": { "name": "男性", "intro": "男性标签" }
              }
            },
            {
              "namespace": "female",
              "frontMatters": { "name": "女性" },
              "data": {
                "glasses": { "name": "眼镜", "intro": "佩戴眼镜" },
                "long hair": { "name": "长发", "intro": "" }
              }
            },
            {
              "namespace": "male",
              "frontMatters": { "name": "男性" },
              "data": {
                "glasses": { "name": "眼镜", "intro": "佩戴眼镜" }
              }
            }
          ]
        }
        """

    @Test("TagDictionary parses v7 JSON, verifies SHA-256, and translates tags/groups")
    func dictionaryParseAndLookup() throws {
        let data = Data(Self.sampleJSON.utf8)
        let digest = try CryptoEncoding.decode(SHA256.hash(data), encoding: .hex)
        #expect(TagDictionary.verifySHA256(data, expectedHex: "sha256:\(digest)"))
        #expect(!TagDictionary.verifySHA256(data, expectedHex: String(repeating: "0", count: 64)))

        let dict = try TagDictionary.parse(data: data, expectedSHA256: digest)
        #expect(dict.headSHA == "0123456789abcdef0123456789abcdef01234567")
        #expect(dict.translate(namespace: "female", name: "glasses") == "眼镜")
        #expect(dict.translate(namespace: "tag", name: "glasses") == "眼镜")
        #expect(dict.translateGroup("female") == "女性")
        #expect(dict.record(namespace: "female", name: "glasses")?.intro == "佩戴眼镜")
    }

    @Test("TagSuggestionEngine supports namespace aliases, substring matching, and exclusion prefix")
    func suggestions() throws {
        let dict = try TagDictionary.parse(data: Data(Self.sampleJSON.utf8))
        let engine = TagSuggestionEngine(dictionary: dict)

        let byAlias = engine.suggest(input: "f:gla")
        #expect(byAlias.count == 1)
        #expect(byAlias[0].namespace == "female")
        #expect(byAlias[0].name == "glasses")
        #expect(!byAlias[0].excluded)

        let excluded = engine.suggest(input: "-f:long_")
        #expect(excluded.count == 1)
        #expect(excluded[0].name == "long hair")
        #expect(excluded[0].excluded)
        #expect(excluded[0].start == 0)
        #expect(excluded[0].end == 8)

        let byTranslation = engine.suggest(input: "长发")
        #expect(byTranslation.count == 1)
        #expect(byTranslation[0].name == "long hair")
    }
}
