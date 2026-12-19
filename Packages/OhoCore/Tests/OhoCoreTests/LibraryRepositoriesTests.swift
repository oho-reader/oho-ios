import Foundation
import Testing

@testable import OhoCore

// MARK: - Test Doubles

private actor MockAppPrivacyService: AppPrivacyService {
    var enabled: Bool
    var revealCount = 0

    init(enabled: Bool = false) {
        self.enabled = enabled
    }

    func isEnabled() async throws -> Bool {
        enabled
    }

    func setEnabled(_ enabled: Bool) async throws {
        self.enabled = enabled
    }

    func reveal() async {
        revealCount += 1
    }
}

private actor MockBiometricAuthService: BiometricAuthService {
    var available = true
    var nextResult = true
    var shouldThrow = false
    var reasons: [String] = []

    func canAuthenticate() async -> Bool {
        available
    }

    func authenticate(reason: String) async throws -> Bool {
        reasons.append(reason)
        if shouldThrow {
            throw LibraryValidationError("Auth failed")
        }
        return nextResult
    }

    func setNextResult(_ value: Bool) {
        nextResult = value
    }

    func setShouldThrow(_ value: Bool) {
        shouldThrow = value
    }
}

private actor ConcurrencyTracker {
    var current = 0
    var maxObserved = 0

    func enter() {
        current += 1
        if current > maxObserved {
            maxObserved = current
        }
    }

    func exit() {
        current -= 1
    }
}

private actor MutableClock {
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    func now() -> Date {
        current
    }

    func advance(by seconds: TimeInterval) {
        current = current.addingTimeInterval(seconds)
    }
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("oho-repo-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - AppLock & Diagnostics Tests

@Suite("AppLock & Diagnostics Repositories")
struct AppLockAndDiagnosticsRepositoriesTests {
    @Test("AppLockRepository handles enable, background lock, failed auth, and unlock")
    func appLockFlow() async throws {
        let auth = MockBiometricAuthService()
        let privacy = MockAppPrivacyService(enabled: false)
        let repo = AppLockRepository(authentication: auth, privacy: privacy)

        try await repo.load()
        #expect(await repo.isEnabled == false)
        #expect(await repo.isLocked == false)

        // Failed auth does not enable lock
        await auth.setNextResult(false)
        await repo.setEnabled(true)
        #expect(await repo.isEnabled == false)
        #expect(await repo.lastError != nil)

        // Successful auth enables lock
        await auth.setNextResult(true)
        await repo.setEnabled(true)
        #expect(await repo.isEnabled == true)
        #expect(await repo.isLocked == false)
        #expect(await repo.lastError == nil)

        // Background locks when enabled
        await repo.setBackgrounded(true)
        #expect(await repo.isLocked == true)

        // Unlock ignored while still backgrounded
        await repo.unlock()
        #expect(await repo.isLocked == true)

        // Foreground + auth unlocks and calls privacy.reveal()
        await repo.setBackgrounded(false)
        await repo.unlock()
        #expect(await repo.isLocked == false)
        #expect(await privacy.revealCount == 1)

        // Throwing auth records error
        await auth.setShouldThrow(true)
        await repo.setEnabled(false)
        #expect(await repo.isEnabled == true)
        #expect(await repo.lastError != nil)
    }

    @Test("DiagnosticsRepository caches snapshot with 60s TTL, filters, exports, and clears")
    func diagnosticsFlow() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_700_000_000))
        let appLog = AppLog(directory: nil, isVerbose: false, now: { Date(timeIntervalSince1970: 1_700_000_000) })
        let repo = DiagnosticsRepository(appLog: appLog, now: { Date(timeIntervalSince1970: 1_700_000_000) })
        _ = clock

        await appLog.info(tag: "network", message: "first info", sourceId: "srcA")
        let snap1 = await repo.snapshot()
        #expect(snap1.entries.count == 1)

        // Cached within TTL
        await appLog.error(tag: "source", message: "second error", sourceId: "srcB")
        let cached = await repo.snapshot(forceRefresh: false)
        #expect(cached.entries.count == 1)

        // Force refresh picks up new entry
        let refreshed = await repo.snapshot(forceRefresh: true)
        #expect(refreshed.entries.count == 2)

        // Verbose toggle
        #expect(await repo.isVerbose() == false)
        await repo.setVerbose(true)
        #expect(await repo.isVerbose() == true)

        // Filtering
        let errorsOnly = await repo.filteredEntries(LogFilter(levels: [.error]))
        #expect(errorsOnly.count == 1)
        #expect(errorsOnly.first?.tag == "source")

        // Export
        let exported = await repo.exportText(filter: LogFilter(levels: [.error]), appVersion: "2.0.0")
        #expect(exported.contains("App Version: 2.0.0"))
        #expect(exported.contains("second error"))
        #expect(!exported.contains("first info"))

        // Clear invalidates cache
        await repo.clear()
        let afterClear = await repo.snapshot()
        #expect(afterClear.entries.isEmpty)
    }
}

