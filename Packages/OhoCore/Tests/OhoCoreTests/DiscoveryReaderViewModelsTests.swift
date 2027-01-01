import Foundation
import Testing

@testable import OhoCore

// MARK: - Test Helpers

private func makeTempDir(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("oho-vm-\(prefix)-\(UUID().uuidString)", isDirectory: true)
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

private func makeDescriptor(explore: [JSONValue] = []) -> JSONValue {
    .object([
        "methods": .array(
            [
                "getComic", "getChapter", "resolveImage",
                "getHome", "getList", "getCategories", "search",
                "getFavoriteFolders", "getFavoriteComics", "getFavoriteStates",
                "setFavorite", "createFavoriteFolder", "renameFavoriteFolder",
                "deleteFavoriteFolder", "addFavorite", "removeFavorite",
                "removeFavoriteRecords", "setLike", "getComments",
                "getCommentReplies", "getThumbnails", "getRecommendations",
                "resolveInput",
            ].map { .string($0) }),
        "readingMode": .string("chapters"),
        "pagination": .string("page"),
        "explore": .array(explore),
    ])
}

private func comicJSON(id: String, title: String, tags: [String] = []) -> JSONValue {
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

private func makeTagDictionaryJSON() -> Data {
    let json = """
        {
          "head": { "sha": "abc" },
          "version": 7,
          "data": [
            {
              "namespace": "female",
              "frontMatters": { "name": "女性" },
              "data": {
                "schoolgirl": { "name": "女高中生" },
                "nurse": { "name": "护士" }
              }
            }
          ]
        }
        """
    return Data(json.utf8)
}

@Suite("Discovery and Reader ViewModels")
struct DiscoveryReaderViewModelsTests {
    // MARK: - Explore, Category, CategoryList, Search

    @Test("ExploreViewModel loads home, entries, pages, filters, and paginates")
    func exploreViewModelWorkflow() async throws {
        let root = try makeTempDir("explore")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let exploreEntries: [JSONValue] = [
            .object(["id": .string("home"), "title": .string("Home")]),
            .object([
                "id": .string("latest"),
                "title": .string("Latest"),
                "target": .object(["kind": .string("latest")]),
            ]),
        ]
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor(explore: exploreEntries)],
            handlers: [
                "alpha": { method, args in
                    switch method {
                    case "getHome":
                        return .object([
                            "sections": .array([
                                .object([
                                    "id": .string("hot"),
                                    "title": .string("Hot"),
                                    "comics": .array([comicJSON(id: "h1", title: "Hot One")]),
                                ])
                            ])
                        ])
                    case "getList":
                        let page = args.objectValue?["page"]?.intValue ?? 1
                        return .object([
                            "items": .array([comicJSON(id: "p\(page)", title: "Page \(page) Comic")]),
                            "totalPages": .int(3),
                        ])
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let exploreRepo = ExploreRepository(sourceRepository: sourceRepo, preferences: ExplorePreferences(store: prefs))
        let vm = ExploreViewModel(exploreRepository: exploreRepo)

        await vm.loadEntries()
        let loadedEntries = await vm.entries
        #expect(loadedEntries.count == 2)
        #expect(await vm.selectedKey == loadedEntries[0].key)

        await vm.loadHome()
        #expect(await vm.currentSections.first?.title == "Hot")

        await vm.selectTab(loadedEntries[1].key)
        await vm.loadPage()
        #expect(await vm.currentItems.first?.id == "p1")
        #expect(await vm.currentPagination.page == 1)
        #expect(await vm.currentPagination.hasMore == true)

        await vm.nextPage()
        #expect(await vm.currentItems.first?.id == "p2")
        #expect(await vm.currentPagination.page == 2)

        await vm.jumpToPage(3)
        #expect(await vm.currentItems.first?.id == "p3")
        #expect(await vm.currentPagination.hasMore == false)

        await vm.previousPage()
        #expect(await vm.currentItems.first?.id == "p2")

        await vm.setLocalSearchFilterEnabled(false)
        #expect(await vm.isLocalSearchFilterEnabled == false)
    }

    @Test("CategoryViewModel and CategoryListViewModel browse categories and paginate")
    func categoryViewModelsWorkflow() async throws {
        let root = try makeTempDir("category")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor()],
            handlers: [
                "alpha": { method, args in
                    switch method {
                    case "getCategories":
                        return .array([
                            .object([
                                "title": .string("Genre"),
                                "items": .array([
                                    .object([
                                        "title": .string("Action"),
                                        "target": .object(["tag": .string("action")]),
                                    ])
                                ]),
                            ])
                        ])
                    case "getList":
                        let page = args.objectValue?["page"]?.intValue ?? 1
                        return .object([
                            "items": .array([comicJSON(id: "c\(page)", title: "Action \(page)")]),
                            "totalPages": .int(2),
                        ])
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let catRepo = CategoryRepository(sourceRepository: sourceRepo, preferences: CategoryPreferences(store: prefs))
        let catVM = CategoryViewModel(categoryRepository: catRepo)
        await catVM.loadSources()
        #expect(await catVM.selectedSourceId == "alpha")

        await catVM.loadCategories()
        let groups = await catVM.currentGroups
        #expect(groups.count == 1)
        let entry = try #require(groups.first?.items.first)

        let listVM = CategoryListViewModel(entry: entry, categoryRepository: catRepo)
        await listVM.refresh()
        #expect(await listVM.items.first?.id == "c1")
        #expect(await listVM.pagination.hasMore == true)

        await listVM.nextPage()
        #expect(await listVM.items.first?.id == "c2")
        #expect(await listVM.pagination.page == 2)

        await listVM.applyFilters(["sort": .string("popular")])
        #expect(await listVM.pagination.page == 1)
        #expect(await listVM.filterValues["sort"] == .string("popular"))
    }

    @Test("SearchViewModel handles suggestions, history, direct input, and search pagination")
    func searchViewModelWorkflow() async throws {
        let root = try makeTempDir("search")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor()],
            handlers: [
                "alpha": { method, args in
                    switch method {
                    case "search":
                        let page = args.objectValue?["page"]?.intValue ?? 1
                        return .object([
                            "items": .array([comicJSON(id: "s\(page)", title: "Found \(page)")]),
                            "totalPages": .int(2),
                        ])
                    case "resolveInput":
                        return comicJSON(id: "999", title: "Direct Match")
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let dictURL = root.appendingPathComponent("db.text.json")
        try makeTagDictionaryJSON().write(to: dictURL)
        let tagRepo = TagTranslationRepository(preferencesStore: prefs, cacheFileURL: dictURL)
        try await tagRepo.setEnabled(true)
        await tagRepo.restore()

        let searchRepo = SearchRepository(
            sourceRepository: sourceRepo,
            preferences: SearchPreferences(store: prefs),
            filterPreferences: SearchFilterPreferences(store: prefs),
            tagTranslationRepository: tagRepo
        )
        let comicRepo = ComicRepository(sourceRepository: sourceRepo)
        let vm = SearchViewModel(searchRepository: searchRepo, comicRepository: comicRepo)

        await vm.loadSources()
        #expect(await vm.selectedSourceId == "alpha")

        await vm.updateSuggestions(for: "school")
        #expect(await vm.suggestions.contains { $0.name == "schoolgirl" })

        let resolved = await vm.resolveInput("https://example.com/999")
        #expect(resolved.first?.comic.id == "999")

        await vm.search("schoolgirl")
        #expect(await vm.results.first?.id == "s1")
        #expect(await vm.history == ["schoolgirl"])

        await vm.nextPage()
        #expect(await vm.results.first?.id == "s2")
        #expect(await vm.pagination.page == 2)

        await vm.removeHistory("schoolgirl")
        #expect(await vm.history.isEmpty)

        await vm.search("nurse")
        await vm.clearHistory()
        #expect(await vm.history.isEmpty)
    }

    @Test("ExploreViewModel, CategoryListViewModel, and SearchViewModel apply local SearchFilterRule and track filteredCount")
    func discoveryLocalSearchFilteringWorkflow() async throws {
        let root = try makeTempDir("discovery-filtering")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let filterPrefs = SearchFilterPreferences(store: prefs)
        try await filterPrefs.add(try SearchFilterRule(keyword: "bannedTag", scope: .tags, match: .exact))
        try await filterPrefs.add(try SearchFilterRule(keyword: "BlockedTitle", scope: .title, match: .contains))

        let display: JSONValue = .object([
            "fields": .object([
                "tags": .object([
                    "label": .string("标签"),
                    "type": .string("text"),
                    "action": .string("none"),
                ])
            ]),
            "list": .object([
                "tags": .array([.string("tags")])
            ]),
            "detail": .array([.string("tags")]),
            "capabilities": .object([:]),
        ])
        let descriptor: JSONValue = .object([
            "methods": .array(
                ["getComic", "getChapter", "resolveImage", "getHome", "getList", "getCategories", "search"]
                    .map { .string($0) }),
            "readingMode": .string("chapters"),
            "pagination": .string("page"),
            "display": display,
            "explore": .array([
                .object([
                    "id": .string("latest"),
                    "title": .string("Latest"),
                    "target": .object(["sort": .string("latest")]),
                ])
            ]),
        ])

        let sampleItems: [JSONValue] = [
            comicJSON(id: "ok", title: "Normal Comic", tags: ["safe"]),
            comicJSON(id: "bad-tag", title: "Tagged Comic", tags: ["bannedTag"]),
            comicJSON(id: "bad-title", title: "BlockedTitle Comic", tags: ["safe"]),
        ]

        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": descriptor],
            handlers: [
                "alpha": { method, _ in
                    switch method {
                    case "getHome":
                        return .array([
                            .object([
                                "id": .string("hot"),
                                "title": .string("Hot"),
                                "comics": .array(sampleItems),
                            ])
                        ])
                    case "getCategories":
                        return .array([
                            .object([
                                "title": .string("Genre"),
                                "items": .array([
                                    .object([
                                        "title": .string("Action"),
                                        "target": .object(["tag": .string("action")]),
                                    ])
                                ]),
                            ])
                        ])
                    case "getList", "search":
                        return .object([
                            "items": .array(sampleItems),
                            "totalPages": .int(1),
                        ])
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        // 1. CategoryListViewModel filters tagged & title-blocked comics and reports filteredCount
        let catRepo = CategoryRepository(sourceRepository: sourceRepo, preferences: CategoryPreferences(store: prefs))
        let groups = try await catRepo.getCategories(sourceId: "alpha")
        let entry = try #require(groups.first?.items.first)
        let catListVM = CategoryListViewModel(
            entry: entry,
            categoryRepository: catRepo,
            filterPreferences: filterPrefs
        )
        await catListVM.loadPage()
        #expect(await catListVM.items.map(\.id) == ["ok"])
        #expect(await catListVM.filteredCount == 2)

        await catListVM.setLocalSearchFilterEnabled(false)
        #expect(await catListVM.items.map(\.id) == ["ok", "bad-tag", "bad-title"])
        #expect(await catListVM.filteredCount == 2)

        // 2. ExploreViewModel filters home sections and list pages and reports currentFilteredCount
        let exploreRepo = ExploreRepository(sourceRepository: sourceRepo, preferences: ExplorePreferences(store: prefs))
        let exploreVM = ExploreViewModel(exploreRepository: exploreRepo, filterPreferences: filterPrefs)
        await exploreVM.loadEntries()
        await exploreVM.loadHome()
        #expect(await exploreVM.currentSections.first?.comics.map(\.id) == ["ok"])
        #expect(await exploreVM.currentFilteredCount == 2)
        await exploreVM.setLocalSearchFilterEnabled(false)
        #expect(await exploreVM.currentSections.first?.comics.count == 3)

        // 3. SearchViewModel filters results, reports filteredCount, and toggles instantly without refetching
        let tagRepo = TagTranslationRepository(
            preferencesStore: prefs,
            cacheFileURL: root.appendingPathComponent("tags.json")
        )
        let searchRepo = SearchRepository(
            sourceRepository: sourceRepo,
            preferences: SearchPreferences(store: prefs),
            filterPreferences: filterPrefs,
            tagTranslationRepository: tagRepo
        )
        let searchVM = SearchViewModel(searchRepository: searchRepo)
        await searchVM.loadSources()
        await searchVM.search("comic")
        #expect(await searchVM.results.map(\.id) == ["ok"])
        #expect(await searchVM.filteredCount == 2)

        await searchVM.setApplyLocalFilters(false)
        #expect(await searchVM.results.map(\.id) == ["ok", "bad-tag", "bad-title"])
        #expect(await searchVM.filteredCount == 2)

        try await filterPrefs.remove(at: 0)
        await searchVM.reloadFilterRules()
        await searchVM.setApplyLocalFilters(true)
        #expect(await searchVM.results.map(\.id) == ["ok", "bad-tag"])
        #expect(await searchVM.filteredCount == 1)
    }

    // MARK: - NetworkFavorites & FavoriteSelection

    @Test("NetworkFavoritesViewModel and FavoriteSelectionViewModel manage remote and local folders")
    func networkFavoritesAndSelectionWorkflow() async throws {
        let root = try makeTempDir("netfav")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor()],
            handlers: [
                "alpha": { method, args in
                    switch method {
                    case "getFavoriteFolders":
                        return .array([
                            .object(["id": .string("f1"), "name": .string("Remote One")])
                        ])
                    case "createFavoriteFolder":
                        let name = args.objectValue?["name"]?.stringValue ?? "New"
                        return .object(["id": .string("f2"), "name": .string(name)])
                    case "renameFavoriteFolder", "deleteFavoriteFolder", "addFavorite",
                        "removeFavorite", "removeFavoriteRecords":
                        return .object(["ok": .bool(true)])
                    case "getFavoriteComics":
                        return .object([
                            "items": .array([
                                .object([
                                    "id": .string("c1"),
                                    "title": .string("Fav Comic 1"),
                                    "favoriteId": .string("fav-1"),
                                ]),
                                .object([
                                    "id": .string("c2"),
                                    "title": .string("Fav Comic 2"),
                                    "favoriteId": .string("fav-2"),
                                ]),
                            ]),
                            "totalPages": .int(1),
                        ])
                    case "getFavoriteStates":
                        return .array([
                            .object([
                                "comicId": .string("c1"),
                                "isFavorited": .bool(true),
                                "folderIds": .array([.string("f1")]),
                            ])
                        ])
                    case "setFavorite":
                        return .object([
                            "comicId": .string("c1"),
                            "isFavorited": args.objectValue?["isFavorited"] ?? .bool(true),
                            "folderIds": args.objectValue?["folderIds"] ?? .array([]),
                        ])
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let sourceFavRepo = SourceFavoritesRepository(sourceRepository: sourceRepo)
        let localFavRepo = FavoritesRepository(store: db.favorites)
        let vm = NetworkFavoritesViewModel(
            sourceRepository: sourceRepo,
            sourceFavoritesRepository: sourceFavRepo,
            favoritesRepository: localFavRepo
        )

        await vm.loadSources()
        #expect(await vm.state.selectedSourceId == "alpha")

        await vm.loadFolders()
        #expect(await vm.state.folders.first?.name == "Remote One")

        let created = try await vm.createFolder(name: "Remote Two")
        #expect(created.id == "f2")
        try await vm.renameFolder(folderId: "f2", name: "Renamed")
        #expect(await vm.state.folders.first(where: { $0.id == "f2" })?.name == "Renamed")
        try await vm.deleteFolder(folderId: "f2")
        #expect(await vm.state.folders.count == 1)

        await vm.loadPage()
        #expect(await vm.state.items.count == 2)

        await vm.toggleSelection("fav-1")
        let localListId = try await vm.copySelectionToLocal(newListName: "Copied")
        let snapshot = try await localFavRepo.load()
        #expect(snapshot.inList(localListId).count == 1)

        try await vm.removeEntries(favoriteIds: ["fav-2"])
        #expect(await vm.state.items.count == 1)

        let comic = ComicSummary(sourceId: "alpha", id: "c1", title: "Fav Comic 1")
        let selector = FavoriteSelectionViewModel(
            comic: comic,
            favoritesRepository: localFavRepo,
            sourceFavoritesRepository: sourceFavRepo,
            sourceRepository: sourceRepo
        )
        await selector.load()
        #expect(await selector.state.supportsNetworkFolders == true)
        #expect(await selector.state.selectedLocalListIds == [localListId])
        #expect(await selector.state.selectedNetworkFolderIds == ["f1"])

        let newLocal = try await selector.createLocalList(name: "Second")
        await selector.toggleLocalList(localListId)
        try await selector.save()

        let updatedSnapshot = try await localFavRepo.load()
        #expect(updatedSnapshot.inList(localListId).isEmpty)
        #expect(updatedSnapshot.inList(newLocal.id).count == 1)
    }

    // MARK: - ComicDetailViewModel

    @Test("ComicDetailViewModel handles chapter order/expand, like, read-later, and following toggles")
    func comicDetailWorkflow() async throws {
        let root = try makeTempDir("detail")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let chaptersJSON: [JSONValue] = (1...12).map { index in
            .object([
                "id": .string("ch\(index)"),
                "title": .string("Chapter \(index)"),
                "order": .double(Double(index)),
            ])
        }
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor()],
            handlers: [
                "alpha": { method, args in
                    switch method {
                    case "getComic":
                        return .object([
                            "id": .string("c1"),
                            "title": .string("Epic Manga"),
                            "isLiked": .bool(false),
                            "likesCount": .int(5),
                            "chapters": .array(chaptersJSON),
                        ])
                    case "setLike":
                        let liked = args.objectValue?["isLiked"]?.boolValue ?? false
                        return .object([
                            "isLiked": .bool(liked),
                            "likesCount": .int(liked ? 6 : 5),
                        ])
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let comicRepo = ComicRepository(sourceRepository: sourceRepo)
        let readLaterRepo = ReadLaterRepository(store: db.readLater)
        let followingRepo = FollowingRepository(store: db.following)
        let downloadRepo = DownloadRepository(
            store: db.downloads,
            fileStore: DownloadFileStore(rootDirectory: root.appendingPathComponent("dl")),
            coverStore: DownloadCoverStore(rootDirectory: root.appendingPathComponent("dl-cover")),
            preferences: DownloadPreferences(store: prefs)
        )

        let historyRepo = HistoryRepository(store: db.history)
        let vm = ComicDetailViewModel(
            identity: ComicIdentity("alpha", "c1"),
            comicRepository: comicRepo,
            historyRepository: historyRepo,
            readLaterRepository: readLaterRepo,
            followingRepository: followingRepo,
            downloadRepository: downloadRepo
        )

        let stream = await vm.stateStream()
        var iterator = stream.makeAsyncIterator()
        let initialSnapshot = await iterator.next()
        #expect(initialSnapshot?.allChapters.isEmpty == true)
        #expect(initialSnapshot?.hasLoaded == false)

        await vm.load()
        let loadedState = await vm.state
        #expect(loadedState.hasLoaded == true)
        #expect(loadedState.allChapters.count == 12)
        #expect(loadedState.visibleChapters.count == 10)
        #expect(loadedState.canExpandChapters == true)

        let listEntry = try await vm.resolveListTarget(title: "Action", target: ["tag": .string("action")])
        #expect(listEntry.source.id == "alpha")
        #expect(listEntry.title == "Action")

        await vm.toggleChaptersExpanded()
        #expect(await vm.state.visibleChapters.count == 12)

        await vm.toggleChapterOrder()
        #expect(await vm.state.visibleChapters.first?.id == "ch12")

        let like = try await vm.toggleLike()
        #expect(like.isLiked == true)
        #expect(like.likesCount == 6)

        #expect(try await vm.toggleReadLater() == true)
        #expect(try await readLaterRepo.list().count == 1)
        #expect(try await vm.toggleReadLater() == false)
        #expect(try await readLaterRepo.list().isEmpty)

        #expect(try await vm.toggleFollowing() == true)
        #expect(try await followingRepo.list().count == 1)
        #expect(try await vm.toggleFollowing() == false)
        #expect(try await followingRepo.list().isEmpty)
    }

    // MARK: - CommentsViewModel

    @Test("CommentsViewModel filters keywords and toggles filter state")
    func commentsFilteringWorkflow() async throws {
        let root = try makeTempDir("comments")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let filterPrefs = CommentFilterPreferences(store: prefs)
        try await filterPrefs.add("spoiler")

        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor()],
            handlers: [
                "alpha": { method, _ in
                    if method == "getComments" {
                        return .object([
                            "items": .array([
                                .object([
                                    "id": .string("1"),
                                    "author": .string("A"),
                                    "content": .string("Great chapter!"),
                                ]),
                                .object([
                                    "id": .string("2"),
                                    "author": .string("B"),
                                    "content": .string("Huge SPOILER alert"),
                                ]),
                            ]),
                            "totalPages": .int(1),
                        ])
                    }
                    return .null
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let vm = CommentsViewModel(
            identity: ComicIdentity("alpha", "c1"),
            comicRepository: ComicRepository(sourceRepository: sourceRepo),
            filterPreferences: filterPrefs
        )

        await vm.refresh()
        #expect(await vm.state.allComments.count == 2)
        #expect(await vm.state.comments.count == 1)
        #expect(await vm.state.filteredOutCount == 1)

        await vm.toggleFilterEnabled()
        #expect(await vm.state.comments.count == 2)
        #expect(await vm.state.filteredOutCount == 0)

        try await vm.addKeyword("great")
        await vm.setFilterEnabled(true)
        #expect(await vm.state.comments.isEmpty)
        try await vm.removeKeyword("great")
        #expect(await vm.state.comments.count == 1)
    }

    @Test("CommentsViewModel deduplicates paginated comments and skips redundant keyword reloads")
    func commentsPaginationAndReloadKeywords() async throws {
        let root = try makeTempDir("comments-paging")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let filterPrefs = CommentFilterPreferences(store: prefs)

        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor()],
            handlers: [
                "alpha": { method, args in
                    if method == "getComments" {
                        let page = args.objectValue?["page"]?.intValue ?? 1
                        if page == 1 {
                            return .object([
                                "items": .array([
                                    .object(["id": .string("1"), "author": .string("A"), "content": .string("First")]),
                                    .object(["id": .string("2"), "author": .string("B"), "content": .string("Second")]),
                                ]),
                                "totalPages": .int(2),
                            ])
                        }
                        return .object([
                            "items": .array([
                                .object(["id": .string("2"), "author": .string("B"), "content": .string("Second")]),
                                .object(["id": .string("3"), "author": .string("C"), "content": .string("Third")]),
                            ]),
                            "totalPages": .int(2),
                        ])
                    }
                    return .null
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let vm = CommentsViewModel(
            identity: ComicIdentity("alpha", "c1"),
            comicRepository: ComicRepository(sourceRepository: sourceRepo),
            filterPreferences: filterPrefs
        )

        await vm.refresh()
        await vm.loadNext()
        #expect(await vm.state.allComments.map(\.id) == ["1", "2", "3"])
        #expect(await vm.state.hasLoaded == true)

        await vm.reloadKeywords()
        #expect(await vm.state.comments.map(\.id) == ["1", "2", "3"])
    }

    // MARK: - ChapterDownloadsViewModel

    @Test("ChapterDownloadsViewModel disables downloaded/queued chapters, selects group, and enqueues")
    func chapterDownloadsWorkflow() async throws {
        let root = try makeTempDir("chdl")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let downloadRepo = DownloadRepository(
            store: db.downloads,
            fileStore: DownloadFileStore(rootDirectory: root.appendingPathComponent("dl")),
            coverStore: DownloadCoverStore(rootDirectory: root.appendingPathComponent("dl-cover")),
            preferences: DownloadPreferences(store: prefs),
            chapterLoader: { _, _ in
                DownloadLoadedChapter(pages: [.string("p0")]) { _ in Data("IMG".utf8) }
            }
        )
        let comic = ComicSummary(sourceId: "alpha", id: "c1", title: "Series")
        let chapters = [
            ChapterInfo(id: "ch1", title: "Ch 1", order: 1, group: "Vol 1", groupId: "v1"),
            ChapterInfo(id: "ch2", title: "Ch 2", order: 2, group: "Vol 1", groupId: "v1"),
            ChapterInfo(id: "ch3", title: "Ch 3", order: 3, group: "Vol 1", groupId: "v1"),
            ChapterInfo(id: "ch4", title: "Ch 4", order: 4, group: "Vol 2", groupId: "v2"),
        ]

        // ch1 downloaded, ch2 queued (offline so it stays queued)
        _ = try await downloadRepo.enqueue(comic: comic, chapter: chapters[0], pageCount: 1)
        await downloadRepo.waitForActiveTasks()
        await downloadRepo.updateNetwork(.none)
        _ = try await downloadRepo.enqueue(comic: comic, chapter: chapters[1], pageCount: 1)

        let dir = try ChapterDirectory(items: chapters)
        let vm = ChapterDownloadsViewModel(comic: comic, directory: dir, downloadRepository: downloadRepo)
        await vm.load()

        let loaded = await vm.state
        #expect(loaded.isComplete == true)
        #expect(loaded.isDisabled("ch1") == true)
        #expect(loaded.isDisabled("ch2") == true)
        #expect(loaded.isDisabled("ch3") == false)

        await vm.toggleSelection("ch1")
        #expect(await vm.state.selection.isEmpty)

        await vm.selectAllInGroup()
        #expect(await vm.state.selection.selected == ["ch3"])

        await vm.invertSelection()
        #expect(await vm.state.selection.isEmpty)

        await vm.selectAllInGroup()
        let result = try await vm.enqueueSelected()
        #expect(result.added == 1)
        #expect(await vm.state.isDisabled("ch3") == true)
    }

    @Test("ChapterDownloadsViewModel loads all pages upfront on load")
    func chapterDownloadsLoadsAllUpfront() async throws {
        let root = try makeTempDir("chdl-all")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let downloadRepo = DownloadRepository(
            store: db.downloads,
            fileStore: DownloadFileStore(rootDirectory: root.appendingPathComponent("dl")),
            coverStore: DownloadCoverStore(rootDirectory: root.appendingPathComponent("dl-cover")),
            preferences: DownloadPreferences(store: prefs),
            initialConnectivity: .none
        )
        let comic = ComicSummary(sourceId: "alpha", id: "c2", title: "MultiPage")
        let dir = ChapterDirectory { cursor in
            if cursor == nil {
                return ChapterDirectoryPage(
                    items: [ChapterInfo(id: "ch1", title: "Ch 1", order: 1)],
                    nextCursor: "p2"
                )
            }
            return ChapterDirectoryPage(
                items: [ChapterInfo(id: "ch2", title: "Ch 2", order: 2)],
                nextCursor: nil
            )
        }
        let vm = ChapterDownloadsViewModel(comic: comic, directory: dir, downloadRepository: downloadRepo)
        await vm.load()
        #expect(await vm.state.isComplete == true)
        #expect(await vm.state.chapters.map(\.id) == ["ch1", "ch2"])
    }

    // MARK: - ReaderViewModel

    @Test("ReaderViewModel opens, reads/preloads pages, switches chapters, toggles image favorite, flushes progress")
    func readerViewModelWorkflow() async throws {
        let root = try makeTempDir("reader")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let readerPrefs = ReaderPreferences(store: prefs)
        try await readerPrefs.setPreloadPages(2)

        let transport = StubHTTPTransport { request in
            HTTPResponseData(
                statusCode: 200,
                url: request.url,
                headers: [:],
                body: Data("BYTES-\(request.url.lastPathComponent)".utf8)
            )
        }
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["alpha": makeDescriptor()],
            handlers: [
                "alpha": { method, args in
                    switch method {
                    case "getChapter":
                        let chId = args.objectValue?["chapterId"]?.stringValue ?? "ch1"
                        return .object([
                            "pages": .array([
                                .string("\(chId)-0"),
                                .string("\(chId)-1"),
                                .string("\(chId)-2"),
                            ])
                        ])
                    case "resolveImage":
                        let page = args.stringValue ?? args.objectValue?["page"]?.stringValue ?? "p"
                        return .object(["url": .string("https://example.com/\(page).jpg")])
                    default:
                        return .null
                    }
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory,
            httpTransport: transport
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "alpha", name: "Alpha"))

        let comic = ComicSummary(sourceId: "alpha", id: "c1", title: "Readable")
        let chapters = [
            ChapterInfo(id: "ch1", title: "Chapter 1", order: 1),
            ChapterInfo(id: "ch2", title: "Chapter 2", order: 2),
        ]
        let details = ComicDetails(comic, chapters: chapters)
        let comicRepo = ComicRepository(sourceRepository: sourceRepo)
        let historyRepo = HistoryRepository(store: db.history)
        let imgFavRepo = ImageFavoritesRepository(
            store: db.imageFavorites,
            files: FavoriteImageStore(baseDirectory: root.appendingPathComponent("imgfav"))
        )

        let session = try await ReadingSession.prepare(
            comic: comic,
            details: details,
            comicRepository: comicRepo,
            historyRepository: historyRepo
        )
        let vm = ReaderViewModel(
            session: session,
            readerPreferences: readerPrefs,
            comicRepository: comicRepo,
            imageFavoritesRepository: imgFavRepo
        )

        await vm.open()
        #expect(await vm.pageCount == 3)
        #expect(await vm.hasPreviousChapter == false)
        #expect(await vm.hasNextChapter == true)
        #expect(await vm.nextChapterTitle == "Chapter 2")

        let first = try await vm.pageData(at: 0)
        #expect(first == Data("BYTES-ch1-0.jpg".utf8))

        await vm.preloadAround(0)
        #expect(await vm.cachedPageData(at: 1) == Data("BYTES-ch1-1.jpg".utf8))
        #expect(await vm.cachedPageData(at: 2) == Data("BYTES-ch1-2.jpg".utf8))

        await vm.nextPage()
        #expect(await vm.pageIndex == 1)
        await vm.flushProgress()
        let savedHistory = try await historyRepo.find(identity: comic.identity)
        #expect(savedHistory?.pageIndex == 1)

        await vm.toggleControls()
        #expect(await vm.isControlsVisible == true)

        let favorited = try await vm.toggleImageFavorite(pageIndex: 0)
        #expect(favorited == true)
        #expect(await vm.isImageFavorited(pageIndex: 0) == true)
        let unfavorited = try await vm.toggleImageFavorite(pageIndex: 0)
        #expect(unfavorited == false)

        await vm.switchToAdjacent(direction: 1)
        #expect(await vm.chapter.id == "ch2")
        #expect(await vm.hasPreviousChapter == true)
        #expect(await vm.hasNextChapter == false)

        await vm.setPageIndex(2, offset: 0.25, completed: true)
        await vm.flushProgress()
        let ch2History = try await historyRepo.find(identity: comic.identity)
        #expect(ch2History?.chapterId == "ch2")
        #expect(ch2History?.pageCount == 3)
        #expect(ch2History?.pageIndex == 2)
        #expect(ch2History?.position.pageOffset == 0.25)
    }

    @Test("selectReadingPage matches Flutter viewport-edge page selection")
    func selectReadingPageParity() {
        #expect(selectReadingPage([], pageCount: 5) == 0)
        // First page anchored at top wins
        #expect(
            selectReadingPage(
                [
                    VisiblePageEdge(index: 0, leading: 0.0, trailing: 0.4),
                    VisiblePageEdge(index: 1, leading: 0.4, trailing: 1.0),
                ],
                pageCount: 5
            ) == 0
        )
        // Last page reaching bottom wins
        #expect(
            selectReadingPage(
                [
                    VisiblePageEdge(index: 3, leading: -0.2, trailing: 0.6),
                    VisiblePageEdge(index: 4, leading: 0.6, trailing: 1.0),
                ],
                pageCount: 5
            ) == 4
        )
        // Middle pages: page covering viewport center (0.5) wins
        #expect(
            selectReadingPage(
                [
                    VisiblePageEdge(index: 1, leading: -0.3, trailing: 0.3),
                    VisiblePageEdge(index: 2, leading: 0.3, trailing: 0.8),
                    VisiblePageEdge(index: 3, leading: 0.8, trailing: 1.4),
                ],
                pageCount: 5
            ) == 2
        )
    }

    @Test("ComicThumbnailTarget parses and validates sprite crop rectangles")
    func thumbnailCropParsing() throws {
        let withCrop = try ComicThumbnailTarget.fromJSON([
            "id": .string("1"),
            "pageIndex": .int(0),
            "image": .object([
                "url": .string("https://ehgt.org/m/sprite.webp"),
                "headers": .object(["Referer": .string("https://e-hentai.org/")]),
                "crop": .object([
                    "x": .int(200),
                    "y": .int(0),
                    "width": .int(200),
                    "height": .int(283),
                ]),
            ]),
        ])
        #expect(withCrop.crop == ComicThumbnailCrop(x: 200, y: 0, width: 200, height: 283))

        let withoutCrop = try ComicThumbnailTarget.fromJSON([
            "id": .string("2"),
            "pageIndex": .int(1),
            "image": .object(["url": .string("https://example.com/p2.jpg")]),
        ])
        #expect(withoutCrop.crop == nil)

        #expect(throws: SourceException.self) {
            _ = try ComicThumbnailTarget.fromJSON([
                "id": .string("3"),
                "pageIndex": .int(2),
                "image": .object([
                    "url": .string("https://ehgt.org/m/sprite.webp"),
                    "crop": .object([
                        "x": .int(-10),
                        "y": .int(0),
                        "width": .int(200),
                        "height": .int(283),
                    ]),
                ]),
            ])
        }

        #expect(throws: SourceException.self) {
            _ = try ComicThumbnailTarget.fromJSON([
                "id": .string("4"),
                "pageIndex": .int(3),
                "image": .object([
                    "url": .string("https://ehgt.org/m/sprite.webp"),
                    "crop": .object([
                        "x": .int(0),
                        "y": .int(0),
                        "width": .int(0),
                        "height": .int(283),
                    ]),
                ]),
            ])
        }
    }

    @Test("ComicDetailViewModel paginates thumbnails via nextCursor and deduplicates sprite fetches")
    func thumbnailPaginationAndSpriteCaching() async throws {
        final class Recorder<T>: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [T] = []
            func append(_ value: T) {
                lock.lock()
                defer { lock.unlock() }
                values.append(value)
            }
            func snapshot() -> [T] {
                lock.lock()
                defer { lock.unlock() }
                return values
            }
        }

        let root = try makeTempDir("thumbs")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let requestCounter = Recorder<String>()
        let transport = StubHTTPTransport { request in
            requestCounter.append(request.url.absoluteString)
            return HTTPResponseData(
                statusCode: 200,
                url: request.url,
                headers: [:],
                body: Data("SPRITE-BYTES".utf8)
            )
        }
        let seenCursors = Recorder<String?>()
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["eh": makeDescriptor()],
            handlers: [
                "eh": { method, args in
                    guard method == "getThumbnails" else { return .null }
                    let cursor = args.objectValue?["cursor"]?.stringValue
                    seenCursors.append(cursor)
                    if cursor == nil {
                        return .object([
                            "items": .array([
                                .object([
                                    "id": .string("1"),
                                    "pageIndex": .int(0),
                                    "image": .object([
                                        "url": .string("https://ehgt.org/m/sprite1.webp"),
                                        "headers": .object(["Referer": .string("https://e-hentai.org/")]),
                                        "crop": .object(["x": .int(0), "y": .int(0), "width": .int(200), "height": .int(283)]),
                                    ]),
                                ]),
                                .object([
                                    "id": .string("2"),
                                    "pageIndex": .int(1),
                                    "image": .object([
                                        "url": .string("https://ehgt.org/m/sprite1.webp"),
                                        "headers": .object(["Referer": .string("https://e-hentai.org/")]),
                                        "crop": .object(["x": .int(200), "y": .int(0), "width": .int(200), "height": .int(283)]),
                                    ]),
                                ]),
                            ]),
                            "nextCursor": .string("opaque-page-2-token"),
                        ])
                    }
                    #expect(cursor == "opaque-page-2-token")
                    return .object([
                        "items": .array([
                            .object([
                                "id": .string("3"),
                                "pageIndex": .int(2),
                                "image": .object([
                                    "url": .string("https://ehgt.org/m/sprite2.webp"),
                                    "crop": .object(["x": .int(0), "y": .int(0), "width": .int(200), "height": .int(283)]),
                                ]),
                            ])
                        ]),
                        "nextCursor": .null,
                    ])
                }
            ]
        )

        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory,
            httpTransport: transport
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "eh", name: "EH"))

        let comicRepo = ComicRepository(sourceRepository: sourceRepo)
        let comic = ComicSummary(sourceId: "eh", id: "123/abc", title: "Gallery")
        let vm = ComicDetailViewModel(
            identity: comic.identity,
            initialSummary: comic,
            comicRepository: comicRepo
        )

        await vm.loadMoreThumbnails()
        let page1 = await vm.state
        #expect(page1.thumbnails.count == 2)
        #expect(page1.thumbnails[0].crop == ComicThumbnailCrop(x: 0, y: 0, width: 200, height: 283))
        #expect(page1.thumbnails[1].crop == ComicThumbnailCrop(x: 200, y: 0, width: 200, height: 283))
        #expect(page1.hasMoreThumbnails == true)

        // Two tiles sharing the same sprite sheet URL should only trigger 1 HTTP fetch.
        let bytes1 = try await comicRepo.thumbnailImage(for: comic, target: page1.thumbnails[0])
        let bytes2 = try await comicRepo.thumbnailImage(for: comic, target: page1.thumbnails[1])
        #expect(bytes1 == Data("SPRITE-BYTES".utf8))
        #expect(bytes2 == Data("SPRITE-BYTES".utf8))
        #expect(requestCounter.snapshot().count == 1)

        await vm.loadMoreThumbnails()
        let page2 = await vm.state
        #expect(page2.thumbnails.count == 3)
        #expect(page2.hasMoreThumbnails == false)
        #expect(seenCursors.snapshot() == [nil, "opaque-page-2-token"])
    }

    @Test("Sources with filterScope=source share filters across Search, Explore, and Category")
    func sourceScopedSharedFiltersSync() async throws {
        let root = try makeTempDir("shared-filters")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let filterDef: JSONValue = .object([
            "key": .string("language"),
            "type": .string("dropdown"),
            "label": .string("语言"),
            "default": .string("none"),
            "options": .array([
                .object(["value": .string("none"), "label": .string("不限")]),
                .object(["value": .string("chinese"), "label": .string("中文")]),
            ]),
        ])
        let descriptor: JSONValue = .object([
            "methods": .array(["getComic", "getGallery", "resolveImage", "search", "getList", "getCategories"].map { .string($0) }),
            "readingMode": .string("gallery"),
            "filterScope": .string("source"),
            "pagination": .string("cursor"),
            "searchFilters": .array([filterDef]),
            "listFilters": .array([filterDef]),
            "explore": .array([
                .object(["id": .string("latest"), "title": .string("最新"), "target": .object(["kind": .string("latest")])]),
            ]),
        ])

        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["eh": descriptor],
            handlers: [
                "eh": { method, _ in
                    switch method {
                    case "getCategories":
                        return .array([
                            .object([
                                "title": .string("分类"),
                                "items": .array([
                                    .object(["title": .string("Doujinshi"), "target": .object(["category": .string("Doujinshi")])])
                                ]),
                            ])
                        ])
                    case "getList", "search":
                        return .object(["items": .array([]), "nextCursor": .null])
                    default:
                        return .null
                    }
                }
            ]
        )
        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "eh", name: "E-Hentai"))

        let explorePrefs = ExplorePreferences(store: prefs)
        let categoryPrefs = CategoryPreferences(store: prefs)
        let searchPrefs = SearchPreferences(store: prefs)

        let exploreVM = ExploreViewModel(
            exploreRepository: ExploreRepository(sourceRepository: sourceRepo, preferences: explorePrefs),
            preferences: explorePrefs
        )
        await exploreVM.loadEntries()
        #expect(await exploreVM.currentFilters.count == 1)
        #expect(await exploreVM.currentFilterValues["language"] == .string("none"))

        let tagRepo = TagTranslationRepository(
            preferencesStore: prefs,
            cacheFileURL: root.appendingPathComponent("tags.json")
        )
        let searchVM = SearchViewModel(
            searchRepository: SearchRepository(
                sourceRepository: sourceRepo,
                preferences: searchPrefs,
                filterPreferences: SearchFilterPreferences(store: prefs),
                tagTranslationRepository: tagRepo
            )
        )
        await searchVM.loadSources()
        await searchVM.setFilterValues(["language": .string("chinese")])

        await exploreVM.loadFilters()
        #expect(await exploreVM.currentFilterValues["language"] == .string("chinese"))

        let categoryRepo = CategoryRepository(sourceRepository: sourceRepo, preferences: categoryPrefs)
        let groups = try await categoryRepo.getCategories(sourceId: "eh")
        let entry = try #require(groups.first?.items.first)
        let categoryVM = CategoryListViewModel(
            entry: entry,
            categoryRepository: categoryRepo,
            preferences: categoryPrefs
        )
        await categoryVM.loadFilters()
        #expect(await categoryVM.filters.count == 1)
        #expect(await categoryVM.filterValues["language"] == .string("chinese"))

        // Updating from Category syncs back to Search.
        await categoryVM.applyFilters(["language": .string("none")])
        await searchVM.refreshSharedFilters()
        #expect(await searchVM.filterValues["language"] == .string("none"))
    }

    @Test("Dynamic getListFilters populate default values before first getList call (JM weekly)")
    func dynamicListFilterDefaultsPopulated() async throws {
        let root = try makeTempDir("dynamic-filters")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let receivedFilters = LockedRecorder<[String: JSONValue]>()
        let descriptor: JSONValue = .object([
            "methods": .array(["getComic", "getChapter", "resolveImage", "getList", "getListFilters"].map { .string($0) }),
            "readingMode": .string("chapters"),
            "pagination": .string("page"),
            "explore": .array([
                .object(["id": .string("weekly"), "title": .string("每周必看"), "target": .object(["kind": .string("weekly")])]),
            ]),
        ])
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["jm": descriptor],
            handlers: [
                "jm": { method, args in
                    switch method {
                    case "getListFilters":
                        return .array([
                            .object([
                                "key": .string("id"),
                                "type": .string("dropdown"),
                                "label": .string("期数"),
                                "default": .string("100"),
                                "options": .array([.object(["value": .string("100"), "label": .string("第100期")])]),
                            ]),
                            .object([
                                "key": .string("type"),
                                "type": .string("dropdown"),
                                "label": .string("类型"),
                                "default": .string("manga"),
                                "options": .array([.object(["value": .string("manga"), "label": .string("日漫")])]),
                            ]),
                        ])
                    case "getList":
                        let filters = args.objectValue?["filters"]?.objectValue ?? [:]
                        receivedFilters.append(filters)
                        return .object(["items": .array([]), "totalPages": .int(1)])
                    default:
                        return .null
                    }
                }
            ]
        )
        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "jm", name: "JM"))

        let explorePrefs = ExplorePreferences(store: prefs)
        let exploreVM = ExploreViewModel(
            exploreRepository: ExploreRepository(sourceRepository: sourceRepo, preferences: explorePrefs),
            preferences: explorePrefs
        )
        await exploreVM.loadEntries()
        await exploreVM.loadFilters()
        await exploreVM.loadPage()

        let sent = try #require(receivedFilters.snapshot().first)
        #expect(sent["id"] == .string("100"))
        #expect(sent["type"] == .string("manga"))
    }

    @Test("Dynamic getSearchFilters populate defaults and keep overrides session-scoped")
    func dynamicSearchFilterDefaultsAndSessionScope() async throws {
        let root = try makeTempDir("dynamic-search-filters")
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try InMemoryOhoDatabase()
        let prefs = InMemoryPreferencesStore()
        let receivedFilters = LockedRecorder<[String: JSONValue]>()
        let descriptor: JSONValue = .object([
            "methods": .array(["getComic", "getGallery", "resolveImage", "search", "getSearchFilters"].map { .string($0) }),
            "readingMode": .string("gallery"),
            "filterScope": .string("page"),
            "pagination": .string("page"),
        ])
        let registry = SourceRegistry(sourcesStore: db.sources, snapshotsStore: db.snapshots)
        let factory = ScriptedJSRuntimeFactory(
            descriptors: ["eh": descriptor],
            handlers: [
                "eh": { method, args in
                    switch method {
                    case "getSearchFilters":
                        return .array([
                            .object([
                                "key": .string("language"),
                                "type": .string("dropdown"),
                                "label": .string("语言"),
                                "default": .string("chinese"),
                                "options": .array([
                                    .object(["value": .string("none"), "label": .string("不限")]),
                                    .object(["value": .string("chinese"), "label": .string("中文")]),
                                ]),
                            ]),
                            .object([
                                "key": .string("bypassSiteFilters"),
                                "type": .string("multiselect"),
                                "label": .string("忽略站点过滤"),
                                "default": .array([]),
                                "options": .array([
                                    .object(["value": .string("tags"), "label": .string("标签过滤")]),
                                ]),
                            ]),
                        ])
                    case "search":
                        let filters = args.objectValue?["filters"]?.objectValue ?? [:]
                        receivedFilters.append(filters)
                        return .object(["items": .array([]), "totalPages": .int(1)])
                    default:
                        return .null
                    }
                }
            ]
        )
        let sourceRepo = SourceRepository(
            rootDirectory: root.appendingPathComponent("sources"),
            registry: registry,
            runtimeFactory: factory
        )
        try await sourceRepo.install(scriptData: makeScriptData(id: "eh", name: "EH"))

        let searchPrefs = SearchPreferences(store: prefs)
        let searchRepo = SearchRepository(
            sourceRepository: sourceRepo,
            preferences: searchPrefs,
            filterPreferences: SearchFilterPreferences(store: prefs),
            tagTranslationRepository: TagTranslationRepository(
                preferencesStore: prefs,
                cacheFileURL: root.appendingPathComponent("tags.json")
            )
        )

        let firstVM = SearchViewModel(searchRepository: searchRepo)
        await firstVM.loadSources()
        let initialValues = await firstVM.filterValues
        #expect(initialValues["language"] == JSONValue.string("chinese"))
        #expect(initialValues["bypassSiteFilters"] == JSONValue.array([]))

        await firstVM.setFilterValues([
            "language": .string("none"),
            "bypassSiteFilters": .array([.string("tags")]),
        ])
        await firstVM.search("test", recordHistory: false)
        let firstSent = try #require(receivedFilters.snapshot().first)
        #expect(firstSent["language"] == JSONValue.string("none"))
        #expect(firstSent["bypassSiteFilters"] == JSONValue.array([.string("tags")]))

        // Opening a new SearchViewModel resets to configured defaults instead of persisting overrides.
        let secondVM = SearchViewModel(searchRepository: searchRepo)
        await secondVM.loadSources()
        let resetValues = await secondVM.filterValues
        #expect(resetValues["language"] == JSONValue.string("chinese"))
        #expect(resetValues["bypassSiteFilters"] == JSONValue.array([]))
    }
}

private final class LockedRecorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [T] = []
    func append(_ value: T) {
        lock.lock()
        defer { lock.unlock() }
        values.append(value)
    }
    func snapshot() -> [T] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}
