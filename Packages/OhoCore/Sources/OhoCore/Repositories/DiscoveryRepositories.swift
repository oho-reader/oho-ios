import Foundation

// MARK: - ListNavigation

/// Addressing parameters for paginated list requests (`page` or `cursor` + optional `seek`).
public struct ListNavigation: Sendable, Codable, Equatable, Hashable {
    public let page: Int?
    public let cursor: String?
    public let seek: ComicSeekRequest?

    public init(page: Int? = 1, cursor: String? = nil, seek: ComicSeekRequest? = nil) {
        self.page = page
        self.cursor = cursor
        self.seek = seek
    }

    public static func cursor(_ value: String?) -> ListNavigation {
        ListNavigation(page: nil, cursor: value)
    }

    public static func seek(_ request: ComicSeekRequest) -> ListNavigation {
        ListNavigation(page: nil, cursor: nil, seek: request)
    }
}

// MARK: - Shared Ordering Helper

private func orderItems<T>(_ items: [T], order: [String], key: (T) -> String) -> [T] {
    var rank: [String: Int] = [:]
    for (index, id) in order.enumerated() {
        rank[id] = index
    }
    return items.enumerated().sorted { lhs, rhs in
        let leftRank = rank[key(lhs.element)] ?? Int.max
        let rightRank = rank[key(rhs.element)] ?? Int.max
        if leftRank != rightRank {
            return leftRank < rightRank
        }
        return lhs.offset < rhs.offset
    }.map(\.element)
}

private func encodeCacheKey(_ parts: [JSONValue]) -> String {
    (try? JSONValue.array(parts).encodeString()) ?? ""
}

private func encodeComicPage(_ page: ComicPage) -> [String: JSONValue] {
    var map: [String: JSONValue] = [
        "items": .array(page.items.map { .object($0.toJSON()) }),
        "pagination": .string(page.pagination),
        "singlePage": .bool(page.singlePage),
    ]
    if let totalPages = page.totalPages { map["totalPages"] = .int(Int64(totalPages)) }
    if let nextCursor = page.nextCursor { map["nextCursor"] = .string(nextCursor) }
    if let prevCursor = page.prevCursor { map["prevCursor"] = .string(prevCursor) }
    if let position = page.position { map["position"] = .string(position) }
    return map
}

private func encodeExploreSections(_ sections: [ExploreSection]) -> [String: JSONValue] {
    [
        "sections": .array(
            sections.map { section in
                var obj: [String: JSONValue] = [
                    "id": .string(section.id),
                    "title": .string(section.title),
                    "comics": .array(section.comics.map { .object($0.toJSON()) }),
                ]
                if let more = section.more {
                    obj["more"] = .object(more)
                }
                return .object(obj)
            })
    ]
}

// MARK: - ExploreRepository