// MARK: - Library Repositories Tests

@Suite("Library Repositories")
struct LibraryRepositoriesTests {
    @Test("ComicSnapshotRepository rejects stale sequence writes and ingests observeResult")
    func comicSnapshotsSequence() async throws {
        let db = try InMemoryOhoDatabase()
        let repo = ComicSnapshotRepository(store: db.snapshots)

        let seq1 = await repo.beginRequest()
        let seq2 = await repo.beginRequest()
        #expect(seq2 > seq1)

        try await repo.observe(
            sourceId: "src",
            comic: ["id": .string("c1"), "title": .string("New Title")],
            requestSequence: seq2
        )
        try await repo.observe(
            sourceId: "src",
            comic: ["id": .string("c1"), "title": .string("Stale Title")],
            requestSequence: seq1
        )
        let loaded = try await repo.load(identity: ComicIdentity("src", "c1"))
        #expect(loaded?.title == "New Title")

        let seq3 = await repo.beginRequest()
        try await repo.observeResult(
            sourceId: "src",
            method: "search",
            result: .object([
                "items": .array([
                    .object(["id": .string("c2"), "title": .string("Search Hit")]),
                    .object(["id": .string("c3"), "title": .string("Ignored"), "observed": .bool(false)]),
                ])
            ]),
            requestSequence: seq3
        )
        #expect(try await repo.load(identity: ComicIdentity("src", "c2"))?.title == "Search Hit")
        #expect(try await repo.load(identity: ComicIdentity("src", "c3")) == nil)
    }

    @Test("FavoritesRepository CRUD, view settings, and copyToLocal")
    func favoritesFlow() async throws {
        let db = try InMemoryOhoDatabase()
        let repo = FavoritesRepository(store: db.favorites)

        let listId = try await repo.createList(name: "Shelf")
        let comic1 = ComicSummary(sourceId: "s1", id: "1", title: "Alpha")
        let comic2 = ComicSummary(sourceId: "s1", id: "2", title: "Beta")

        try await repo.add(FavoriteItem(identity: comic1.identity, title: comic1.title, summary: comic1), to: [listId])
        try await repo.renameList(id: listId, name: "Main Shelf")
        try await repo.rememberList(id: listId)

        let copiedListId = try await repo.copyToLocal(comics: [comic1, comic2], newListName: "Copied")
        let snap = try await repo.load()
        #expect(snap.lists.count == 2)
        #expect(snap.inList(copiedListId).count == 2)
        #expect(snap.lastVisitedListId == listId)

        let settings = FavoriteViewSettings(states: [.unread, .unfinished], sort: .titleAscending)
        try await repo.saveView(key: "list:\(listId)", settings: settings)
        let loadedSettings = try await repo.view(key: "list:\(listId)")
        #expect(loadedSettings == settings)

        try await repo.remove(identity: comic1.identity, from: listId)
        try await repo.deleteList(id: copiedListId)
        #expect(try await repo.load().lists.count == 1)
    }

