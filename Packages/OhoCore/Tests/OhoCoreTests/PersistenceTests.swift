import Foundation
import Testing

@testable import OhoCore

@Suite("Persistence")
struct PersistenceTests {
    @Test("OhoSQLiteSchema matches v20 with 18 tables and 6 indexes")
    func schemaCompleteness() {
        #expect(OhoSQLiteSchema.schemaVersion == 20)
        #expect(OhoSQLiteSchema.tableNames.count == 18)
        #expect(OhoSQLiteSchema.createTableStatements.count == 18)
        #expect(OhoSQLiteSchema.indexNames.count == 6)
        #expect(OhoSQLiteSchema.createIndexStatements.count == 6)

        for table in OhoSQLiteSchema.tableNames {
            let found = OhoSQLiteSchema.createTableStatements.contains {
                $0.contains("CREATE TABLE IF NOT EXISTS \(table) ")
            }
            #expect(found, "Missing CREATE TABLE statement for \(table)")
        }

        for index in OhoSQLiteSchema.indexNames {
            let found = OhoSQLiteSchema.createIndexStatements.contains {
                $0.contains("CREATE INDEX IF NOT EXISTS \(index)")
            }
            #expect(found, "Missing CREATE INDEX statement for \(index)")
        }
    }

    @Test("Favorites CRUD, orphan cleanup, custom order, and view settings")
    func favoritesWorkflow() async throws {
        let db = try InMemoryOhoDatabase()
        let favs = db.favorites

        let listA = try await favs.createList(name: "A")
        let listB = try await favs.createList(name: "B")
        try await favs.renameList(id: listB, name: "B-Renamed")
        try await favs.rememberList(id: listA)

        let c1 = ComicSummary(sourceId: "src1", id: "1", title: "One")
        let c2 = ComicSummary(sourceId: "src1", id: "2", title: "Two")
        let item1 = FavoriteItem(identity: c1.identity, title: c1.title, summary: c1)
        let item2 = FavoriteItem(identity: c2.identity, title: c2.title, summary: c2)

        try await favs.addComic(item1, to: [listA, listB])
        try await favs.addComic(item2, to: [listA])

        let initialSnapshot = try await favs.loadSnapshot()
        #expect(initialSnapshot.customOrdered(inList: listA).map(\.identity.key) == [c1.identity.key, c2.identity.key])

        try await favs.reorderComics(listId: listA, keys: [c2.identity.key, c1.identity.key])
        var snapshot = try await favs.loadSnapshot()
        #expect(snapshot.lists.map(\.name) == ["A", "B-Renamed"])
        #expect(snapshot.lastVisitedListId == listA)
        #expect(snapshot.customOrders[listA] == [c2.identity.key, c1.identity.key])
        #expect(snapshot.customOrdered(inList: listA).map(\.identity.key) == [c2.identity.key, c1.identity.key])

        try await favs.reorderLists(ids: [listB, listA])
        snapshot = try await favs.loadSnapshot()
        #expect(snapshot.lists.map(\.id) == [listB, listA])

        // Deleting listA removes orphan c2, keeps c1 (still in listB), clears lastVisitedListId.
        try await favs.deleteList(id: listA)
        snapshot = try await favs.loadSnapshot()
        #expect(snapshot.lists.map(\.id) == [listB])
        #expect(snapshot.lastVisitedListId == nil)
        #expect(snapshot.contains(c1.identity))
        #expect(!snapshot.contains(c2.identity))

        // Removing c1 from listB leaves no memberships -> orphan cleanup removes c1.
        try await favs.removeComic(identity: c1.identity, from: listB)
        snapshot = try await favs.loadSnapshot()
        #expect(snapshot.comics.isEmpty)

        // View settings round-trip.
        let viewSettings = FavoriteViewSettings(states: [.completed], sort: .titleAscending)
        try await favs.saveView(key: "local/all", settings: viewSettings)
        let loaded = try await favs.loadView(key: "local/all")
        #expect(loaded == viewSettings)
    }