public actor ExploreRepository {
    public let sourceRepository: SourceRepository
    public let preferences: ExplorePreferences
    public let comicCache: ComicCache

    public init(
        sourceRepository: SourceRepository,
        preferences: ExplorePreferences,
        comicCache: ComicCache = ComicCache()
    ) {
        self.sourceRepository = sourceRepository
        self.preferences = preferences
        self.comicCache = comicCache
    }

    public func allEntries() async throws -> [SourceExplore] {
        let installed = try await sourceRepository.listInstalled()
        let prefs = await preferences.load()
        var discovered: [SourceExplore] = []

        for source in installed where source.enabled && source.error == nil {
            guard let instance = try? await sourceRepository.load(sourceId: source.manifest.id) else {
                continue
            }
            let hasHome = await instance.supports(.getHome)
            let commonFilters = instance.descriptor.listFilters
            let pagination = instance.descriptor.pagination
            if !instance.descriptor.explore.isEmpty {
                for raw in instance.descriptor.explore {
                    guard let obj = raw.objectValue else { continue }
                    discovered.append(
                        SourceExplore(
                            manifest: source.manifest,
                            declaration: obj,
                            revision: source.manifest.version,
                            filters: commonFilters,
                            hasHome: hasHome,
                            pagination: pagination
                        )
                    )
                }
            } else if hasHome {
                discovered.append(
                    SourceExplore(
                        manifest: source.manifest,
                        declaration: ["id": .string("home"), "title": .string(source.manifest.name)],
                        revision: source.manifest.version,
                        filters: commonFilters,
                        hasHome: true,
                        pagination: pagination
                    )
                )
            }
        }

        return orderItems(discovered, order: prefs.order) { $0.key }
    }

    public func entries() async throws -> [SourceExplore] {
        let prefs = await preferences.load()
        return try await allEntries().filter { prefs.isEnabled($0.key) }
    }

    public func getHome(entry: SourceExplore, forceRefresh: Bool = false) async throws -> [ExploreSection] {
        let key = encodeCacheKey([.string("home"), .string(entry.sourceId), .string(entry.id)])
        if !forceRefresh,
            !(await comicCache.isListStale(key: key)),
            let cached = await comicCache.getList(key: key),
            let rawSections = cached["sections"]?.arrayValue
        {
            return try rawSections.map {
                try ExploreSection.fromJSON(
                    sourceId: entry.sourceId,
                    try SourceConstraints.sourceObject($0, label: "section")
                )
            }
        }

        let instance = try await sourceRepository.load(sourceId: entry.sourceId)
        let sections = try await instance.getHome()
        await comicCache.putList(key: key, sourceId: entry.sourceId, data: encodeExploreSections(sections))
        return sections
    }

    public func getFilters(entry: SourceExplore) async throws -> [SearchFilter] {
        let instance = try await sourceRepository.load(sourceId: entry.sourceId)
        if await instance.supports(.getListFilters), !entry.target.isEmpty {
            return try await instance.getListFilters(target: entry.target)
        }
        return try entry.filterGroups()
    }

    public func getPage(
        entry: SourceExplore,
        navigation: ListNavigation = ListNavigation(),
        filters: [String: JSONValue] = [:],
        forceRefresh: Bool = false
    ) async throws -> ComicPage {
        let cacheKey = encodeCacheKey([
            .string("explore"),
            .string(entry.sourceId),
            .string(entry.id),
            .object(entry.target),
            navigation.page.map { .int(Int64($0)) } ?? .null,
            navigation.cursor.map { .string($0) } ?? .null,
            navigation.seek.map { .object($0.toJSON()) } ?? .null,
            .object(filters),
        ])
        if !forceRefresh,
            !(await comicCache.isListStale(key: cacheKey)),
            let cached = await comicCache.getList(key: cacheKey)
        {
            return try ComicPage.fromJSON(sourceId: entry.sourceId, cached, pagination: entry.pagination)
        }

        let instance = try await sourceRepository.load(sourceId: entry.sourceId)
        let page = try await instance.getList(
            target: entry.target,
            page: navigation.page,
            cursor: navigation.cursor,
            filters: filters,
            seek: navigation.seek
        )
        await comicCache.putList(key: cacheKey, sourceId: entry.sourceId, data: encodeComicPage(page))
        return page
    }

    public func reorder(keys: [String]) async throws {
        try await preferences.setOrder(keys)
    }

    public func setDisabled(keys: Set<String>) async throws {
        let current = await preferences.load().disabled
        for key in current where !keys.contains(key) {
            try await preferences.setEnabled(key, true)
        }
        for key in keys where !current.contains(key) {
            try await preferences.setEnabled(key, false)
        }
    }
}

// MARK: - CategoryRepository