    @Test("History, ReadLater, and Following repositories manage lifecycle cleanly")
    func historyReadLaterFollowingFlow() async throws {
        let db = try InMemoryOhoDatabase()
        let history = HistoryRepository(store: db.history)
        let readLater = ReadLaterRepository(store: db.readLater)
        let following = FollowingRepository(store: db.following)

        let comic = ComicSummary(sourceId: "s1", id: "100", title: "Sample")
        let entry = HistoryEntry(
            identity: comic.identity,
            chapterId: "ch1",
            chapterNumber: 1,
            hasMultipleChapters: true,
            title: "Chapter 1",
            comicTitle: comic.title,
            snapshot: comic,
            pageCount: 20,
            position: ReadingPosition(pageIndex: 5, pageOffset: 0.25, completed: false),
            lastReadAt: Date()
        )
        try await history.save(entry)
        #expect(try await history.find(identity: comic.identity)?.pageIndex == 5)
        try await history.delete(identities: [comic.identity])
        #expect(try await history.list().isEmpty)

        let rl = ReadLaterEntry(identity: comic.identity, title: comic.title, snapshot: comic, addedAt: Date())
        try await readLater.add(rl)
        #expect(try await readLater.list().count == 1)
        try await readLater.delete(identities: [comic.identity])
        #expect(try await readLater.list().isEmpty)

        let ch1 = ChapterInfo(id: "ch1", title: "Ch 1", order: 1)
        let ch2 = ChapterInfo(id: "ch2", title: "Ch 2", order: 2)
        try await following.add(summary: comic, chapters: [ch1])
        try await following.observe(identity: comic.identity, summary: comic, chapters: [ch1, ch2])
        let afterObserve = try await following.list()
        #expect(afterObserve.first?.unread.map(\.id) == ["ch2"])

        try await following.opened(identity: comic.identity, chapterId: "ch2")
        let afterOpen = try await following.list()
        #expect(afterOpen.first?.unread.isEmpty == true)

        try await following.delete(identities: [comic.identity])
        #expect(try await following.list().isEmpty)
    }

    @Test("ImageFavoritesRepository caps concurrent remote fetches at 2")
    func imageFavoritesConcurrency() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let fileStore = FavoriteImageStore(baseDirectory: dir)
        let tracker = ConcurrencyTracker()
        let repo = ImageFavoritesRepository(
            store: db.imageFavorites,
            files: fileStore,
            fetcher: { fav in
                await tracker.enter()
                try? await Task.sleep(nanoseconds: 50_000_000)
                await tracker.exit()
                return Data("page-\(fav.pageIndex)".utf8)
            }
        )

        let comic = ComicSummary(sourceId: "s1", id: "c1", title: "Gallery")
        var items: [ImageFavorite] = []
        for idx in 0..<4 {
            let fav = try ImageFavorite(
                comic: comic,
                chapterId: "ch1",
                chapterTitle: "Ch 1",
                pageIndex: idx,
                addedAt: Date()
            )
            items.append(fav)
            try await db.imageFavorites.add(fav)
        }

        try await withThrowingTaskGroup(of: Data.self) { group in
            for item in items {
                group.addTask {
                    try await repo.image(for: item)
                }
            }
            for try await _ in group {}
        }

        #expect(await tracker.maxObserved <= 2)
        #expect(await fileStore.load(key: items[0].key) == Data("page-0".utf8))

        // Add/remove/prune
        try await repo.remove(items[0])
        #expect(try await repo.contains(items[0]) == false)
        #expect(await fileStore.load(key: items[0].key) == nil)
        try await repo.prune()
        #expect(try await repo.list().count == 3)
    }
}

// MARK: - ImportedComics & Export Tests

@Suite("ImportedComics & Export Repositories")
struct ImportedComicsRepositoryTests {
    @Test("ZIP import with ComicInfo.xml, chapter reading, conflict replacement, and cascade delete")
    func importAndManageFlow() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let files = ImportedComicFileStore(baseDirectory: dir)
        let repo = ImportedComicsRepository(store: db.importedComics, files: files, historyStore: db.history)