    @Test("History save/find/delete, snapshot hydration, and reactive watch()")
    func historyAndWatch() async throws {
        let db = try InMemoryOhoDatabase()
        let history = db.history
        let snapshots = db.snapshots

        let stream = history.watch()
        var iterator = stream.makeAsyncIterator()
        let initial = await iterator.next()
        #expect(initial == [])

        let comic = ComicSummary(sourceId: "s1", id: "c1", title: "Original Title")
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
            lastReadAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try await history.save(entry)
        let afterSave = await iterator.next()
        #expect(afterSave?.count == 1)
        #expect(afterSave?.first?.comicTitle == "Original Title")

        let updatedSummary = ComicSummary(
            sourceId: "s1", id: "c1", title: "Updated Title", coverUrl: "https://ex/c.jpg")
        try await snapshots.saveSnapshot(updatedSummary)
        let afterSnapshot = await iterator.next()
        #expect(afterSnapshot?.first?.comicTitle == "Updated Title")
        #expect(afterSnapshot?.first?.coverUrl == "https://ex/c.jpg")

        let found = try await history.find(identity: comic.identity)
        #expect(found?.pageIndex == 5)
        #expect(found?.comicTitle == "Updated Title")

        try await history.delete(identities: [comic.identity])
        let afterDelete = await iterator.next()
        #expect(afterDelete == [])
        #expect(try await history.find(identity: comic.identity) == nil)
    }

    @Test("Imported comic delete cascades to local reading history")
    func importedComicCascadeDelete() async throws {
        let db = try InMemoryOhoDatabase()
        let imported = ImportedComic(
            id: "local-1",
            title: "Local Book",
            pageCount: 10,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            chapters: [ImportedChapterInfo(id: "c1", title: "Ch1", pageCount: 10)]
        )
        try await db.importedComics.save(imported)

        let localHistory = HistoryEntry(
            identity: .local("local-1"),
            chapterId: "c1",
            chapterNumber: 1,
            hasMultipleChapters: false,
            title: "Ch1",
            pageCount: 10,
            position: ReadingPosition(pageIndex: 2),
            lastReadAt: Date(timeIntervalSince1970: 1_700_000_001)
        )
        let remoteHistory = HistoryEntry(
            identity: ComicIdentity("remote", "local-1"),
            chapterId: "c1",
            chapterNumber: 1,
            hasMultipleChapters: false,
            title: "Ch1",
            pageCount: 10,
            position: ReadingPosition(pageIndex: 3),
            lastReadAt: Date(timeIntervalSince1970: 1_700_000_002)
        )
        try await db.history.save(localHistory)
        try await db.history.save(remoteHistory)

        try await db.importedComics.delete(id: "local-1")

        #expect(try await db.importedComics.find(id: "local-1") == nil)
        #expect(try await db.history.find(identity: .local("local-1")) == nil)
        #expect(try await db.history.find(identity: ComicIdentity("remote", "local-1")) != nil)
    }

    @Test("Source removal cascades to settings and state")
    func sourceRemovalCascade() async throws {
        let db = try InMemoryOhoDatabase()
        let sources = db.sources

        let srcA = StoredSourceRecord(
            id: "alpha", manifestJson: "{}", scriptName: "alpha.js", enabled: true, sortOrder: 0)
        let srcB = StoredSourceRecord(
            id: "beta", manifestJson: "{}", scriptName: "beta.js", enabled: true, sortOrder: 1)
        try await sources.upsertSource(srcA)
        try await sources.upsertSource(srcB)
        try await sources.saveSetting(sourceId: "alpha", key: "domain", value: .string("example.com"), secret: false)
        try await sources.saveSetting(sourceId: "alpha", key: "token", value: .string("s3cr3t"), secret: true)
        try await sources.saveState(sourceId: "alpha", key: "cursor", value: .string("abc"))
        try await sources.saveState(sourceId: "beta", key: "cursor", value: .string("xyz"))

        let alphaSettings = try await sources.loadSettings(sourceId: "alpha")
        #expect(alphaSettings.count == 2)
        #expect(alphaSettings.first(where: { $0.key == "token" })?.valueJson == nil)
        #expect(alphaSettings.first(where: { $0.key == "token" })?.secret == true)

        try await sources.removeSource(id: "alpha")

        let remaining = try await sources.listSources()
        #expect(remaining.map(\.id) == ["beta"])
        #expect(try await sources.loadSettings(sourceId: "alpha").isEmpty)
        #expect(try await sources.loadState(sourceId: "alpha").isEmpty)
        #expect(try await sources.loadState(sourceId: "beta")["cursor"] == .string("xyz"))
    }