public actor CategoryRepository {
    public let sourceRepository: SourceRepository
    public let preferences: CategoryPreferences
    public let comicCache: ComicCache

    public init(
        sourceRepository: SourceRepository,
        preferences: CategoryPreferences,
        comicCache: ComicCache = ComicCache()
    ) {
        self.sourceRepository = sourceRepository
        self.preferences = preferences
        self.comicCache = comicCache
    }

    public func sources() async throws -> [CategorySource] {
        let installed = try await sourceRepository.listInstalled()
        let prefs = await preferences.load()
        var result: [CategorySource] = []
        for source in installed where source.enabled && source.error == nil {
            guard prefs.isEnabled(source.manifest.id),
                let instance = try? await sourceRepository.load(sourceId: source.manifest.id)
            else {
                continue
            }
            result.append(
                CategorySource(
                    id: source.manifest.id,
                    name: source.manifest.name,
                    revision: source.manifest.version,
                    filters: instance.descriptor.listFilters,
                    pagination: instance.descriptor.pagination
                )
            )
        }
        return orderItems(result, order: prefs.order) { $0.id }
    }

    public func selectedSourceId() async -> String? {
        await preferences.load().selectedSourceId
    }

    public func select(sourceId: String) async throws {
        try await preferences.selectSource(sourceId)
    }

    public func getCategories(sourceId: String) async throws -> [CategoryGroup] {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        guard await instance.supports(.getCategories) else {
            return []
        }
        return try await instance.getCategories()
    }

    public func getFilters(entry: CategoryEntry) async throws -> [SearchFilter] {
        let instance = try await sourceRepository.load(sourceId: entry.source.id)
        if await instance.supports(.getListFilters) {
            return try await instance.getListFilters(target: entry.target)
        }
        return entry.source.filters
    }

    public func getPage(
        entry: CategoryEntry,
        navigation: ListNavigation = ListNavigation(),
        filters: [String: JSONValue] = [:],
        forceRefresh: Bool = false
    ) async throws -> ComicPage {
        let cacheKey = encodeCacheKey([
            .string("category"),
            .string(entry.source.id),
            .object(entry.target),
            navigation.page.map { .int(Int64($0)) } ?? .null,
            navigation.cursor.map { .string($0) } ?? .null,
            navigation.seek.map { .object($0.toJSON()) } ?? .null,
            .object(filters),
        ])
        if !forceRefresh,
            !(await comicCache.isListStale(key: cacheKey)),
            let cached = await comicCache.getList(key: cacheKey)
        {
            return try ComicPage.fromJSON(sourceId: entry.source.id, cached, pagination: entry.source.pagination)
        }

        let instance = try await sourceRepository.load(sourceId: entry.source.id)
        let page = try await instance.getList(
            target: entry.target,
            page: navigation.page,
            cursor: navigation.cursor,
            filters: filters,
            seek: navigation.seek
        )
        await comicCache.putList(key: cacheKey, sourceId: entry.source.id, data: encodeComicPage(page))
        return page
    }

    public func reorder(ids: [String]) async throws {
        try await preferences.setOrder(ids)
    }

    public func setDisabled(ids: Set<String>) async throws {
        let current = await preferences.load().disabled
        for id in current where !ids.contains(id) {
            try await preferences.setEnabled(id, true)
        }
        for id in ids where !current.contains(id) {
            try await preferences.setEnabled(id, false)
        }
    }
}

// MARK: - SearchRepository