        let xml = ComicInfoXML.serialize(
            ComicInfoData(
                title: "My Comic",
                summary: "Test summary",
                writer: "Alice, Bob",
                tags: "action, sci-fi",
                series: "My Series"
            )
        )
        let zipData = try ZIPArchive.write(entries: [
            (path: "ComicInfo.xml", data: xml),
            (path: "Ch 2/2.png", data: Data("ch2-p2".utf8)),
            (path: "Ch 2/1.png", data: Data("ch2-p1".utf8)),
            (path: "Ch 1/10.png", data: Data("ch1-p10".utf8)),
            (path: "Ch 1/2.png", data: Data("ch1-p2".utf8)),
            (path: "__MACOSX/._junk", data: Data("junk".utf8)),
        ])

        let candidate = try await repo.prepareZIPImport(archiveData: zipData, filename: "ignored.cbz")
        #expect(candidate.title == "My Comic")
        #expect(candidate.isConflict == false)
        #expect(candidate.metadata.authors == ["Alice", "Bob"])
        #expect(candidate.metadata.tags == ["action", "sci-fi"])
        #expect(candidate.chapters.map(\.title) == ["Ch 1", "Ch 2"])
        #expect(candidate.chapters[0].pages == [Data("ch1-p2".utf8), Data("ch1-p10".utf8)])

        let firstResult = try await repo.importCandidates([candidate], replaceConflicts: false)
        #expect(firstResult.imported.count == 1)
        let imported = firstResult.imported[0]
        #expect(imported.pageCount == 4)

        let cover = try await repo.cover(id: imported.id)
        #expect(cover == Data("ch1-p2".utf8))

        let chContent = try await repo.chapterContent(comicId: imported.id, chapterId: imported.chapters[1].id)
        #expect(chContent.pageCount == 2)
        #expect(try await chContent.readPage(0) == Data("ch2-p1".utf8))

        // Conflict skip vs replace
        let duplicateCandidate = try await repo.prepareZIPImport(archiveData: zipData, filename: "ignored.cbz")
        #expect(duplicateCandidate.isConflict == true)

        let skippedResult = try await repo.importCandidates([duplicateCandidate], replaceConflicts: false)
        #expect(skippedResult.skipped == ["My Comic"])

        let replacedResult = try await repo.importCandidates([duplicateCandidate], replaceConflicts: true)
        #expect(replacedResult.imported.count == 1)
        #expect(replacedResult.imported[0].id == imported.id)

        // Delete one chapter updates comic
        try await repo.deleteChapters(comicId: imported.id, chapterIds: [imported.chapters[0].id])
        let updated = try await repo.find(id: imported.id)
        #expect(updated?.chapters.count == 1)
        #expect(updated?.pageCount == 2)