    @Test("Download task transitions atomically to downloaded chapter on publish")
    func downloadPublishAtomic() async throws {
        let db = try InMemoryOhoDatabase()
        let downloads = db.downloads

        let comic = ComicSummary(sourceId: "s1", id: "c1", title: "Book")
        let chapter = ChapterInfo(id: "ch1", title: "Chapter 1", order: 1)
        let info = ChapterDownloadInfo(
            id: "0123456789abcdef0123456789abcdef", comic: comic, chapter: chapter, pageCount: 12)
        let task = DownloadTask(content: info, state: .downloading, completed: 12)

        try await downloads.upsertTask(task)
        #expect(try await downloads.listTasks().count == 1)
        #expect(try await downloads.listDownloaded().isEmpty)

        try await downloads.publishDownload(taskId: task.id, info: info)
        #expect(try await downloads.listTasks().isEmpty)
        #expect(try await downloads.listDownloaded() == [info])

        try await downloads.deleteDownloaded(ids: [info.id])
        #expect(try await downloads.listDownloaded().isEmpty)
    }

    @Test("Backup export and merge/overwrite restore")
    func backupExportAndRestore() async throws {
        let db1 = try InMemoryOhoDatabase()
        let listId = try await db1.favorites.createList(name: "Saved")
        let comic1 = ComicSummary(sourceId: "s1", id: "1", title: "First")
        try await db1.favorites.addComic(
            FavoriteItem(identity: comic1.identity, title: comic1.title, summary: comic1), to: [listId])
        try await db1.history.save(
            HistoryEntry(
                identity: comic1.identity,
                chapterId: "ch1",
                chapterNumber: 1,
                hasMultipleChapters: false,
                title: "Ch1",
                pageCount: 10,
                position: ReadingPosition(pageIndex: 4),
                lastReadAt: Date(timeIntervalSince1970: 1_700_000_100)
            )
        )
        let payload = try await db1.backup.exportAll()

        // Merge into db2 that already has an older history record and another list.
        let db2 = try InMemoryOhoDatabase()
        let existingList = try await db2.favorites.createList(name: "Existing")
        let comic2 = ComicSummary(sourceId: "s1", id: "2", title: "Second")
        try await db2.favorites.addComic(
            FavoriteItem(identity: comic2.identity, title: comic2.title, summary: comic2), to: [existingList])
        try await db2.history.save(
            HistoryEntry(
                identity: comic1.identity,
                chapterId: "ch1",
                chapterNumber: 1,
                hasMultipleChapters: false,
                title: "Ch1",
                pageCount: 10,
                position: ReadingPosition(pageIndex: 1),
                lastReadAt: Date(timeIntervalSince1970: 1_700_000_050)
            )
        )

        try await db2.backup.restoreAll(payload, mode: .merge)
        let mergedFavs = try await db2.favorites.loadSnapshot()
        #expect(Set(mergedFavs.lists.map(\.name)) == ["Existing", "Saved"])
        #expect(mergedFavs.contains(comic1.identity))
        #expect(mergedFavs.contains(comic2.identity))
        #expect(try await db2.history.find(identity: comic1.identity)?.pageIndex == 4)

        // Overwrite replaces all existing data.
        try await db2.backup.restoreAll(payload, mode: .overwrite)
        let overwrittenFavs = try await db2.favorites.loadSnapshot()
        #expect(overwrittenFavs.lists.map(\.name) == ["Saved"])
        #expect(overwrittenFavs.contains(comic1.identity))
        #expect(!overwrittenFavs.contains(comic2.identity))
    }
}