public actor SearchRepository {
    public let sourceRepository: SourceRepository
    public let preferences: SearchPreferences
    public let filterPreferences: SearchFilterPreferences
    public let tagTranslationRepository: TagTranslationRepository
    public let comicCache: ComicCache

    public init(
        sourceRepository: SourceRepository,
        preferences: SearchPreferences,
        filterPreferences: SearchFilterPreferences,
        tagTranslationRepository: TagTranslationRepository,
        comicCache: ComicCache = ComicCache()
    ) {
        self.sourceRepository = sourceRepository
        self.preferences = preferences
        self.filterPreferences = filterPreferences
        self.tagTranslationRepository = tagTranslationRepository
        self.comicCache = comicCache
    }

    public func sources() async throws -> [SearchSource] {
        let installed = try await sourceRepository.listInstalled()
        let prefs = await preferences.load()
        var result: [SearchSource] = []
        for source in installed where source.enabled && source.error == nil {
            guard !prefs.disabled.contains(source.manifest.id),
                let instance = try? await sourceRepository.load(sourceId: source.manifest.id),
                await instance.supports(.search)
            else {
                continue
            }
            let supportsDynamicFilters = await instance.supports(.getSearchFilters)
            let resolvedFilters: [SearchFilter]
            if supportsDynamicFilters, let dynamic = try? await instance.getSearchFilters() {
                resolvedFilters = dynamic
            } else {
                resolvedFilters = instance.descriptor.searchFilters
            }
            result.append(
                SearchSource(
                    id: source.manifest.id,
                    name: source.manifest.name,
                    revision: source.manifest.version,
                    filters: resolvedFilters,
                    pagination: instance.descriptor.pagination,
                    tagSystem: instance.descriptor.tagSystem?.stringValue,
                    dynamicFilters: supportsDynamicFilters
                )
            )
        }
        return orderItems(result, order: prefs.order) { $0.id }
    }

    public func tagQuery(sourceId: String, namespace: String, name: String) async throws -> String {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        if await instance.supports(.formatTagQuery) {
            let tag = ComicTag(
                kind: "tag",
                name: name,
                group: namespace,
                translation: TagTranslationIdentity(namespace: namespace, name: name)
            )
            return try await instance.formatTagQuery(tag: tag)
        }
        let needsQuotes = name.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "\"" || scalar == "\\"
        }
        if needsQuotes, let encoded = try? JSONValue.string(name).encodeString() {
            return "\(namespace):\(encoded)"
        }
        return "\(namespace):\(name)"
    }

    public func tagSuggestions(query: String, limit: Int = 200) async -> [TagSuggestion] {
        await tagTranslationRepository.suggestions(for: query, limit: limit)
    }

    public func getPage(
        sourceId: String,
        query: String,
        navigation: ListNavigation = ListNavigation(),
        filters: [String: JSONValue] = [:],
        applyLocalFilters: Bool = true
    ) async throws -> ComicPage {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        let page = try await instance.search(
            query: query,
            page: navigation.page,
            cursor: navigation.cursor,
            filters: filters,
            seek: navigation.seek
        )
        guard applyLocalFilters else {
            return page
        }
        let rules = await filterPreferences.loadRules()
        guard !rules.isEmpty else {
            return page
        }
        let display = instance.descriptor.display
        let filteredItems = page.items.filter { comic in
            !rules.contains { $0.matches(comic, display: display) }
        }
        return ComicPage(
            items: filteredItems,
            totalPages: page.totalPages,
            nextCursor: page.nextCursor,
            prevCursor: page.prevCursor,
            position: page.position,
            seek: page.seek,
            pagination: page.pagination,
            singlePage: page.singlePage
        )
    }

    public func history() async -> [String] {
        await preferences.load().history
    }

    public func addHistory(_ query: String) async throws {
        try await preferences.recordQuery(query)
    }

    public func removeHistory(_ query: String) async throws {
        try await preferences.removeHistory(query)
    }

    public func clearHistory() async throws {
        try await preferences.clearHistory()
    }

    public func reorder(ids: [String]) async throws {
        try await preferences.setOrder(ids)
    }

    public func setDisabled(ids: Set<String>) async throws {
        let current = await preferences.load().disabled
        for id in current where !ids.contains(id) {
            try await preferences.setEnabled(id, true)
        }
        for id in ids where !current.contains(id) {
            try await preferences.setEnabled(id, false)
        }
    }
}

// MARK: - SourceFavoritesRepository

