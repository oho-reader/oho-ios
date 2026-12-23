import Foundation
import Testing

@testable import OhoCore

private func makeTempDir(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Management and Library ViewModels")
struct ManagementViewModelsTests {
    @Test("HomeViewModel orders and toggles card visibility")
    func homeCardOrderingAndVisibility() async throws {
        let dir = try makeTempDir("oho-vm-home")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let homePrefs = HomePreferences(store: prefs)
        let downloadPrefs = DownloadPreferences(store: prefs)

        let vm = HomeViewModel(
            homePreferences: homePrefs,
            historyRepository: HistoryRepository(store: db.history),
            readLaterRepository: ReadLaterRepository(store: db.readLater),
            importedComicsRepository: ImportedComicsRepository(
                store: db.importedComics,
                files: ImportedComicFileStore(baseDirectory: dir.appendingPathComponent("imported")),
                historyStore: db.history
            ),
            downloadRepository: DownloadRepository(
                store: db.downloads,
                fileStore: DownloadFileStore(rootDirectory: dir.appendingPathComponent("dl")),
                coverStore: DownloadCoverStore(rootDirectory: dir.appendingPathComponent("dl-cover")),
                preferences: downloadPrefs
            ),
            imageFavoritesRepository: ImageFavoritesRepository(
                store: db.imageFavorites,
                files: FavoriteImageStore(baseDirectory: dir.appendingPathComponent("fav-img"))
            ),
            followingRepository: FollowingRepository(store: db.following)
        )

        await vm.load()
        let initialCards = await vm.visibleCards.map(\.card)
        #expect(initialCards == HomeCard.allCases)

        try await vm.setCardVisible(.readLater, false)
        let afterHide = await vm.visibleCards.map(\.card)
        #expect(!afterHide.contains(.readLater))

        try await vm.reorderCards(from: 0, to: 2)
        let afterReorder = await vm.visibleCards.map(\.card)
        #expect(afterReorder.first != .history)

        try await vm.setCardThumbnails(.history, false)
        let historyEntry = await vm.visibleCards.first { $0.card == .history }
        #expect(historyEntry?.showsThumbnails == false)
    }

    @Test("FavoritesViewModel filters read state, sorts, searches, manages lists, and multi-selects")
    func favoritesWorkflow() async throws {
        let db = try InMemoryOhoDatabase()
        let favoritesRepo = FavoritesRepository(store: db.favorites)
        let historyRepo = HistoryRepository(store: db.history)
        let vm = FavoritesViewModel(favoritesRepository: favoritesRepo, historyRepository: historyRepo)

        let listId = try await vm.createList(name: "Manga")
        try await vm.selectList(listId)

        let comicA = ComicSummary(
            sourceId: "src",
            id: "a",
            title: "Zebra Story",
            fields: ["authors": ComicField(state: "value", items: [ComicDisplayItem(text: "Alice")])]
        )
        let comicB = ComicSummary(
            sourceId: "src",
            id: "b",
            title: "Alpha Quest",
            fields: ["authors": ComicField(state: "value", items: [ComicDisplayItem(text: "Bob")])]
        )
        let comicC = ComicSummary(
            sourceId: "src",
            id: "c",
            title: "Middle Tale",
            fields: ["authors": ComicField(state: "value", items: [ComicDisplayItem(text: "Charlie")])]
        )

        try await vm.copyToLocal(comics: [comicA, comicB, comicC], targetListId: listId)

        try await historyRepo.save(
            HistoryEntry(
                identity: comicA.identity,
                chapterId: "ch1",
                chapterNumber: 1,
                hasMultipleChapters: false,
                title: "Ch 1",
                pageCount: 10,
                position: ReadingPosition(pageIndex: 9, completed: true),
                lastReadAt: Date()
            )
        )
        try await historyRepo.save(
            HistoryEntry(
                identity: comicB.identity,
                chapterId: "ch1",
                chapterNumber: 1,
                hasMultipleChapters: false,
                title: "Ch 1",
                pageCount: 10,
                position: ReadingPosition(pageIndex: 2, completed: false),
                lastReadAt: Date()
            )
        )
        await vm.load()

        try await vm.setSort(.titleAscending)
        let sortedTitles = await vm.displayedComics.map(\.title)
        #expect(sortedTitles == ["Alpha Quest", "Middle Tale", "Zebra Story"])

        try await vm.setViewSettings(FavoriteViewSettings(states: [.completed], sort: .titleAscending))
        let completedOnly = await vm.displayedComics.map(\.comicId)
        #expect(completedOnly == ["a"])

        try await vm.setViewSettings(FavoriteViewSettings(states: Set(FavoriteReadState.allCases), sort: .author))
        await vm.setSearchQuery("bob")
        let searched = await vm.displayedComics.map(\.comicId)
        #expect(searched == ["b"])

        await vm.setSearchQuery("")
        await vm.selectAllDisplayed()
        let selectedCount = await vm.selection.count
        #expect(selectedCount == 3)
        await vm.toggleSelection(comicA.identity.key)
        let afterToggleCount = await vm.selection.count
        #expect(afterToggleCount == 2)

        try await vm.renameList(id: listId, name: "Favorites 2")
        let renamed = await vm.snapshot.lists.first { $0.id == listId }?.name
        #expect(renamed == "Favorites 2")

        let secondListId = try await vm.createList(name: "Archive")
        try await vm.reorderLists(ids: [secondListId, listId])
        let orderedIds = await vm.snapshot.lists.map(\.id)
        #expect(orderedIds == [secondListId, listId])

        try await vm.deleteList(id: secondListId)
        let remainingLists = await vm.snapshot.lists.map(\.id)
        #expect(remainingLists == [listId])
    }

    @Test("FollowingViewModel splits updated vs other entries")
    func followingSplitsEntries() async throws {
        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let repo = FollowingRepository(store: db.following)
        let vm = FollowingViewModel(
            followingRepository: repo,
            followingPreferences: FollowingPreferences(store: prefs)
        )

        let updatedComic = ComicSummary(sourceId: "src", id: "1", title: "Updated Comic")
        let quietComic = ComicSummary(sourceId: "src", id: "2", title: "Quiet Comic")

        let ch1 = ChapterInfo(id: "c1", title: "Ch 1", order: 1)
        let ch2 = ChapterInfo(id: "c2", title: "Ch 2", order: 2)

        try await repo.add(summary: updatedComic, chapters: [ch1])
        try await repo.observe(identity: updatedComic.identity, summary: updatedComic, chapters: [ch1, ch2])
        try await repo.add(summary: quietComic, chapters: [ch1])

        await vm.load()
        let updatedIds = await vm.state.updatedEntries.map(\.comic.id)
        let otherIds = await vm.state.otherEntries.map(\.comic.id)
        #expect(updatedIds == ["1"])
        #expect(otherIds == ["2"])

        try await vm.setAutoCheck(true)
        #expect(await vm.state.autoCheck == true)

        try await vm.markOpened(identity: updatedComic.identity, chapterId: "c2")
        #expect(await vm.state.updatedEntries.isEmpty)
        #expect(await vm.state.otherEntries.count == 2)
    }

    @Test("ImageFavoritesViewModel filters by source/comic and toggles masonry layout")
    func imageFavoritesFilterAndLayout() async throws {
        let dir = try makeTempDir("oho-vm-imgfav")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let repo = ImageFavoritesRepository(
            store: db.imageFavorites,
            files: FavoriteImageStore(baseDirectory: dir)
        )
        let vm = ImageFavoritesViewModel(
            imageFavoritesRepository: repo,
            preferences: ImageFavoritesPreferences(store: prefs)
        )

        let comic1 = ComicSummary(sourceId: "s1", id: "c1", title: "One")
        let comic2 = ComicSummary(sourceId: "s2", id: "c2", title: "Two")
        let fav1 = try ImageFavorite(
            comic: comic1, chapterId: "ch1", chapterTitle: "Ch1", pageIndex: 0, addedAt: Date())
        let fav2 = try ImageFavorite(
            comic: comic2, chapterId: "ch1", chapterTitle: "Ch1", pageIndex: 1, addedAt: Date())

        try await repo.add(fav1, data: Data([1, 2, 3]))
        try await repo.add(fav2, data: Data([4, 5, 6]))

        await vm.load()
        #expect(await vm.state.filteredItems.count == 2)
        #expect(await vm.state.isMasonryLayout == false)

        await vm.setSourceFilter("s1")
        #expect(await vm.state.filteredItems.count == 1)
        #expect(await vm.state.filteredItems.first?.comic.id == "c1")

        await vm.setSourceFilter(nil)
        await vm.setComicFilter(comic2.identity.key)
        #expect(await vm.state.filteredItems.count == 1)
        #expect(await vm.state.filteredItems.first?.comic.id == "c2")

        try await vm.toggleLayout()
        #expect(await vm.state.isMasonryLayout == true)
    }

    @Test("HistoryViewModel and ReadLaterViewModel stream state and handle batch actions")
    func historyAndReadLaterWorkflows() async throws {
        let db = try InMemoryOhoDatabase()
        let historyRepo = HistoryRepository(store: db.history)
        let favoritesRepo = FavoritesRepository(store: db.favorites)
        let readLaterRepo = ReadLaterRepository(store: db.readLater)

        let comic = ComicSummary(sourceId: "s1", id: "c1", title: "Alpha")
        try await historyRepo.save(
            HistoryEntry(
                identity: comic.identity,
                chapterId: "ch1",
                chapterNumber: 1,
                hasMultipleChapters: true,
                title: "Ch 1",
                comicTitle: comic.title,
                coverUrl: nil,
                snapshot: comic,
                pageCount: 10,
                position: ReadingPosition(pageIndex: 3),
                lastReadAt: Date()
            )
        )

        let historyVM = HistoryViewModel(
            historyRepository: historyRepo,
            favoritesRepository: favoritesRepo
        )
        await historyVM.load()
        #expect(await historyVM.state.entries.count == 1)
        await historyVM.toggleSelection(comic.identity.key)
        try await historyVM.favoriteSelected()
        #expect(try await favoritesRepo.load().contains(comic.identity))
        try await historyVM.deleteSelected()
        #expect(await historyVM.state.entries.isEmpty)

        let readLaterVM = ReadLaterViewModel(readLaterRepository: readLaterRepo)
        try await readLaterVM.add(
            ReadLaterEntry(
                identity: comic.identity,
                title: comic.title,
                coverUrl: nil,
                snapshot: comic,
                addedAt: Date()
            )
        )
        #expect(await readLaterVM.state.entries.count == 1)
        await readLaterVM.toggleSelection(comic.identity.key)
        try await readLaterVM.removeSelected()
        #expect(await readLaterVM.state.entries.isEmpty)
    }

    @Test("LocalComicsViewModel combines downloaded and imported comics with search")
    func localComicsCombinesAndSearches() async throws {
        let dir = try makeTempDir("oho-vm-local")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let importedRepo = ImportedComicsRepository(
            store: db.importedComics,
            files: ImportedComicFileStore(baseDirectory: dir.appendingPathComponent("imported")),
            historyStore: db.history
        )
        let downloadRepo = DownloadRepository(
            store: db.downloads,
            fileStore: DownloadFileStore(rootDirectory: dir.appendingPathComponent("dl")),
            coverStore: DownloadCoverStore(rootDirectory: dir.appendingPathComponent("dl-cover")),
            preferences: DownloadPreferences(store: prefs)
        )

        let imported = ImportedComic(
            id: "imp1",
            title: "Imported Book",
            pageCount: 5,
            importedAt: Date(),
            chapters: [ImportedChapterInfo(id: "c1", title: "Ch1", pageCount: 5)]
        )
        try await db.importedComics.save(imported)

        let dlComic = ComicSummary(sourceId: "src", id: "dl1", title: "Downloaded Manga")
        let dlInfo = ChapterDownloadInfo(
            id: "task-1",
            comic: dlComic,
            chapter: ChapterInfo(id: "c1", title: "Ch1", order: 1),
            pageCount: 12
        )
        try await db.downloads.publishDownload(taskId: dlInfo.id, info: dlInfo)
        try await downloadRepo.initialize()

        let vm = LocalComicsViewModel(
            downloadRepository: downloadRepo,
            importedComicsRepository: importedRepo
        )

        await vm.load()
        #expect(await vm.items.count == 2)

        await vm.setSearchQuery("downloaded")
        let filteredTitles = await vm.filteredItems.map(\.title)
        #expect(filteredTitles == ["Downloaded Manga"])
    }

    @Test("DownloadsViewModel displays network banner and pauses/resumes tasks")
    func downloadsBannerAndControls() async throws {
        let dir = try makeTempDir("oho-vm-dl")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let downloadRepo = DownloadRepository(
            store: db.downloads,
            fileStore: DownloadFileStore(rootDirectory: dir.appendingPathComponent("dl")),
            coverStore: DownloadCoverStore(rootDirectory: dir.appendingPathComponent("dl-cover")),
            preferences: DownloadPreferences(store: prefs),
            chapterLoader: { _, _ in
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return DownloadLoadedChapter(pages: []) { _ in Data() }
            },
            initialConnectivity: .wifi
        )

        let comic = ComicSummary(sourceId: "src", id: "c1", title: "Sample")
        _ = try await downloadRepo.enqueue(
            comic: comic, chapter: ChapterInfo(id: "1", title: "Ch1", order: 1), pageCount: 10)

        let vm = DownloadsViewModel(downloadRepository: downloadRepo, initialConnectivity: .wifi)
        await vm.load()
        #expect(await vm.state.networkBanner == nil)
        #expect(await vm.state.groups.count == 1)
        #expect(await vm.state.tasks.first?.state == .downloading)

        try await vm.setWifiOnly(true)
        await vm.updateNetwork(.cellular)
        #expect(await vm.state.networkBanner == "等待 Wi-Fi...")
        #expect(await vm.state.tasks.first?.state == .queued)

        await vm.updateNetwork(.none)
        #expect(await vm.state.networkBanner == "等待网络连接")

        await vm.updateNetwork(.wifi)
        #expect(await vm.state.networkBanner == nil)
        #expect(await vm.state.tasks.first?.state == .downloading)

        try await vm.pauseAll()
        #expect(await vm.state.tasks.first?.state == .paused)

        try await vm.resumeAll()
        #expect(await vm.state.tasks.first?.state == .downloading)

        await downloadRepo.close()
    }

    @Test("DiagnosticsViewModel filters entries and toggles verbose mode")
    func diagnosticsFilteringAndVerbose() async throws {
        let dir = try makeTempDir("oho-vm-diag")
        defer { try? FileManager.default.removeItem(at: dir) }

        let appLog = AppLog(directory: dir)
        await appLog.info(tag: "Net", message: "Request started")
        await appLog.error(tag: "Source", message: "Parse failed", sourceId: "s1")

        let repo = DiagnosticsRepository(appLog: appLog)
        let vm = DiagnosticsViewModel(diagnosticsRepository: repo)

        await vm.load(forceRefresh: true)
        #expect(await vm.filteredEntries.count == 2)

        await vm.setLevels([.error])
        #expect(await vm.filteredEntries.count == 1)
        #expect(await vm.filteredEntries.first?.tag == "Source")

        await vm.setLevels(LogFilter.defaultLevels)
        await vm.setQuery("request")
        #expect(await vm.filteredEntries.count == 1)

        #expect(await vm.isVerbose == false)
        await vm.toggleVerbose()
        #expect(await vm.isVerbose == true)
    }

    @Test("SettingsViewModel updates theme, reader, download, comment filter, and search filter")
    func settingsUpdates() async throws {
        let dir = try makeTempDir("oho-vm-settings")
        defer { try? FileManager.default.removeItem(at: dir) }

        let prefs = InMemoryPreferencesStore()
        let coverCache = CoverCache(directory: dir.appendingPathComponent("covers"))
        try await coverCache.put(key: "k1", data: Data(repeating: 0xAA, count: 64))

        let vm = SettingsViewModel(
            themePreferences: ThemePreferences(store: prefs),
            comicCardPreferences: ComicCardPreferences(store: prefs),
            homePreferences: HomePreferences(store: prefs),
            favoriteOpenActionPreferences: FavoriteOpenActionPreferences(store: prefs),
            searchFilterPreferences: SearchFilterPreferences(store: prefs),
            commentFilterPreferences: CommentFilterPreferences(store: prefs),
            followingPreferences: FollowingPreferences(store: prefs),
            tagTranslationRepository: TagTranslationRepository(
                preferencesStore: prefs,
                cacheFileURL: dir.appendingPathComponent("tags.json")
            ),
            readerPreferences: ReaderPreferences(store: prefs),
            downloadPreferences: DownloadPreferences(store: prefs),
            coverCache: coverCache,
            appLockRepository: AppLockRepository(authentication: MockBiometricAuthService(), privacy: MockAppPrivacyService())
        )

        await vm.load()
        #expect(await vm.coverCacheBytes == 64)

        try await vm.setThemeMode(.dark)
        try await vm.setThemePalette(.dynamicColors)
        try await vm.setPreloadPages(5)
        try await vm.setTapToTurn(false)
        try await vm.setDownloadsWifiOnly(true)
        try await vm.setDownloadsConcurrency(2)
        _ = try await vm.addCommentKeyword("spoiler")
        try await vm.addSearchFilterRule(try SearchFilterRule(keyword: "banned"))

        let snapshot = await vm.snapshot
        #expect(snapshot.theme.mode == .dark)
        #expect(snapshot.theme.palette == .dynamicColors)
        #expect(snapshot.reader.preloadPages == 5)
        #expect(snapshot.reader.tapToTurn == false)
        #expect(snapshot.downloadsWifiOnly == true)
        #expect(snapshot.downloadsConcurrency == 2)
        #expect(snapshot.commentKeywords == ["spoiler"])
        #expect(snapshot.searchFilterRules.count == 1)

        await vm.clearCoverCache()
        #expect(await vm.coverCacheBytes == 0)
    }
}
