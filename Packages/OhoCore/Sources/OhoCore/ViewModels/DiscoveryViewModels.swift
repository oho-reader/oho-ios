import Foundation

// MARK: - ExploreViewModel

/// Presentation state and actions for the Explore discovery screen.
public actor ExploreViewModel {
    public let exploreRepository: ExploreRepository
    public let preferences: ExplorePreferences

    public private(set) var entries: [SourceExplore] = []
    public private(set) var selectedKey: String?
    public private(set) var homeSections: [String: [ExploreSection]] = [:]
    public private(set) var pages: [String: [ComicSummary]] = [:]
    public private(set) var pagination: [String: PaginationCursorState] = [:]
    public private(set) var filters: [String: [SearchFilter]] = [:]
    public private(set) var filterValues: [String: [String: JSONValue]] = [:]
    public private(set) var isLocalSearchFilterEnabled: Bool = true
    public private(set) var isLoading: Bool = false
    public private(set) var error: String?

    public init(exploreRepository: ExploreRepository, preferences: ExplorePreferences? = nil) {
        self.exploreRepository = exploreRepository
        self.preferences = preferences ?? exploreRepository.preferences
    }

    public var selectedEntry: SourceExplore? {
        guard let selectedKey else { return nil }
        return entries.first { $0.key == selectedKey }
    }

    public var currentSections: [ExploreSection] {
        guard let selectedKey else { return [] }
        return homeSections[selectedKey] ?? []
    }

    public var currentItems: [ComicSummary] {
        guard let selectedKey else { return [] }
        return pages[selectedKey] ?? []
    }

    public var currentPagination: PaginationCursorState {
        guard let selectedKey else { return PaginationCursorState() }
        return pagination[selectedKey] ?? PaginationCursorState()
    }

    public var currentFilters: [SearchFilter] {
        guard let selectedKey else { return [] }
        return filters[selectedKey] ?? []
    }

    public var currentFilterValues: [String: JSONValue] {
        guard let selectedKey else { return [:] }
        return filterValues[selectedKey] ?? [:]
    }

    public func loadEntries() async {
        isLoading = true
        error = nil
        do {
            let loaded = try await exploreRepository.entries()
            entries = loaded
            let prefState = await preferences.load()
            for entry in loaded {
                if filterValues[entry.key] == nil {
                    let saved = prefState.filters[entry.key] ?? entry.filters
                    filterValues[entry.key] = saved
                }
            }
            if let current = selectedKey, loaded.contains(where: { $0.key == current }) {
                selectedKey = current
            } else {
                selectedKey = loaded.first?.key
            }
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func selectTab(_ key: String) async {
        guard entries.contains(where: { $0.key == key }) else { return }
        selectedKey = key
        error = nil
    }

    public func setLocalSearchFilterEnabled(_ enabled: Bool) {
        isLocalSearchFilterEnabled = enabled
    }

    public func loadFilters(for key: String? = nil) async {
        guard let entry = resolveEntry(for: key) else { return }
        do {
            let loaded = try await exploreRepository.getFilters(entry: entry)
            filters[entry.key] = loaded
            if filterValues[entry.key] == nil {
                filterValues[entry.key] = entry.filters
            }
        } catch {
            self.error = "\(error)"
        }
    }

    public func setFilterValues(_ values: [String: JSONValue], for key: String? = nil) async {
        guard let entry = resolveEntry(for: key) else { return }
        filterValues[entry.key] = values
        try? await preferences.setFilters(values, for: entry.key)
    }

    public func loadHome(for key: String? = nil, forceRefresh: Bool = false) async {
        guard let entry = resolveEntry(for: key) else { return }
        isLoading = true
        error = nil
        do {
            let sections = try await exploreRepository.getHome(entry: entry, forceRefresh: forceRefresh)
            homeSections[entry.key] = sections
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func loadPage(
        for key: String? = nil,
        navigation: ListNavigation = ListNavigation(),
        forceRefresh: Bool = false
    ) async {
        guard let entry = resolveEntry(for: key) else { return }
        var state = pagination[entry.key] ?? PaginationCursorState(pagination: entry.pagination)
        let targetPage = navigation.page ?? 1
        state.beginLoad(reset: true)
        pagination[entry.key] = state
        error = nil

        do {
            let activeFilters = filterValues[entry.key] ?? entry.filters
            let result = try await exploreRepository.getPage(
                entry: entry,
                navigation: navigation,
                filters: activeFilters,
                forceRefresh: forceRefresh
            )
            pages[entry.key] = result.items
            state.finishLoad(
                page: targetPage,
                nextCursor: result.nextCursor,
                prevCursor: result.prevCursor,
                totalPages: result.totalPages,
                hasMore: result.pagination == "cursor"
                    ? result.nextCursor != nil
                    : (result.totalPages.map { targetPage < $0 } ?? !result.singlePage && !result.items.isEmpty),
                pagination: result.pagination,
                position: result.position,
                seek: result.seek
            )
            pagination[entry.key] = state
        } catch {
            let message = "\(error)"
            state.fail(message)
            pagination[entry.key] = state
            self.error = message
        }
    }

    public func nextPage() async {
        guard let entry = selectedEntry else { return }
        let state = pagination[entry.key] ?? PaginationCursorState(pagination: entry.pagination)
        if state.pagination == "cursor" {
            guard let cursor = state.nextCursor else { return }
            await loadPage(for: entry.key, navigation: .cursor(cursor))
        } else {
            guard state.hasMore else { return }
            await loadPage(for: entry.key, navigation: ListNavigation(page: state.page + 1))
        }
    }

    public func previousPage() async {
        guard let entry = selectedEntry else { return }
        let state = pagination[entry.key] ?? PaginationCursorState(pagination: entry.pagination)
        if state.pagination == "cursor" {
            guard let cursor = state.prevCursor else { return }
            await loadPage(for: entry.key, navigation: .cursor(cursor))
        } else {
            guard state.page > 1 else { return }
            await loadPage(for: entry.key, navigation: ListNavigation(page: state.page - 1))
        }
    }

    public func jumpToPage(_ page: Int) async {
        guard let entry = selectedEntry, page >= 1 else { return }
        let state = pagination[entry.key] ?? PaginationCursorState(pagination: entry.pagination)
        let target = state.totalPages.map { min(page, max(1, $0)) } ?? page
        await loadPage(for: entry.key, navigation: ListNavigation(page: target))
    }

    public func seek(_ request: ComicSeekRequest) async {
        guard let entry = selectedEntry else { return }
        await loadPage(for: entry.key, navigation: .seek(request))
    }

    private func resolveEntry(for key: String?) -> SourceExplore? {
        let targetKey = key ?? selectedKey
        guard let targetKey else { return nil }
        return entries.first { $0.key == targetKey }
    }
}

// MARK: - CategoryViewModel

/// Presentation state and actions for browsing category sources and groups.
public actor CategoryViewModel {
    public let categoryRepository: CategoryRepository

    public private(set) var sources: [CategorySource] = []
    public private(set) var selectedSourceId: String?
    public private(set) var groupsBySource: [String: [CategoryGroup]] = [:]
    public private(set) var isLoading: Bool = false
    public private(set) var error: String?

    public init(categoryRepository: CategoryRepository) {
        self.categoryRepository = categoryRepository
    }

    public var selectedSource: CategorySource? {
        guard let selectedSourceId else { return nil }
        return sources.first { $0.id == selectedSourceId }
    }

    public var currentGroups: [CategoryGroup] {
        guard let selectedSourceId else { return [] }
        return groupsBySource[selectedSourceId] ?? []
    }

    public func loadSources() async {
        isLoading = true
        error = nil
        do {
            let loaded = try await categoryRepository.sources()
            sources = loaded
            let savedId = await categoryRepository.selectedSourceId()
            if let savedId, loaded.contains(where: { $0.id == savedId }) {
                selectedSourceId = savedId
            } else if let current = selectedSourceId, loaded.contains(where: { $0.id == current }) {
                selectedSourceId = current
            } else {
                selectedSourceId = loaded.first?.id
            }
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func selectSource(_ sourceId: String) async {
        guard sources.contains(where: { $0.id == sourceId }) else { return }
        selectedSourceId = sourceId
        try? await categoryRepository.select(sourceId: sourceId)
        error = nil
    }

    public func loadCategories(for sourceId: String? = nil) async {
        guard let targetId = sourceId ?? selectedSourceId else { return }
        isLoading = true
        error = nil
        do {
            let groups = try await categoryRepository.getCategories(sourceId: targetId)
            groupsBySource[targetId] = groups
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }
}

// MARK: - CategoryListViewModel

/// Presentation state and actions for a paginated comic list within a single category entry.
public actor CategoryListViewModel {
    public let entry: CategoryEntry
    public let categoryRepository: CategoryRepository
    public let preferences: CategoryPreferences

    public private(set) var items: [ComicSummary] = []
    public private(set) var filters: [SearchFilter] = []
    public private(set) var filterValues: [String: JSONValue] = [:]
    public private(set) var pagination: PaginationCursorState
    public private(set) var error: String?

    public init(
        entry: CategoryEntry,
        categoryRepository: CategoryRepository,
        preferences: CategoryPreferences? = nil
    ) {
        self.entry = entry
        self.categoryRepository = categoryRepository
        self.preferences = preferences ?? categoryRepository.preferences
        self.pagination = PaginationCursorState(pagination: entry.source.pagination)
    }

    public func loadFilters() async {
        do {
            filters = try await categoryRepository.getFilters(entry: entry)
            let saved = await preferences.filters(for: entry.source.id)
            if filterValues.isEmpty && !saved.isEmpty {
                filterValues = saved
            }
        } catch {
            self.error = "\(error)"
        }
    }

    public func refresh() async {
        await loadPage(navigation: ListNavigation(page: 1), forceRefresh: true)
    }

    public func applyFilters(_ values: [String: JSONValue]) async {
        filterValues = values
        try? await preferences.setFilters(values, for: entry.source.id)
        await loadPage(navigation: ListNavigation(page: 1), forceRefresh: true)
    }

    public func loadPage(navigation: ListNavigation = ListNavigation(), forceRefresh: Bool = false) async {
        let targetPage = navigation.page ?? 1
        pagination.beginLoad(reset: true)
        error = nil
        do {
            let result = try await categoryRepository.getPage(
                entry: entry,
                navigation: navigation,
                filters: filterValues,
                forceRefresh: forceRefresh
            )
            items = result.items
            pagination.finishLoad(
                page: targetPage,
                nextCursor: result.nextCursor,
                prevCursor: result.prevCursor,
                totalPages: result.totalPages,
                hasMore: result.pagination == "cursor"
                    ? result.nextCursor != nil
                    : (result.totalPages.map { targetPage < $0 } ?? !result.singlePage && !result.items.isEmpty),
                pagination: result.pagination,
                position: result.position,
                seek: result.seek
            )
        } catch {
            let message = "\(error)"
            pagination.fail(message)
            self.error = message
        }
    }

    public func nextPage() async {
        if pagination.pagination == "cursor" {
            guard let cursor = pagination.nextCursor else { return }
            await loadPage(navigation: .cursor(cursor))
        } else {
            guard pagination.hasMore else { return }
            await loadPage(navigation: ListNavigation(page: pagination.page + 1))
        }
    }

    public func previousPage() async {
        if pagination.pagination == "cursor" {
            guard let cursor = pagination.prevCursor else { return }
            await loadPage(navigation: .cursor(cursor))
        } else {
            guard pagination.page > 1 else { return }
            await loadPage(navigation: ListNavigation(page: pagination.page - 1))
        }
    }

    public func jumpToPage(_ page: Int) async {
        guard page >= 1 else { return }
        let target = pagination.totalPages.map { min(page, max(1, $0)) } ?? page
        await loadPage(navigation: ListNavigation(page: target))
    }

    public func seek(_ request: ComicSeekRequest) async {
        await loadPage(navigation: .seek(request))
    }
}

// MARK: - SearchViewModel

/// Presentation state and actions for comic search, history, tag autocomplete, and direct input lookup.
public actor SearchViewModel {
    public let searchRepository: SearchRepository
    public let comicRepository: ComicRepository?

    public private(set) var query: String = ""
    public private(set) var sources: [SearchSource] = []
    public private(set) var selectedSourceId: String?
    public private(set) var filterValues: [String: JSONValue] = [:]
    public private(set) var applyLocalFilters: Bool = true
    public private(set) var history: [String] = []
    public private(set) var suggestions: [TagSuggestion] = []
    public private(set) var inputSuggestions: [ComicInputSuggestion] = []
    public private(set) var results: [ComicSummary] = []
    public private(set) var pagination: PaginationCursorState = PaginationCursorState()
    public private(set) var error: String?

    public init(searchRepository: SearchRepository, comicRepository: ComicRepository? = nil) {
        self.searchRepository = searchRepository
        self.comicRepository = comicRepository
    }

    public var selectedSource: SearchSource? {
        guard let selectedSourceId else { return nil }
        return sources.first { $0.id == selectedSourceId }
    }

    public func loadSources() async {
        error = nil
        do {
            let loaded = try await searchRepository.sources()
            sources = loaded
            let prefState = await searchRepository.preferences.load()
            if let savedId = prefState.selectedSourceId, loaded.contains(where: { $0.id == savedId }) {
                selectedSourceId = savedId
            } else if let current = selectedSourceId, loaded.contains(where: { $0.id == current }) {
                selectedSourceId = current
            } else {
                selectedSourceId = loaded.first?.id
            }
            if let selectedSourceId {
                filterValues = prefState.filters[selectedSourceId] ?? [:]
                if let source = loaded.first(where: { $0.id == selectedSourceId }) {
                    pagination.pagination = source.pagination
                }
            }
        } catch {
            self.error = "\(error)"
        }
    }

    public func selectSource(_ sourceId: String) async {
        guard let source = sources.first(where: { $0.id == sourceId }) else { return }
        selectedSourceId = sourceId
        let prefState = await searchRepository.preferences.load()
        filterValues = prefState.filters[sourceId] ?? [:]
        pagination = PaginationCursorState(pagination: source.pagination)
        try? await searchRepository.preferences.selectSource(sourceId)
    }

    public func setQuery(_ value: String) {
        query = value
    }

    public func setFilterValues(_ values: [String: JSONValue]) async {
        filterValues = values
        if let selectedSourceId {
            try? await searchRepository.preferences.setFilters(for: selectedSourceId, values: values)
        }
    }

    public func setApplyLocalFilters(_ enabled: Bool) {
        applyLocalFilters = enabled
    }

    public func loadHistory() async {
        history = await searchRepository.history()
    }

    public func removeHistory(_ query: String) async {
        try? await searchRepository.removeHistory(query)
        history = await searchRepository.history()
    }

    public func clearHistory() async {
        try? await searchRepository.clearHistory()
        history = []
    }

    public func updateSuggestions(for input: String, limit: Int = 200) async {
        query = input
        suggestions = await searchRepository.tagSuggestions(query: input, limit: limit)
    }

    public func formatTagQuery(for suggestion: TagSuggestion, exclude: Bool = false) async throws -> String {
        guard let sourceId = selectedSourceId else {
            throw SourceException(code: "notFound", message: "漫画源已更改或不可用")
        }
        var formatted = try await searchRepository.tagQuery(
            sourceId: sourceId,
            namespace: suggestion.namespace,
            name: suggestion.name
        )
        if exclude || suggestion.excluded {
            formatted = "-\(formatted)"
        }
        return formatted
    }

    @discardableResult
    public func resolveInput(_ input: String) async -> [ComicInputSuggestion] {
        guard let comicRepository else {
            inputSuggestions = []
            return []
        }
        do {
            let resolved = try await comicRepository.resolveInput(input, sourceId: selectedSourceId)
            inputSuggestions = resolved
            return resolved
        } catch {
            self.error = "\(error)"
            inputSuggestions = []
            return []
        }
    }

    public func search(_ newQuery: String? = nil, recordHistory: Bool = true) async {
        if let newQuery {
            query = newQuery
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sourceId = selectedSourceId else {
            return
        }
        if recordHistory {
            try? await searchRepository.addHistory(trimmed)
            history = await searchRepository.history()
        }
        await loadPage(sourceId: sourceId, query: trimmed, navigation: ListNavigation(page: 1))
    }

    public func nextPage() async {
        guard let sourceId = selectedSourceId else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if pagination.pagination == "cursor" {
            guard let cursor = pagination.nextCursor else { return }
            await loadPage(sourceId: sourceId, query: trimmed, navigation: .cursor(cursor))
        } else {
            guard pagination.hasMore else { return }
            await loadPage(sourceId: sourceId, query: trimmed, navigation: ListNavigation(page: pagination.page + 1))
        }
    }

    public func previousPage() async {
        guard let sourceId = selectedSourceId else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if pagination.pagination == "cursor" {
            guard let cursor = pagination.prevCursor else { return }
            await loadPage(sourceId: sourceId, query: trimmed, navigation: .cursor(cursor))
        } else {
            guard pagination.page > 1 else { return }
            await loadPage(sourceId: sourceId, query: trimmed, navigation: ListNavigation(page: pagination.page - 1))
        }
    }

    public func jumpToPage(_ page: Int) async {
        guard let sourceId = selectedSourceId, page >= 1 else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let target = pagination.totalPages.map { min(page, max(1, $0)) } ?? page
        await loadPage(sourceId: sourceId, query: trimmed, navigation: ListNavigation(page: target))
    }

    public func seek(_ request: ComicSeekRequest) async {
        guard let sourceId = selectedSourceId else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await loadPage(sourceId: sourceId, query: trimmed, navigation: .seek(request))
    }

    private func loadPage(sourceId: String, query: String, navigation: ListNavigation) async {
        let targetPage = navigation.page ?? 1
        pagination.beginLoad(reset: true)
        error = nil
        do {
            let page = try await searchRepository.getPage(
                sourceId: sourceId,
                query: query,
                navigation: navigation,
                filters: filterValues,
                applyLocalFilters: applyLocalFilters
            )
            results = page.items
            pagination.finishLoad(
                page: targetPage,
                nextCursor: page.nextCursor,
                prevCursor: page.prevCursor,
                totalPages: page.totalPages,
                hasMore: page.pagination == "cursor"
                    ? page.nextCursor != nil
                    : (page.totalPages.map { targetPage < $0 } ?? !page.singlePage && !page.items.isEmpty),
                pagination: page.pagination,
                position: page.position,
                seek: page.seek
            )
        } catch {
            let message = "\(error)"
            pagination.fail(message)
            self.error = message
        }
    }
}

// MARK: - NetworkFavoritesViewModel

/// Presentation state and actions for managing remote source-owned favorites.
public actor NetworkFavoritesViewModel {
    public let sourceRepository: SourceRepository
    public let sourceFavoritesRepository: SourceFavoritesRepository
    public let favoritesRepository: FavoritesRepository

    public private(set) var sources: [InstalledSource] = []
    public private(set) var selectedSourceId: String?
    public private(set) var folders: [NetworkFavoriteFolder] = []
    public private(set) var selectedFolderId: String?
    public private(set) var items: [NetworkFavoriteComic] = []
    public private(set) var pagination: PaginationCursorState = PaginationCursorState()
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var isLoading: Bool = false
    public private(set) var error: String?

    public init(
        sourceRepository: SourceRepository,
        sourceFavoritesRepository: SourceFavoritesRepository,
        favoritesRepository: FavoritesRepository
    ) {
        self.sourceRepository = sourceRepository
        self.sourceFavoritesRepository = sourceFavoritesRepository
        self.favoritesRepository = favoritesRepository
    }

    public func loadSources() async {
        isLoading = true
        error = nil
        do {
            let installed = try await sourceRepository.listInstalled()
            var supported: [InstalledSource] = []
            for source in installed where source.enabled && source.error == nil {
                guard let instance = try? await sourceRepository.load(sourceId: source.manifest.id),
                    await instance.supports(.getFavoriteFolders)
                else {
                    continue
                }
                supported.append(source)
            }
            sources = supported
            if let current = selectedSourceId, supported.contains(where: { $0.manifest.id == current }) {
                selectedSourceId = current
            } else {
                selectedSourceId = supported.first?.manifest.id
            }
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func selectSource(_ sourceId: String) async {
        guard sources.contains(where: { $0.manifest.id == sourceId }) else { return }
        selectedSourceId = sourceId
        selectedFolderId = nil
        folders = []
        items = []
        selection.clear()
        pagination.reset()
        error = nil
    }

    public func loadFolders() async {
        guard let sourceId = selectedSourceId else { return }
        isLoading = true
        error = nil
        do {
            let loaded = try await sourceFavoritesRepository.folders(sourceId: sourceId)
            folders = loaded
            if let current = selectedFolderId, loaded.contains(where: { $0.id == current }) {
                selectedFolderId = current
            } else {
                selectedFolderId = loaded.first?.id
            }
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func selectFolder(_ folderId: String?) async {
        selectedFolderId = folderId
        items = []
        selection.clear()
        pagination.reset()
    }

    public func loadPage(navigation: ListNavigation = ListNavigation()) async {
        guard let sourceId = selectedSourceId else { return }
        let targetPage = navigation.page ?? 1
        pagination.beginLoad(reset: true)
        error = nil
        do {
            let page = try await sourceFavoritesRepository.page(
                sourceId: sourceId,
                folderId: selectedFolderId,
                navigation: navigation
            )
            items = page.items
            pagination.finishLoad(
                page: targetPage,
                nextCursor: page.nextCursor,
                prevCursor: page.prevCursor,
                totalPages: page.totalPages,
                hasMore: page.pagination == "cursor"
                    ? page.nextCursor != nil
                    : (page.totalPages.map { targetPage < $0 } ?? !page.items.isEmpty),
                pagination: page.pagination,
                position: page.position,
                seek: page.seek
            )
        } catch {
            let message = "\(error)"
            pagination.fail(message)
            self.error = message
        }
    }

    public func nextPage() async {
        if pagination.pagination == "cursor" {
            guard let cursor = pagination.nextCursor else { return }
            await loadPage(navigation: .cursor(cursor))
        } else {
            guard pagination.hasMore else { return }
            await loadPage(navigation: ListNavigation(page: pagination.page + 1))
        }
    }

    public func previousPage() async {
        if pagination.pagination == "cursor" {
            guard let cursor = pagination.prevCursor else { return }
            await loadPage(navigation: .cursor(cursor))
        } else {
            guard pagination.page > 1 else { return }
            await loadPage(navigation: ListNavigation(page: pagination.page - 1))
        }
    }

    public func jumpToPage(_ page: Int) async {
        guard page >= 1 else { return }
        let target = pagination.totalPages.map { min(page, max(1, $0)) } ?? page
        await loadPage(navigation: ListNavigation(page: target))
    }

    @discardableResult
    public func createFolder(name: String) async throws -> NetworkFavoriteFolder {
        guard let sourceId = selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        let folder = try await sourceFavoritesRepository.create(sourceId: sourceId, name: name)
        folders.append(folder)
        return folder
    }

    public func renameFolder(folderId: String, name: String) async throws {
        guard let sourceId = selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.rename(sourceId: sourceId, folderId: folderId, name: name)
        if let index = folders.firstIndex(where: { $0.id == folderId }) {
            let existing = folders[index]
            folders[index] = NetworkFavoriteFolder(
                id: existing.id,
                name: name,
                count: existing.count,
                capabilities: existing.capabilities
            )
        }
    }

    public func deleteFolder(folderId: String) async throws {
        guard let sourceId = selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.delete(sourceId: sourceId, folderId: folderId)
        folders.removeAll { $0.id == folderId }
        if selectedFolderId == folderId {
            selectedFolderId = folders.first?.id
            items = []
        }
    }

    public func add(comicId: String, folderId: String? = nil) async throws {
        guard let sourceId = selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.add(
            sourceId: sourceId, comicId: comicId, folderId: folderId ?? selectedFolderId)
    }

    public func remove(comicId: String, folderId: String? = nil) async throws {
        guard let sourceId = selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.remove(
            sourceId: sourceId,
            comicId: comicId,
            folderId: folderId ?? selectedFolderId
        )
        items.removeAll { $0.summary.id == comicId }
    }

    public func removeEntries(favoriteIds: [String], folderId: String? = nil) async throws {
        guard let sourceId = selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.removeEntries(
            sourceId: sourceId,
            favoriteIds: favoriteIds,
            folderId: folderId ?? selectedFolderId
        )
        let removed = Set(favoriteIds)
        items.removeAll { removed.contains($0.favoriteId) }
        selection.selected.subtract(removed)
        if selection.isEmpty {
            selection.isActive = false
        }
    }

    @discardableResult
    public func copyFolderToLocal(targetListId: Int? = nil, newListName: String? = nil) async throws -> Int {
        guard let sourceId = selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        let all = try await sourceFavoritesRepository.allComics(sourceId: sourceId, folderId: selectedFolderId)
        return try await favoritesRepository.copyToLocal(
            comics: all.map(\.summary),
            targetListId: targetListId,
            newListName: newListName
        )
    }

    @discardableResult
    public func copySelectionToLocal(targetListId: Int? = nil, newListName: String? = nil) async throws -> Int {
        let selectedItems = items.filter { selection.contains($0.favoriteId) }
        let listId = try await favoritesRepository.copyToLocal(
            comics: selectedItems.map(\.summary),
            targetListId: targetListId,
            newListName: newListName
        )
        selection.clear()
        return listId
    }

    public func toggleSelection(_ favoriteId: String) {
        selection.toggle(favoriteId)
    }

    public func selectAll() {
        selection.selectAll(items.map(\.favoriteId))
    }

    public func clearSelection() {
        selection.clear()
    }
}

// MARK: - FavoriteSelectionViewModel

/// Segmented local vs network favorite folder selector for a single comic.
public actor FavoriteSelectionViewModel {
    public enum Segment: String, Sendable, CaseIterable {
        case local
        case network
    }

    public let comic: ComicSummary
    public let favoritesRepository: FavoritesRepository
    public let sourceFavoritesRepository: SourceFavoritesRepository?
    public let sourceRepository: SourceRepository?

    public private(set) var segment: Segment = .local
    public private(set) var localLists: [FavoriteList] = []
    public private(set) var selectedLocalListIds: Set<Int> = []
    public private(set) var networkFolders: [NetworkFavoriteFolder] = []
    public private(set) var selectedNetworkFolderIds: Set<String> = []
    public private(set) var supportsNetworkFolders: Bool = false
    public private(set) var isLoading: Bool = false
    public private(set) var isSaving: Bool = false
    public private(set) var error: String?

    public init(
        comic: ComicSummary,
        favoritesRepository: FavoritesRepository,
        sourceFavoritesRepository: SourceFavoritesRepository? = nil,
        sourceRepository: SourceRepository? = nil
    ) {
        self.comic = comic
        self.favoritesRepository = favoritesRepository
        self.sourceFavoritesRepository = sourceFavoritesRepository
        self.sourceRepository = sourceRepository
    }

    public func setSegment(_ segment: Segment) {
        self.segment = segment
    }

    public func load() async {
        isLoading = true
        error = nil
        do {
            let snapshot = try await favoritesRepository.load()
            localLists = snapshot.lists
            let targetKey = comic.identity.key
            selectedLocalListIds = Set(
                snapshot.memberships
                    .filter { $0.identity.key == targetKey }
                    .map(\.listId)
            )

            if comic.sourceId != "local",
                let sourceFavoritesRepository,
                let sourceRepository,
                let instance = try? await sourceRepository.load(sourceId: comic.sourceId),
                await instance.supports(.getFavoriteFolders)
            {
                supportsNetworkFolders = true
                networkFolders = (try? await sourceFavoritesRepository.folders(sourceId: comic.sourceId)) ?? []
                if await instance.supports(.getFavoriteStates) {
                    let states =
                        (try? await sourceFavoritesRepository.states(
                            sourceId: comic.sourceId,
                            comicIds: [comic.id]
                        )) ?? []
                    if let folderIds = states.first?.folderIds {
                        selectedNetworkFolderIds = Set(folderIds)
                    }
                }
            } else {
                supportsNetworkFolders = false
                networkFolders = []
                selectedNetworkFolderIds = []
            }
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func toggleLocalList(_ listId: Int) {
        if selectedLocalListIds.contains(listId) {
            selectedLocalListIds.remove(listId)
        } else {
            selectedLocalListIds.insert(listId)
        }
    }

    public func toggleNetworkFolder(_ folderId: String) {
        if selectedNetworkFolderIds.contains(folderId) {
            selectedNetworkFolderIds.remove(folderId)
        } else {
            selectedNetworkFolderIds.insert(folderId)
        }
    }

    @discardableResult
    public func createLocalList(name: String) async throws -> FavoriteList {
        let id = try await favoritesRepository.createList(name: name)
        let list = FavoriteList(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        localLists.append(list)
        selectedLocalListIds.insert(id)
        return list
    }

    @discardableResult
    public func createNetworkFolder(name: String) async throws -> NetworkFavoriteFolder {
        guard let sourceFavoritesRepository, comic.sourceId != "local" else {
            throw LibraryValidationError("当前来源不支持网络收藏夹")
        }
        let folder = try await sourceFavoritesRepository.create(sourceId: comic.sourceId, name: name)
        networkFolders.append(folder)
        selectedNetworkFolderIds.insert(folder.id)
        return folder
    }

    public func save() async throws {
        isSaving = true
        error = nil
        defer { isSaving = false }
        do {
            let item = FavoriteItem(identity: comic.identity, title: comic.title, summary: comic)
            try await favoritesRepository.setLists(item, listIds: selectedLocalListIds)
            if supportsNetworkFolders, let sourceFavoritesRepository {
                _ = try await sourceFavoritesRepository.set(
                    sourceId: comic.sourceId,
                    comicId: comic.id,
                    isFavorited: !selectedNetworkFolderIds.isEmpty,
                    folderIds: Array(selectedNetworkFolderIds).sorted()
                )
            }
        } catch {
            self.error = "\(error)"
            throw error
        }
    }
}