/// Coordinates remote source-owned favorites with batch size 4 for state queries.
public actor SourceFavoritesRepository {
    public static let stateBatchSize = 4

    public let sourceRepository: SourceRepository
    public let comicCache: ComicCache

    public init(sourceRepository: SourceRepository, comicCache: ComicCache = ComicCache()) {
        self.sourceRepository = sourceRepository
        self.comicCache = comicCache
    }

    public func options(sourceId: String) async throws -> NetworkFavoriteOptions {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        let raw = instance.descriptor.favorites
        let supportsFolders = await instance.supports(.getFavoriteFolders)
        let supportsCreate = await instance.supports(.createFavoriteFolder)
        let hasFolders = raw?["folders"]?.boolValue ?? supportsFolders
        let canCreate: Bool
        if let declaredCreate = raw?["create"]?.boolValue {
            canCreate = declaredCreate && supportsCreate
        } else if raw == nil {
            canCreate = supportsCreate
        } else {
            canCreate = false
        }
        let singleMembership = raw?["membership"]?.stringValue == "single"
        return NetworkFavoriteOptions(
            hasFolders: hasFolders,
            canCreate: canCreate,
            singleMembership: singleMembership
        )
    }

    public func folderData(sourceId: String) async throws -> NetworkFavoriteSourceData {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        let opts = try await options(sourceId: sourceId)
        let folderList: [NetworkFavoriteFolder]
        if await instance.supports(.getFavoriteFolders) {
            folderList = try await instance.getFavoriteFolders()
        } else {
            folderList = []
        }
        return NetworkFavoriteSourceData(options: opts, folders: folderList)
    }

    public func folders(sourceId: String) async throws -> [NetworkFavoriteFolder] {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        return try await instance.getFavoriteFolders()
    }

    public func page(
        sourceId: String,
        folderId: String? = nil,
        navigation: ListNavigation = ListNavigation()
    ) async throws -> NetworkFavoritePage {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        return try await instance.getFavoriteComics(
            folderId: folderId,
            page: navigation.page,
            cursor: navigation.cursor
        )
    }

    public func allComics(
        sourceId: String,
        folderId: String? = nil,
        maxPages: Int = 50
    ) async throws -> [NetworkFavoriteComic] {
        var collected: [NetworkFavoriteComic] = []
        var seenCursors: Set<String> = []
        var navigation = ListNavigation(page: 1)

        for currentPage in 1...max(1, maxPages) {
            let result = try await page(sourceId: sourceId, folderId: folderId, navigation: navigation)
            collected.append(contentsOf: result.items)
            if result.pagination == "cursor" {
                guard let nextCursor = result.nextCursor, seenCursors.insert(nextCursor).inserted else {
                    break
                }
                navigation = .cursor(nextCursor)
            } else {
                guard let totalPages = result.totalPages, currentPage < totalPages else {
                    break
                }
                navigation = ListNavigation(page: currentPage + 1)
            }
        }
        return collected
    }

    /// Queries favorite states in batches of `stateBatchSize` (4).
    public func states(sourceId: String, comicIds: [String]) async throws -> [NetworkFavoriteState] {
        guard !comicIds.isEmpty else { return [] }
        let instance = try await sourceRepository.load(sourceId: sourceId)
        var results: [NetworkFavoriteState] = []
        var index = 0
        while index < comicIds.count {
            let end = min(index + Self.stateBatchSize, comicIds.count)
            let batch = Array(comicIds[index..<end])
            let batchResults = try await instance.getFavoriteStates(comicIds: batch)
            results.append(contentsOf: batchResults)
            index = end
        }
        return results
    }

    public func set(
        sourceId: String,
        comicId: String,
        isFavorited: Bool,
        folderIds: [String]? = nil
    ) async throws -> NetworkFavoriteState {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        return try await instance.setFavorite(
            comicId: comicId,
            isFavorited: isFavorited,
            folderIds: folderIds
        )
    }

    public func create(sourceId: String, name: String) async throws -> NetworkFavoriteFolder {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        return try await instance.createFavoriteFolder(name: name)
    }

    public func rename(sourceId: String, folderId: String, name: String) async throws {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        _ = try await instance.renameFavoriteFolder(folderId: folderId, name: name)
    }

    public func delete(sourceId: String, folderId: String) async throws {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        _ = try await instance.deleteFavoriteFolder(folderId: folderId)
    }

    public func add(sourceId: String, comicId: String, folderId: String? = nil) async throws {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        _ = try await instance.addFavorite(comicId: comicId, folderId: folderId)
    }

    public func remove(sourceId: String, comicId: String, folderId: String? = nil) async throws {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        _ = try await instance.removeFavorite(comicId: comicId, folderId: folderId)
    }

    public func removeEntries(sourceId: String, favoriteIds: [String], folderId: String? = nil) async throws {
        let instance = try await sourceRepository.load(sourceId: sourceId)
        _ = try await instance.removeFavoriteRecords(favoriteIds: favoriteIds, folderId: folderId)
    }
}
