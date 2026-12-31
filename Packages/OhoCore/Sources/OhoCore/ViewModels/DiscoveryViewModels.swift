import Foundation

// MARK: - ExploreViewModel

/// Presentation state and actions for the Explore discovery screen.
public actor ExploreViewModel {
    public let exploreRepository: ExploreRepository
    public let preferences: ExplorePreferences
    public let filterPreferences: SearchFilterPreferences?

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

    private var filterRules: [SearchFilterRule] = []
    private var sourceDisplays: [String: SourceDisplay] = [:]

    public init(
        exploreRepository: ExploreRepository,
        preferences: ExplorePreferences? = nil,
        filterPreferences: SearchFilterPreferences? = nil
    ) {
        self.exploreRepository = exploreRepository
        self.preferences = preferences ?? exploreRepository.preferences
        self.filterPreferences = filterPreferences
    }

    public var selectedEntry: SourceExplore? {
        guard let selectedKey else { return nil }
        return entries.first { $0.key == selectedKey }
    }

    public var currentSections: [ExploreSection] {
        guard let selectedKey else { return [] }
        let raw = homeSections[selectedKey] ?? []
        guard isLocalSearchFilterEnabled, !filterRules.isEmpty else { return raw }
        return raw.map { section in
            ExploreSection(
                id: section.id,
                title: section.title,
                comics: section.comics.filter { !hides($0) },
                more: section.more
            )
        }
    }

    public var currentItems: [ComicSummary] {
        guard let selectedKey else { return [] }
        let raw = pages[selectedKey] ?? []
        guard isLocalSearchFilterEnabled, !filterRules.isEmpty else { return raw }
        return raw.filter { !hides($0) }
    }

    public var currentFilteredCount: Int {
        guard let selectedKey, !filterRules.isEmpty else { return 0 }
        if selectedEntry?.hasHome == true {
            return (homeSections[selectedKey] ?? [])
                .flatMap(\.comics)
                .filter { hides($0) }
                .count
        }
        return (pages[selectedKey] ?? []).filter { hides($0) }.count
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
                let entryGroups = (try? entry.filterGroups()) ?? []
                if filters[entry.key] == nil, !entryGroups.isEmpty {
                    filters[entry.key] = entryGroups
                }
                if let shared = await exploreRepository.sourceRepository.sharedFilters(
                    sourceId: entry.sourceId,
                    groups: entryGroups
                ) {
                    filterValues[entry.key] = shared
                } else if filterValues[entry.key] == nil {
                    let saved = prefState.filters[entry.key] ?? entry.filters
                    filterValues[entry.key] = normalizeFilterValues(saved, for: entryGroups)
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

    public func reloadFilterRules() async {
        if let filterPreferences {
            filterRules = await filterPreferences.loadRules()
        } else {
            filterRules = []
        }
    }

    private func hides(_ comic: ComicSummary) -> Bool {
        guard !filterRules.isEmpty else { return false }
        let display = sourceDisplays[comic.sourceId]
        return filterRules.contains { $0.matches(comic, display: display) }
    }

    private func cacheDisplay(for sourceId: String) async {
        if sourceDisplays[sourceId] == nil,
            let instance = try? await exploreRepository.sourceRepository.load(sourceId: sourceId)
        {
            sourceDisplays[sourceId] = instance.descriptor.display
        }
    }

    public func loadFilters(for key: String? = nil) async {
        guard let entry = resolveEntry(for: key) else { return }
        do {
            let loaded = try await exploreRepository.getFilters(entry: entry)
            filters[entry.key] = loaded
            if let shared = await exploreRepository.sourceRepository.sharedFilters(
                sourceId: entry.sourceId,
                groups: loaded
            ) {
                filterValues[entry.key] = shared
            } else {
                let saved = await preferences.filters(for: entry.key)
                let base = filterValues[entry.key] ?? (saved.isEmpty ? entry.filters : saved)
                filterValues[entry.key] = normalizeFilterValues(base, for: loaded)
            }
        } catch {
            self.error = "\(error)"
        }
    }

    public func setFilterValues(_ values: [String: JSONValue], for key: String? = nil) async {
        guard let entry = resolveEntry(for: key) else { return }
        let activeGroups = filters[entry.key] ?? (try? entry.filterGroups()) ?? []
        if await exploreRepository.sourceRepository.saveSharedFilters(
            sourceId: entry.sourceId,
            groups: activeGroups,
            values: values
        ) {
            let synced =
                await exploreRepository.sourceRepository.sharedFilters(
                    sourceId: entry.sourceId,
                    groups: activeGroups
                ) ?? values
            for sibling in entries where sibling.sourceId == entry.sourceId {
                filterValues[sibling.key] = synced
            }
            filterValues[entry.key] = synced
        } else {
            filterValues[entry.key] = values
            try? await preferences.setFilters(values, for: entry.key)
        }
    }

    public func loadHome(for key: String? = nil, forceRefresh: Bool = false) async {
        guard let entry = resolveEntry(for: key) else { return }
        isLoading = true
        error = nil
        await reloadFilterRules()
        await cacheDisplay(for: entry.sourceId)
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
        await reloadFilterRules()
        await cacheDisplay(for: entry.sourceId)

        do {
            let activeGroups = filters[entry.key] ?? (try? entry.filterGroups()) ?? []
            if let shared = await exploreRepository.sourceRepository.sharedFilters(
                sourceId: entry.sourceId,
                groups: activeGroups
            ) {
                filterValues[entry.key] = shared
            } else if !activeGroups.isEmpty {
                filterValues[entry.key] = normalizeFilterValues(
                    filterValues[entry.key] ?? entry.filters,
                    for: activeGroups
                )
            }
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
    public let filterPreferences: SearchFilterPreferences?

    public private(set) var rawItems: [ComicSummary] = []
    public private(set) var filters: [SearchFilter] = []
    public private(set) var filterValues: [String: JSONValue] = [:]
    public private(set) var isLocalSearchFilterEnabled: Bool = true
    public private(set) var pagination: PaginationCursorState
    public private(set) var error: String?

    private var filterRules: [SearchFilterRule] = []
    private var sourceDisplay: SourceDisplay?

    public init(
        entry: CategoryEntry,
        categoryRepository: CategoryRepository,
        preferences: CategoryPreferences? = nil,
        filterPreferences: SearchFilterPreferences? = nil
    ) {
        self.entry = entry
        self.categoryRepository = categoryRepository
        self.preferences = preferences ?? categoryRepository.preferences
        self.filterPreferences = filterPreferences
        self.pagination = PaginationCursorState(pagination: entry.source.pagination)
    }

    public var items: [ComicSummary] {
        guard isLocalSearchFilterEnabled, !filterRules.isEmpty else { return rawItems }
        return rawItems.filter { !hides($0) }
    }

    public var filteredCount: Int {
        guard !filterRules.isEmpty else { return 0 }
        return rawItems.filter { hides($0) }.count
    }

    public func setLocalSearchFilterEnabled(_ enabled: Bool) {
        isLocalSearchFilterEnabled = enabled
    }

    public func reloadFilterRules() async {
        if let filterPreferences {
            filterRules = await filterPreferences.loadRules()
        } else {
            filterRules = []
        }
    }

    private func hides(_ comic: ComicSummary) -> Bool {
        guard !filterRules.isEmpty else { return false }
        return filterRules.contains { $0.matches(comic, display: sourceDisplay) }
    }

    private func cacheDisplay() async {
        if sourceDisplay == nil,
            let instance = try? await categoryRepository.sourceRepository.load(sourceId: entry.source.id)
        {
            sourceDisplay = instance.descriptor.display
        }
    }

    public func loadFilters() async {
        do {
            filters = try await categoryRepository.getFilters(entry: entry)
            if let shared = await categoryRepository.sourceRepository.sharedFilters(
                sourceId: entry.source.id,
                groups: filters
            ) {
                filterValues = shared
            } else {
                let saved = await preferences.filters(for: entry.source.id)
                let base = filterValues.isEmpty ? saved : filterValues
                filterValues = normalizeFilterValues(base, for: filters)
            }
        } catch {
            self.error = "\(error)"
        }
    }

    public func refresh() async {
        await loadPage(navigation: ListNavigation(page: 1), forceRefresh: true)
    }

    public func applyFilters(_ values: [String: JSONValue]) async {
        if await categoryRepository.sourceRepository.saveSharedFilters(
            sourceId: entry.source.id,
            groups: filters,
            values: values
        ) {
            filterValues =
                await categoryRepository.sourceRepository.sharedFilters(
                    sourceId: entry.source.id,
                    groups: filters
                ) ?? values
        } else {
            filterValues = values
            try? await preferences.setFilters(values, for: entry.source.id)
        }
        await loadPage(navigation: ListNavigation(page: 1), forceRefresh: true)
    }

    public func loadPage(navigation: ListNavigation = ListNavigation(), forceRefresh: Bool = false) async {
        let targetPage = navigation.page ?? 1
        pagination.beginLoad(reset: true)
        error = nil
        await reloadFilterRules()
        await cacheDisplay()
        do {
            if let shared = await categoryRepository.sourceRepository.sharedFilters(
                sourceId: entry.source.id,
                groups: filters
            ) {
                filterValues = shared
            } else if !filters.isEmpty {
                filterValues = normalizeFilterValues(filterValues, for: filters)
            }
            let result = try await categoryRepository.getPage(
                entry: entry,
                navigation: navigation,
                filters: filterValues,
                forceRefresh: forceRefresh
            )
            rawItems = result.items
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
    public private(set) var savedFiltersBySource: [String: [String: JSONValue]] = [:]
    public private(set) var applyLocalFilters: Bool = true
    public private(set) var history: [String] = []
    public private(set) var suggestions: [TagSuggestion] = []
    public private(set) var inputSuggestions: [ComicInputSuggestion] = []
    public private(set) var rawResults: [ComicSummary] = []
    public private(set) var pagination: PaginationCursorState = PaginationCursorState()
    public private(set) var error: String?

    private var filterRules: [SearchFilterRule] = []
    private var sourceDisplays: [String: SourceDisplay] = [:]
    private var sessionDynamicFilters: [String: [String: JSONValue]] = [:]

    private static func defaultFilterValues(for groups: [SearchFilter]) -> [String: JSONValue] {
        var defaults: [String: JSONValue] = [:]
        for group in groups {
            if let value = group.defaultValue {
                defaults[group.key] = value
            }
        }
        return defaults
    }

    private func resolvedDynamicValues(for source: SearchSource) -> [String: JSONValue] {
        var merged = Self.defaultFilterValues(for: source.filters)
        if let overrides = sessionDynamicFilters[source.id] {
            for (k, v) in overrides {
                merged[k] = v
            }
        }
        return merged
    }

    public init(searchRepository: SearchRepository, comicRepository: ComicRepository? = nil) {
        self.searchRepository = searchRepository
        self.comicRepository = comicRepository
    }

    public var results: [ComicSummary] {
        guard applyLocalFilters, !filterRules.isEmpty else { return rawResults }
        return rawResults.filter { !hides($0) }
    }

    public var filteredCount: Int {
        guard !filterRules.isEmpty else { return 0 }
        return rawResults.filter { hides($0) }.count
    }

    public var selectedSource: SearchSource? {
        guard let selectedSourceId else { return nil }
        return sources.first { $0.id == selectedSourceId }
    }

    public func reloadFilterRules() async {
        filterRules = await searchRepository.filterPreferences.loadRules()
    }

    private func hides(_ comic: ComicSummary) -> Bool {
        guard !filterRules.isEmpty else { return false }
        let display = sourceDisplays[comic.sourceId]
        return filterRules.contains { $0.matches(comic, display: display) }
    }

    private func cacheDisplay(for sourceId: String) async {
        if sourceDisplays[sourceId] == nil,
            let instance = try? await searchRepository.sourceRepository.load(sourceId: sourceId)
        {
            sourceDisplays[sourceId] = instance.descriptor.display
        }
    }

    public func loadSources() async {
        error = nil
        await reloadFilterRules()
        do {
            let loaded = try await searchRepository.sources()
            sources = loaded
            let prefState = await searchRepository.preferences.load()
            var mergedFilters = prefState.filters
            for source in loaded {
                if let shared = await searchRepository.sourceRepository.sharedFilters(
                    sourceId: source.id,
                    groups: source.filters
                ) {
                    mergedFilters[source.id] = shared
                } else if source.dynamicFilters {
                    mergedFilters[source.id] = resolvedDynamicValues(for: source)
                }
            }
            savedFiltersBySource = mergedFilters
            if let savedId = prefState.selectedSourceId, loaded.contains(where: { $0.id == savedId }) {
                selectedSourceId = savedId
            } else if let current = selectedSourceId, loaded.contains(where: { $0.id == current }) {
                selectedSourceId = current
            } else {
                selectedSourceId = loaded.first?.id
            }
            if let selectedSourceId {
                filterValues = mergedFilters[selectedSourceId] ?? [:]
                if let source = loaded.first(where: { $0.id == selectedSourceId }) {
                    pagination.pagination = source.pagination
                }
            }
        } catch {
            self.error = "\(error)"
        }
    }

    public func refreshSharedFilters() async {
        for source in sources {
            if let shared = await searchRepository.sourceRepository.sharedFilters(
                sourceId: source.id,
                groups: source.filters
            ) {
                savedFiltersBySource[source.id] = shared
                if source.id == selectedSourceId {
                    filterValues = shared
                }
            }
        }
    }

    public func selectSource(_ sourceId: String) async {
        guard let source = sources.first(where: { $0.id == sourceId }) else { return }
        selectedSourceId = sourceId
        let prefState = await searchRepository.preferences.load()
        var mergedFilters = prefState.filters
        if let shared = await searchRepository.sourceRepository.sharedFilters(
            sourceId: sourceId,
            groups: source.filters
        ) {
            mergedFilters[sourceId] = shared
        } else if source.dynamicFilters {
            mergedFilters[sourceId] = resolvedDynamicValues(for: source)
        }
        savedFiltersBySource = mergedFilters
        filterValues = mergedFilters[sourceId] ?? [:]
        pagination = PaginationCursorState(pagination: source.pagination)
        try? await searchRepository.preferences.selectSource(sourceId)
    }

    public func setQuery(_ value: String) {
        query = value
    }

    public func setFilterValues(_ values: [String: JSONValue]) async {
        if let selectedSourceId {
            let source = sources.first(where: { $0.id == selectedSourceId })
            let groups = source?.filters ?? []
            if await searchRepository.sourceRepository.saveSharedFilters(
                sourceId: selectedSourceId,
                groups: groups,
                values: values
            ) {
                let synced =
                    await searchRepository.sourceRepository.sharedFilters(
                        sourceId: selectedSourceId,
                        groups: groups
                    ) ?? values
                filterValues = synced
                savedFiltersBySource[selectedSourceId] = synced
            } else if source?.dynamicFilters == true {
                sessionDynamicFilters[selectedSourceId] = values
                filterValues = values
                savedFiltersBySource[selectedSourceId] = values
            } else {
                filterValues = values
                savedFiltersBySource[selectedSourceId] = values
                try? await searchRepository.preferences.setFilters(for: selectedSourceId, values: values)
            }
        } else {
            filterValues = values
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
            let resolved = try await comicRepository.resolveInput(input, sourceId: nil)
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
        await reloadFilterRules()
        await cacheDisplay(for: sourceId)
        do {
            let page = try await searchRepository.getPage(
                sourceId: sourceId,
                query: query,
                navigation: navigation,
                filters: filterValues,
                applyLocalFilters: false
            )
            rawResults = page.items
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
    public struct State: Sendable, Equatable {
        public var sources: [InstalledSource]
        public var selectedSourceId: String?
        public var options: NetworkFavoriteOptions?
        public var folders: [NetworkFavoriteFolder]
        public var selectedFolderId: String?
        public var isLoadingFolders: Bool
        public var hasLoadedFolders: Bool
        public var foldersError: String?
        public var items: [NetworkFavoriteComic]
        public var hasLoadedItems: Bool
        public var pagination: PaginationCursorState
        public var selection: SelectionState<String>
        public var isLoading: Bool
        public var error: String?

        public init(
            sources: [InstalledSource] = [],
            selectedSourceId: String? = nil,
            options: NetworkFavoriteOptions? = nil,
            folders: [NetworkFavoriteFolder] = [],
            selectedFolderId: String? = nil,
            isLoadingFolders: Bool = false,
            hasLoadedFolders: Bool = false,
            foldersError: String? = nil,
            items: [NetworkFavoriteComic] = [],
            hasLoadedItems: Bool = false,
            pagination: PaginationCursorState = PaginationCursorState(),
            selection: SelectionState<String> = SelectionState(),
            isLoading: Bool = false,
            error: String? = nil
        ) {
            self.sources = sources
            self.selectedSourceId = selectedSourceId
            self.options = options
            self.folders = folders
            self.selectedFolderId = selectedFolderId
            self.isLoadingFolders = isLoadingFolders
            self.hasLoadedFolders = hasLoadedFolders
            self.foldersError = foldersError
            self.items = items
            self.hasLoadedItems = hasLoadedItems
            self.pagination = pagination
            self.selection = selection
            self.isLoading = isLoading
            self.error = error
        }
    }

    public let sourceRepository: SourceRepository
    public let sourceFavoritesRepository: SourceFavoritesRepository
    public let favoritesRepository: FavoritesRepository

    public private(set) var state = State()
    private var broadcaster = StateBroadcaster<State>()

    public init(
        sourceRepository: SourceRepository,
        sourceFavoritesRepository: SourceFavoritesRepository,
        favoritesRepository: FavoritesRepository
    ) {
        self.sourceRepository = sourceRepository
        self.sourceFavoritesRepository = sourceFavoritesRepository
        self.favoritesRepository = favoritesRepository
    }

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func loadSources() async {
        updateState {
            $0.isLoading = true
            $0.error = nil
        }
        do {
            let installed = try await sourceRepository.listInstalled()
            var supported: [InstalledSource] = []
            for source in installed where source.enabled && source.error == nil {
                guard let instance = try? await sourceRepository.load(sourceId: source.manifest.id) else {
                    continue
                }
                let hasFolders = await instance.supports(.getFavoriteFolders)
                let hasComics = await instance.supports(.getFavoriteComics)
                if hasFolders || hasComics {
                    supported.append(source)
                }
            }
            let finalSupported = supported
            updateState {
                $0.sources = finalSupported
                if let current = $0.selectedSourceId,
                    finalSupported.contains(where: { $0.manifest.id == current })
                {
                    $0.selectedSourceId = current
                } else {
                    $0.selectedSourceId = finalSupported.first?.manifest.id
                }
                $0.isLoading = false
            }
        } catch {
            updateState {
                $0.error = "\(error)"
                $0.isLoading = false
            }
        }
    }

    public func selectSource(_ sourceId: String) async {
        guard state.sources.contains(where: { $0.manifest.id == sourceId }) || state.sources.isEmpty else { return }
        updateState {
            $0.selectedSourceId = sourceId
            $0.selectedFolderId = nil
            $0.options = nil
            $0.folders = []
            $0.hasLoadedFolders = false
            $0.foldersError = nil
            $0.items = []
            $0.hasLoadedItems = false
            $0.selection.clear()
            $0.pagination.reset()
            $0.error = nil
        }
    }

    public func loadFolders() async {
        guard let sourceId = state.selectedSourceId else { return }
        updateState {
            $0.isLoading = true
            $0.isLoadingFolders = true
            $0.foldersError = nil
            $0.error = nil
        }
        do {
            let data = try await sourceFavoritesRepository.folderData(sourceId: sourceId)
            guard state.selectedSourceId == sourceId else { return }
            updateState {
                $0.options = data.options
                $0.folders = data.folders
                $0.hasLoadedFolders = true
                if let current = $0.selectedFolderId, data.folders.contains(where: { $0.id == current }) {
                    $0.selectedFolderId = current
                } else {
                    $0.selectedFolderId = data.folders.first?.id
                }
                $0.isLoadingFolders = false
                $0.isLoading = false
            }
        } catch {
            guard state.selectedSourceId == sourceId else { return }
            updateState {
                $0.foldersError = "\(error)"
                $0.error = "\(error)"
                $0.hasLoadedFolders = true
                $0.isLoadingFolders = false
                $0.isLoading = false
            }
        }
    }

    public func selectFolder(_ folderId: String?) async {
        updateState {
            $0.selectedFolderId = folderId
            $0.items = []
            $0.hasLoadedItems = false
            $0.selection.clear()
            $0.pagination.reset()
            $0.error = nil
        }
    }

    public func loadPage(navigation: ListNavigation = ListNavigation()) async {
        guard let sourceId = state.selectedSourceId else { return }
        let folderId = state.selectedFolderId
        let targetPage = navigation.page ?? 1
        updateState {
            $0.pagination.beginLoad(reset: true)
            $0.error = nil
        }
        do {
            let page = try await sourceFavoritesRepository.page(
                sourceId: sourceId,
                folderId: folderId,
                navigation: navigation
            )
            guard state.selectedSourceId == sourceId, state.selectedFolderId == folderId else { return }
            updateState {
                $0.items = page.items
                $0.hasLoadedItems = true
                $0.pagination.finishLoad(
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
            }
        } catch {
            guard state.selectedSourceId == sourceId, state.selectedFolderId == folderId else { return }
            let message = "\(error)"
            updateState {
                $0.hasLoadedItems = true
                $0.pagination.fail(message)
                $0.error = message
            }
        }
    }

    public func nextPage() async {
        if state.pagination.pagination == "cursor" {
            guard let cursor = state.pagination.nextCursor else { return }
            await loadPage(navigation: .cursor(cursor))
        } else {
            guard state.pagination.hasMore else { return }
            await loadPage(navigation: ListNavigation(page: state.pagination.page + 1))
        }
    }

    public func previousPage() async {
        if state.pagination.pagination == "cursor" {
            guard let cursor = state.pagination.prevCursor else { return }
            await loadPage(navigation: .cursor(cursor))
        } else {
            guard state.pagination.page > 1 else { return }
            await loadPage(navigation: ListNavigation(page: state.pagination.page - 1))
        }
    }

    public func jumpToPage(_ page: Int) async {
        guard page >= 1 else { return }
        let target = state.pagination.totalPages.map { min(page, max(1, $0)) } ?? page
        await loadPage(navigation: ListNavigation(page: target))
    }

    @discardableResult
    public func createFolder(name: String) async throws -> NetworkFavoriteFolder {
        guard let sourceId = state.selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        let folder = try await sourceFavoritesRepository.create(sourceId: sourceId, name: name)
        updateState { $0.folders.append(folder) }
        return folder
    }

    public func renameFolder(folderId: String, name: String) async throws {
        guard let sourceId = state.selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.rename(sourceId: sourceId, folderId: folderId, name: name)
        updateState {
            if let index = $0.folders.firstIndex(where: { $0.id == folderId }) {
                let existing = $0.folders[index]
                $0.folders[index] = NetworkFavoriteFolder(
                    id: existing.id,
                    name: name,
                    count: existing.count,
                    capabilities: existing.capabilities
                )
            }
        }
    }

    public func deleteFolder(folderId: String) async throws {
        guard let sourceId = state.selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.delete(sourceId: sourceId, folderId: folderId)
        updateState {
            $0.folders.removeAll { $0.id == folderId }
            if $0.selectedFolderId == folderId {
                $0.selectedFolderId = $0.folders.first?.id
                $0.items = []
                $0.hasLoadedItems = false
            }
        }
    }

    public func add(comicId: String, folderId: String? = nil) async throws {
        guard let sourceId = state.selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.add(
            sourceId: sourceId, comicId: comicId, folderId: folderId ?? state.selectedFolderId)
    }

    public func remove(comicId: String, folderId: String? = nil) async throws {
        guard let sourceId = state.selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.remove(
            sourceId: sourceId,
            comicId: comicId,
            folderId: folderId ?? state.selectedFolderId
        )
        updateState { $0.items.removeAll { $0.summary.id == comicId } }
    }

    public func removeEntries(favoriteIds: [String], folderId: String? = nil) async throws {
        guard let sourceId = state.selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        try await sourceFavoritesRepository.removeEntries(
            sourceId: sourceId,
            favoriteIds: favoriteIds,
            folderId: folderId ?? state.selectedFolderId
        )
        let removed = Set(favoriteIds)
        updateState {
            $0.items.removeAll { removed.contains($0.favoriteId) }
            $0.selection.selected.subtract(removed)
            if $0.selection.isEmpty {
                $0.selection.isActive = false
            }
        }
    }

    @discardableResult
    public func copyFolderToLocal(
        folderId: String? = nil,
        targetListId: Int? = nil,
        newListName: String? = nil
    ) async throws -> (listId: Int, count: Int) {
        guard let sourceId = state.selectedSourceId else {
            throw LibraryValidationError("未选择网络收藏来源")
        }
        let all = try await sourceFavoritesRepository.allComics(
            sourceId: sourceId,
            folderId: folderId ?? state.selectedFolderId
        )
        let listId = try await favoritesRepository.copyToLocal(
            comics: all.map(\.summary),
            targetListId: targetListId,
            newListName: newListName
        )
        return (listId, all.count)
    }

    @discardableResult
    public func copySelectionToLocal(targetListId: Int? = nil, newListName: String? = nil) async throws -> Int {
        let selectedItems = state.items.filter { state.selection.contains($0.favoriteId) }
        let listId = try await favoritesRepository.copyToLocal(
            comics: selectedItems.map(\.summary),
            targetListId: targetListId,
            newListName: newListName
        )
        updateState { $0.selection.clear() }
        return listId
    }

    public func toggleSelection(_ favoriteId: String) {
        updateState { $0.selection.toggle(favoriteId) }
    }

    public func selectAll() {
        updateState { $0.selection.selectAll($0.items.map(\.favoriteId)) }
    }

    public func clearSelection() {
        updateState { $0.selection.clear() }
    }
}

// MARK: - FavoriteSelectionViewModel

/// Segmented local vs network favorite folder selector for a single comic.
public actor FavoriteSelectionViewModel {
    public enum Segment: String, Sendable, CaseIterable {
        case local
        case network
    }

    public struct State: Sendable, Equatable {
        public var segment: Segment
        public var localLists: [FavoriteList]
        public var selectedLocalListIds: Set<Int>
        public var networkFolders: [NetworkFavoriteFolder]
        public var selectedNetworkFolderIds: Set<String>
        public var supportsNetworkFolders: Bool
        public var isLoading: Bool
        public var isSaving: Bool
        public var error: String?

        public init(
            segment: Segment = .local,
            localLists: [FavoriteList] = [],
            selectedLocalListIds: Set<Int> = [],
            networkFolders: [NetworkFavoriteFolder] = [],
            selectedNetworkFolderIds: Set<String> = [],
            supportsNetworkFolders: Bool = false,
            isLoading: Bool = false,
            isSaving: Bool = false,
            error: String? = nil
        ) {
            self.segment = segment
            self.localLists = localLists
            self.selectedLocalListIds = selectedLocalListIds
            self.networkFolders = networkFolders
            self.selectedNetworkFolderIds = selectedNetworkFolderIds
            self.supportsNetworkFolders = supportsNetworkFolders
            self.isLoading = isLoading
            self.isSaving = isSaving
            self.error = error
        }
    }

    public let comic: ComicSummary
    public let favoritesRepository: FavoritesRepository
    public let sourceFavoritesRepository: SourceFavoritesRepository?
    public let sourceRepository: SourceRepository?

    public private(set) var state = State()
    private var initialNetworkFolderIds: Set<String> = []
    private var supportsSetFavorite: Bool = false
    private var supportsAddRemoveFavorite: Bool = false
    private var broadcaster = StateBroadcaster<State>()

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

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func setSegment(_ segment: Segment) {
        updateState { $0.segment = segment }
    }

    public func load() async {
        updateState {
            $0.isLoading = true
            $0.error = nil
        }
        do {
            let snapshot = try await favoritesRepository.load()
            let targetKey = comic.identity.key
            let localSelected = Set(
                snapshot.memberships
                    .filter { $0.identity.key == targetKey }
                    .map(\.listId)
            )

            var supportsNetwork = false
            var canSet = false
            var canAddRemove = false
            var folders: [NetworkFavoriteFolder] = []
            var netSelected: Set<String> = []

            if comic.sourceId != "local",
                let sourceFavoritesRepository,
                let sourceRepository,
                let instance = try? await sourceRepository.load(sourceId: comic.sourceId)
            {
                canSet = await instance.supports(.setFavorite)
                let canAdd = await instance.supports(.addFavorite)
                let canRemove = await instance.supports(.removeFavorite)
                let hasFolders = await instance.supports(.getFavoriteFolders)
                canAddRemove = canAdd || canRemove
                if canSet || canAddRemove || hasFolders {
                    supportsNetwork = true
                    folders = (try? await sourceFavoritesRepository.folders(sourceId: comic.sourceId)) ?? []
                    if await instance.supports(.getFavoriteStates) {
                        let states =
                            (try? await sourceFavoritesRepository.states(
                                sourceId: comic.sourceId,
                                comicIds: [comic.id]
                            )) ?? []
                        if let folderIds = states.first?.folderIds {
                            netSelected = Set(folderIds)
                        }
                    }
                }
            }

            supportsSetFavorite = canSet
            supportsAddRemoveFavorite = canAddRemove
            initialNetworkFolderIds = netSelected
            let loadedLists = snapshot.lists
            let finalSupportsNetwork = supportsNetwork
            let finalFolders = folders
            let finalNetSelected = netSelected
            updateState {
                $0.localLists = loadedLists
                $0.selectedLocalListIds = localSelected
                $0.supportsNetworkFolders = finalSupportsNetwork
                $0.networkFolders = finalFolders
                $0.selectedNetworkFolderIds = finalNetSelected
                $0.isLoading = false
            }
        } catch {
            updateState {
                $0.error = "\(error)"
                $0.isLoading = false
            }
        }
    }

    public func toggleLocalList(_ listId: Int) {
        updateState {
            if $0.selectedLocalListIds.contains(listId) {
                $0.selectedLocalListIds.remove(listId)
            } else {
                $0.selectedLocalListIds.insert(listId)
            }
        }
    }

    public func toggleNetworkFolder(_ folderId: String) {
        updateState {
            if $0.selectedNetworkFolderIds.contains(folderId) {
                $0.selectedNetworkFolderIds.remove(folderId)
            } else {
                $0.selectedNetworkFolderIds.insert(folderId)
            }
        }
    }

    @discardableResult
    public func createLocalList(name: String) async throws -> FavoriteList {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = try await favoritesRepository.createList(name: trimmed)
        let list = FavoriteList(id: id, name: trimmed)
        updateState {
            $0.localLists.append(list)
            $0.selectedLocalListIds.insert(id)
        }
        return list
    }

    @discardableResult
    public func createNetworkFolder(name: String) async throws -> NetworkFavoriteFolder {
        guard let sourceFavoritesRepository, comic.sourceId != "local" else {
            throw LibraryValidationError("当前来源不支持网络收藏夹")
        }
        let folder = try await sourceFavoritesRepository.create(sourceId: comic.sourceId, name: name)
        updateState {
            $0.networkFolders.append(folder)
            $0.selectedNetworkFolderIds.insert(folder.id)
        }
        return folder
    }

    public func save() async throws {
        updateState {
            $0.isSaving = true
            $0.error = nil
        }
        defer { updateState { $0.isSaving = false } }
        do {
            let item = FavoriteItem(identity: comic.identity, title: comic.title, summary: comic)
            try await favoritesRepository.setLists(item, listIds: state.selectedLocalListIds)
            if state.supportsNetworkFolders,
                state.selectedNetworkFolderIds != initialNetworkFolderIds,
                let sourceFavoritesRepository
            {
                if supportsSetFavorite {
                    _ = try await sourceFavoritesRepository.set(
                        sourceId: comic.sourceId,
                        comicId: comic.id,
                        isFavorited: !state.selectedNetworkFolderIds.isEmpty,
                        folderIds: Array(state.selectedNetworkFolderIds).sorted()
                    )
                } else if supportsAddRemoveFavorite {
                    for addedId in state.selectedNetworkFolderIds.subtracting(initialNetworkFolderIds).sorted() {
                        try await sourceFavoritesRepository.add(
                            sourceId: comic.sourceId,
                            comicId: comic.id,
                            folderId: addedId
                        )
                    }
                    for removedId in initialNetworkFolderIds.subtracting(state.selectedNetworkFolderIds).sorted() {
                        try await sourceFavoritesRepository.remove(
                            sourceId: comic.sourceId,
                            comicId: comic.id,
                            folderId: removedId
                        )
                    }
                }
                initialNetworkFolderIds = state.selectedNetworkFolderIds
            }
        } catch {
            updateState { $0.error = "\(error)" }
            throw error
        }
    }
}