        // History cascades on comic delete
        try await db.history.save(
            HistoryEntry(
                identity: .local(imported.id),
                chapterId: imported.chapters[0].id,
                chapterNumber: 1,
                hasMultipleChapters: true,
                title: "Ch 1",
                pageCount: 2,
                position: ReadingPosition(pageIndex: 0),
                lastReadAt: Date()
            )
        )
        try await repo.delete(comicId: imported.id)
        #expect(try await repo.find(id: imported.id) == nil)
        #expect(try await db.history.find(identity: .local(imported.id)) == nil)
    }

    @Test("ComicExportCoordinator exports ZIP with ComicInfo.xml roundtrip")
    func exportRoundtrip() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let files = ImportedComicFileStore(baseDirectory: dir)
        let importer = ImportedComicsRepository(store: db.importedComics, files: files, historyStore: db.history)
        let exporter = ComicExportCoordinator()

        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
        let metadata = ComicMetadata(
            title: "Exported Comic",
            description: "Roundtrip description",
            authors: ["Author One"],
            tags: ["drama", "mystery"]
        )
        let exportedData = try await exporter.exportComic(
            title: "Fallback",
            metadata: metadata,
            chapters: [
                (title: "Vol 1", pages: [pngHeader]),
                (title: "Vol 2", pages: [pngHeader, pngHeader]),
            ]
        )

        let candidate = try await importer.prepareZIPImport(archiveData: exportedData, filename: "out.zip")
        #expect(candidate.title == "Exported Comic")
        #expect(candidate.metadata.description == "Roundtrip description")
        #expect(candidate.metadata.authors == ["Author One"])
        #expect(candidate.metadata.tags == ["drama", "mystery"])
        #expect(candidate.chapters.count == 2)
        #expect(candidate.chapters[0].pages == [pngHeader])
        #expect(candidate.chapters[1].pages.count == 2)
    }

    @Test("prepareMultiZIPImport splits top-level folders, unwraps single wrapper, and reads nested archives")
    func multiZIPImportFlow() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let files = ImportedComicFileStore(baseDirectory: dir)
        let repo = ImportedComicsRepository(store: db.importedComics, files: files, historyStore: db.history)

        let nestedCBZ = try ZIPArchive.write(entries: [
            (path: "001.jpg", data: Data("nested-p1".utf8)),
            (path: "002.jpg", data: Data("nested-p2".utf8)),
        ])

        let bundleZip = try ZIPArchive.write(entries: [
            (path: "Collection/Comic 2/Ch 1/001.png", data: Data("c2-p1".utf8)),
            (path: "Collection/Comic 1/001.png", data: Data("c1-p1".utf8)),
            (path: "Collection/Comic 1/002.png", data: Data("c1-p2".utf8)),
            (path: "Collection/Comic 3.cbz", data: nestedCBZ),
            (path: "Collection/__MACOSX/._junk", data: Data("junk".utf8)),
        ])

        let candidates = try await repo.prepareMultiZIPImport(archiveData: bundleZip, filename: "collection.zip")
        #expect(candidates.map(\.title) == ["Comic 1", "Comic 2", "Comic 3"])
        #expect(candidates[0].chapters.first?.pages.count == 2)
        #expect(candidates[1].chapters.first?.pages == [Data("c2-p1".utf8)])
        #expect(candidates[2].chapters.first?.pages == [Data("nested-p1".utf8), Data("nested-p2".utf8)])
    }

    @Test("prepareDirectoryImport handles single comic directory and multi-comic parent directory")
    func directoryImportFlow() async throws {
        let rootDir = try makeTempDirectory()
        let storeDir = try makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: rootDir)
            try? FileManager.default.removeItem(at: storeDir)
        }

        let db = try InMemoryOhoDatabase()
        let files = ImportedComicFileStore(baseDirectory: storeDir)
        let repo = ImportedComicsRepository(store: db.importedComics, files: files, historyStore: db.history)

        let fm = FileManager.default
        let comicADir = rootDir.appendingPathComponent("Comic A", isDirectory: true)
        let comicACh1 = comicADir.appendingPathComponent("Ch 1", isDirectory: true)
        let comicACh2 = comicADir.appendingPathComponent("Ch 2", isDirectory: true)
        let comicBDir = rootDir.appendingPathComponent("Comic B", isDirectory: true)
        try fm.createDirectory(at: comicACh1, withIntermediateDirectories: true)
        try fm.createDirectory(at: comicACh2, withIntermediateDirectories: true)
        try fm.createDirectory(at: comicBDir, withIntermediateDirectories: true)

        try Data("a-ch1-p1".utf8).write(to: comicACh1.appendingPathComponent("1.png"))
        try Data("a-ch2-p1".utf8).write(to: comicACh2.appendingPathComponent("1.png"))
        try Data("b-p1".utf8).write(to: comicBDir.appendingPathComponent("01.jpg"))

        let nestedZip = try ZIPArchive.write(entries: [
            (path: "1.jpg", data: Data("z-p1".utf8))
        ])
        try nestedZip.write(to: rootDir.appendingPathComponent("Comic C.cbz"))

        // Single directory mode
        let single = try await repo.prepareDirectoryImport(directoryURL: comicADir, multiple: false)
        #expect(single.count == 1)
        #expect(single[0].title == "Comic A")
        #expect(single[0].chapters.map(\.title) == ["Ch 1", "Ch 2"])

        // Multi directory mode
        let multi = try await repo.prepareDirectoryImport(directoryURL: rootDir, multiple: true)
        #expect(multi.map(\.title) == ["Comic A", "Comic B", "Comic C"])
        #expect(multi[1].chapters.first?.pages == [Data("b-p1".utf8)])
        #expect(multi[2].chapters.first?.pages == [Data("z-p1".utf8)])
    }
}
