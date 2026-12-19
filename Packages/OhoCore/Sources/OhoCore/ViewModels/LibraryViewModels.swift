import Foundation

// MARK: - HomeViewModel

public struct HomeCardEntry: Sendable, Equatable {
    public let card: HomeCard
    public let showsThumbnails: Bool

    public init(card: HomeCard, showsThumbnails: Bool) {
        self.card = card
        self.showsThumbnails = showsThumbnails
    }
}

public struct HomePreviews: Sendable, Equatable {
    public var history: [HistoryEntry]
    public var readLater: [ReadLaterEntry]
    public var localComics: [ImportedComic]
    public var localItems: [LocalComicItem]
    public var imageFavorites: [ImageFavorite]
    public var following: [FollowingEntry]

    public init(
        history: [HistoryEntry] = [],
        readLater: [ReadLaterEntry] = [],
        localComics: [ImportedComic] = [],
        localItems: [LocalComicItem] = [],
        imageFavorites: [ImageFavorite] = [],
        following: [FollowingEntry] = []
    ) {
        self.history = history
        self.readLater = readLater
        self.localComics = localComics
        self.localItems = localItems
        self.imageFavorites = imageFavorites
        self.following = following
    }
}

/// Presentation state and actions for the Home screen.
public actor HomeViewModel {
    private let homePreferences: HomePreferences
    private let historyRepository: HistoryRepository
    private let readLaterRepository: ReadLaterRepository
    private let importedComicsRepository: ImportedComicsRepository
    private let downloadRepository: DownloadRepository
    private let imageFavoritesRepository: ImageFavoritesRepository
    private let followingRepository: FollowingRepository
    private let previewLimit: Int

    public private(set) var preferences: HomePreferencesState = HomePreferencesState()
    public private(set) var visibleCards: [HomeCardEntry] = []
    public private(set) var previews: HomePreviews = HomePreviews()
    public private(set) var localComicCount: Int = 0
    public private(set) var activeDownloadCount: Int = 0
    public private(set) var error: String?

    public init(
        homePreferences: HomePreferences,
        historyRepository: HistoryRepository,
        readLaterRepository: ReadLaterRepository,
        importedComicsRepository: ImportedComicsRepository,
        downloadRepository: DownloadRepository,
        imageFavoritesRepository: ImageFavoritesRepository,
        followingRepository: FollowingRepository,
        previewLimit: Int = 6
    ) {
        self.homePreferences = homePreferences
        self.historyRepository = historyRepository
        self.readLaterRepository = readLaterRepository
        self.importedComicsRepository = importedComicsRepository
        self.downloadRepository = downloadRepository
        self.imageFavoritesRepository = imageFavoritesRepository
        self.followingRepository = followingRepository
        self.previewLimit = max(0, previewLimit)
    }

    public func load() async {
        error = nil
        preferences = await homePreferences.load()
        rebuildCards()

        do {
            let history = try await historyRepository.list()
            let readLater = try await readLaterRepository.list()
            let imported = try await importedComicsRepository.list()
            let downloaded = await downloadRepository.downloaded()
            let tasks = await downloadRepository.tasks()
            let imageFavorites = try await imageFavoritesRepository.list()
            let following = try await followingRepository.list()

            var groupedOrder: [String] = []
            var groupedDownloads: [String: (comic: ComicSummary, chapters: [ChapterDownloadInfo])] = [:]
            for info in downloaded.reversed() {
                let key = info.comic.identity.key
                if var existing = groupedDownloads[key] {
                    existing.chapters.append(info)
                    groupedDownloads[key] = existing
                } else {
                    groupedOrder.append(key)
                    groupedDownloads[key] = (comic: info.comic, chapters: [info])
                }
            }
            let downloadedItems: [LocalComicItem] = groupedOrder.compactMap { key in
                guard let entry = groupedDownloads[key] else { return nil }
                let sortedChapters = entry.chapters.sorted { $0.chapter.order < $1.chapter.order }
                return .downloaded(comic: entry.comic, chapters: sortedChapters)
            }
            let combinedLocalItems: [LocalComicItem] = downloadedItems + imported.map { .imported($0) }

            previews = HomePreviews(
                history: Array(history.prefix(previewLimit)),
                readLater: Array(readLater.prefix(previewLimit)),
                localComics: Array(imported.prefix(previewLimit)),
                localItems: Array(combinedLocalItems.prefix(previewLimit)),
                imageFavorites: Array(imageFavorites.prefix(previewLimit)),
                following: Array(following.prefix(previewLimit))
            )

            localComicCount = imported.count + groupedDownloads.count
            activeDownloadCount = tasks.filter { $0.state == .queued || $0.state == .downloading }.count
        } catch {
            self.error = String(describing: error)
        }
    }

    public func setCardVisible(_ card: HomeCard, _ visible: Bool) async throws {
        try await homePreferences.setVisible(card, visible)
        preferences = await homePreferences.load()
        rebuildCards()
    }

    public func setCardThumbnails(_ card: HomeCard, _ shown: Bool) async throws {
        try await homePreferences.setThumbnails(card, shown)
        preferences = await homePreferences.load()
        rebuildCards()
    }

    public func reorderCards(from oldIndex: Int, to newIndex: Int) async throws {
        try await homePreferences.reorder(from: oldIndex, to: newIndex)
        preferences = await homePreferences.load()
        rebuildCards()
    }

    private func rebuildCards() {
        visibleCards = preferences.order
            .filter { preferences.isVisible($0) }
            .map { HomeCardEntry(card: $0, showsThumbnails: preferences.showsThumbnails($0)) }
    }
}

// MARK: - FavoritesViewModel

/// Presentation state and actions for local favorite lists.
public actor FavoritesViewModel {
    private let favoritesRepository: FavoritesRepository
    private let historyRepository: HistoryRepository
    private let snapshotRepository: ComicSnapshotRepository?

    public private(set) var snapshot: FavoritesSnapshot = FavoritesSnapshot()
    public private(set) var selectedListId: Int?
    public private(set) var viewSettings: FavoriteViewSettings = FavoriteViewSettings()
    public private(set) var searchQuery: String = ""
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var displayedComics: [FavoriteComic] = []
    public private(set) var historyByKey: [String: HistoryEntry] = [:]
    public private(set) var displays: [String: SourceDisplay] = [:]
    public private(set) var error: String?

    public init(
        favoritesRepository: FavoritesRepository,
        historyRepository: HistoryRepository,
        snapshotRepository: ComicSnapshotRepository? = nil
    ) {
        self.favoritesRepository = favoritesRepository
        self.historyRepository = historyRepository
        self.snapshotRepository = snapshotRepository
    }

    public func load() async {
        error = nil
        do {
            snapshot = try await favoritesRepository.load()
            let history = try await historyRepository.list()
            historyByKey = Dictionary(uniqueKeysWithValues: history.map { ($0.identity.key, $0) })
            if let snapshotRepository {
                displays = try await snapshotRepository.loadDisplays()
            }
            if selectedListId == nil {
                selectedListId = snapshot.lastVisitedListId
            }
            if let currentId = selectedListId, !snapshot.lists.contains(where: { $0.id == currentId }) {
                selectedListId = nil
            }
            viewSettings = try await favoritesRepository.view(key: currentViewKey())
            recomputeDisplayed()
        } catch {
            self.error = String(describing: error)
        }
    }

    public func selectList(_ listId: Int?) async throws {
        selectedListId = listId
        try await favoritesRepository.rememberList(id: listId)
        viewSettings = try await favoritesRepository.view(key: currentViewKey())
        selection.clear()
        recomputeDisplayed()
    }

    public func setSearchQuery(_ query: String) {
        searchQuery = query
        recomputeDisplayed()
    }

    public func setViewSettings(_ settings: FavoriteViewSettings) async throws {
        viewSettings = settings
        try await favoritesRepository.saveView(key: currentViewKey(), settings: settings)
        recomputeDisplayed()
    }

    public func toggleReadState(_ state: FavoriteReadState) async throws {
        var nextStates = viewSettings.states
        if nextStates.contains(state) {
            nextStates.remove(state)
        } else {
            nextStates.insert(state)
        }
        try await setViewSettings(viewSettings.with(states: nextStates))
    }

    public func setSort(_ sort: FavoriteSort) async throws {
        try await setViewSettings(viewSettings.with(sort: sort))
    }

    public func createList(name: String) async throws -> Int {
        let id = try await favoritesRepository.createList(name: name)
        await load()
        return id
    }

    public func renameList(id: Int, name: String) async throws {
        try await favoritesRepository.renameList(id: id, name: name)
        await load()
    }

    public func deleteList(id: Int) async throws {
        try await favoritesRepository.deleteList(id: id)
        if selectedListId == id {
            selectedListId = nil
            try await favoritesRepository.rememberList(id: nil)
        }
        await load()
    }

    public func reorderLists(ids: [Int]) async throws {
        try await favoritesRepository.reorderLists(ids: ids)
        await load()
    }

    public func reorderComics(listId: Int, keys: [String]) async throws {
        try await favoritesRepository.reorderComics(listId: listId, keys: keys)
        await load()
    }

    public func removeComic(identity: ComicIdentity, from listId: Int? = nil) async throws {
        try await favoritesRepository.remove(identity: identity, from: listId)
        selection.selected.remove(identity.key)
        await load()
    }

    public func removeSelected() async throws {
        let targets = displayedComics.filter { selection.contains($0.identity.key) }
        for comic in targets {
            try await favoritesRepository.remove(identity: comic.identity, from: selectedListId)
        }
        selection.clear()
        await load()
    }

    @discardableResult
    public func copyToLocal(
        comics: [ComicSummary],
        targetListId: Int? = nil,
        newListName: String? = nil
    ) async throws -> Int {
        let listId = try await favoritesRepository.copyToLocal(
            comics: comics,
            targetListId: targetListId,
            newListName: newListName
        )
        await load()
        return listId
    }

    public func toggleSelection(_ key: String) {
        selection.toggle(key)
    }

    public func selectAllDisplayed() {
        selection.selectAll(displayedComics.map { $0.identity.key })
    }

    public func clearSelection() {
        selection.clear()
    }

    public func invertSelection() {
        selection.invert(among: displayedComics.map { $0.identity.key })
    }

    private func currentViewKey() -> String {
        if let selectedListId {
            return "list:\(selectedListId)"
        }
        return "all"
    }

    private func recomputeDisplayed() {
        let base = snapshot.inList(selectedListId)
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = base.filter { comic in
            let history = historyByKey[comic.identity.key]
            guard viewSettings.includes(history) else { return false }
            guard !needle.isEmpty else { return true }
            if comic.title.lowercased().contains(needle) { return true }
            let summary = snapshot.summary(for: comic)
            if authorText(for: summary).lowercased().contains(needle) { return true }
            return false
        }

        let membershipTime: [String: Int64]
        if let selectedListId {
            var map: [String: Int64] = [:]
            for member in snapshot.memberships where member.listId == selectedListId {
                map[member.identity.key] = member.addedAt
            }
            membershipTime = map
        } else {
            membershipTime = Dictionary(uniqueKeysWithValues: snapshot.comics.map { ($0.identity.key, $0.addedAt) })
        }

        let customRanks: [String: Int]
        if let selectedListId, let order = snapshot.customOrders[selectedListId] {
            customRanks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        } else {
            customRanks = [:]
        }

        displayedComics = filtered.sorted { lhs, rhs in
            let leftKey = lhs.identity.key
            let rightKey = rhs.identity.key
            switch viewSettings.sort {
            case .custom:
                let leftRank = customRanks[leftKey] ?? Int.max
                let rightRank = customRanks[rightKey] ?? Int.max
                if leftRank != rightRank { return leftRank < rightRank }
                return (membershipTime[leftKey] ?? lhs.addedAt) > (membershipTime[rightKey] ?? rhs.addedAt)
            case .titleAscending:
                return NaturalCompare.compare(lhs.title, rhs.title) == .orderedAscending
            case .titleDescending:
                return NaturalCompare.compare(lhs.title, rhs.title) == .orderedDescending
            case .newest:
                return (membershipTime[leftKey] ?? lhs.addedAt) > (membershipTime[rightKey] ?? rhs.addedAt)
            case .oldest:
                return (membershipTime[leftKey] ?? lhs.addedAt) < (membershipTime[rightKey] ?? rhs.addedAt)
            case .author:
                let leftAuthor = authorText(for: snapshot.summary(for: lhs))
                let rightAuthor = authorText(for: snapshot.summary(for: rhs))
                let cmp = NaturalCompare.compare(leftAuthor, rightAuthor)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return NaturalCompare.compare(lhs.title, rhs.title) == .orderedAscending
            }
        }
    }

    private func authorText(for summary: ComicSummary) -> String {
        if let authors = summary.fields["authors"], !authors.items.isEmpty {
            return authors.items.compactMap(\.text).joined(separator: ", ")
        }
        if let display = displays[summary.sourceId],
            let authorKey = display.fields.first(where: { $0.value.role == "author" })?.key,
            let field = summary.fields[authorKey],
            !field.items.isEmpty
        {
            return field.items.compactMap(\.text).joined(separator: ", ")
        }
        return ""
    }
}

// MARK: - FollowingViewModel

/// Presentation state and actions for followed comics and chapter updates.
public actor FollowingViewModel {
    private let followingRepository: FollowingRepository
    private let followingPreferences: FollowingPreferences

    public private(set) var entries: [FollowingEntry] = []
    public private(set) var updatedEntries: [FollowingEntry] = []
    public private(set) var otherEntries: [FollowingEntry] = []
    public private(set) var autoCheck: Bool = false
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var error: String?

    public init(followingRepository: FollowingRepository, followingPreferences: FollowingPreferences) {
        self.followingRepository = followingRepository
        self.followingPreferences = followingPreferences
    }

    public func load() async {
        error = nil
        autoCheck = await followingPreferences.isEnabled()
        do {
            entries = try await followingRepository.list()
            updatedEntries = entries.filter(\.hasUpdates)
            otherEntries = entries.filter { !$0.hasUpdates }
        } catch {
            self.error = String(describing: error)
        }
    }

    public func setAutoCheck(_ value: Bool) async throws {
        try await followingPreferences.setEnabled(value)
        autoCheck = value
    }

    public func remove(identities: [ComicIdentity]) async throws {
        try await followingRepository.delete(identities: identities)
        for identity in identities {
            selection.selected.remove(identity.key)
        }
        await load()
    }

    public func removeSelected() async throws {
        let identities =
            entries
            .filter { selection.contains($0.comic.identity.key) }
            .map(\.comic.identity)
        guard !identities.isEmpty else { return }
        try await followingRepository.delete(identities: identities)
        selection.clear()
        await load()
    }

    public func markOpened(identity: ComicIdentity, chapterId: String) async throws {
        try await followingRepository.opened(identity: identity, chapterId: chapterId)
        await load()
    }

    public func toggleSelection(_ key: String) {
        selection.toggle(key)
    }

    public func selectAll() {
        selection.selectAll(entries.map { $0.comic.identity.key })
    }

    public func clearSelection() {
        selection.clear()
    }

    public func invertSelection() {
        selection.invert(among: entries.map { $0.comic.identity.key })
    }
}

// MARK: - HistoryViewModel

/// Presentation state and actions for reading history.
public actor HistoryViewModel {
    private let historyRepository: HistoryRepository

    public private(set) var entries: [HistoryEntry] = []
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var error: String?

    public init(historyRepository: HistoryRepository) {
        self.historyRepository = historyRepository
    }

    public func load() async {
        error = nil
        do {
            entries = try await historyRepository.list()
        } catch {
            self.error = String(describing: error)
        }
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await historyRepository.delete(identities: identities)
        for identity in identities {
            selection.selected.remove(identity.key)
        }
        await load()
    }

    public func deleteSelected() async throws {
        let identities =
            entries
            .filter { selection.contains($0.identity.key) }
            .map(\.identity)
        guard !identities.isEmpty else { return }
        try await historyRepository.delete(identities: identities)
        selection.clear()
        await load()
    }

    public func deleteAll() async throws {
        let identities = entries.map(\.identity)
        guard !identities.isEmpty else { return }
        try await historyRepository.delete(identities: identities)
        selection.clear()
        await load()
    }

    public func toggleSelection(_ key: String) {
        selection.toggle(key)
    }

    public func selectAll() {
        selection.selectAll(entries.map { $0.identity.key })
    }

    public func clearSelection() {
        selection.clear()
    }

    public func invertSelection() {
        selection.invert(among: entries.map { $0.identity.key })
    }
}

// MARK: - ReadLaterViewModel

/// Presentation state and actions for the read-later queue.
public actor ReadLaterViewModel {
    private let readLaterRepository: ReadLaterRepository

    public private(set) var entries: [ReadLaterEntry] = []
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var error: String?

    public init(readLaterRepository: ReadLaterRepository) {
        self.readLaterRepository = readLaterRepository
    }

    public func load() async {
        error = nil
        do {
            entries = try await readLaterRepository.list()
        } catch {
            self.error = String(describing: error)
        }
    }

    public func add(_ entry: ReadLaterEntry) async throws {
        try await readLaterRepository.add(entry)
        await load()
    }

    public func remove(identities: [ComicIdentity]) async throws {
        try await readLaterRepository.delete(identities: identities)
        for identity in identities {
            selection.selected.remove(identity.key)
        }
        await load()
    }

    public func removeSelected() async throws {
        let identities =
            entries
            .filter { selection.contains($0.identity.key) }
            .map(\.identity)
        guard !identities.isEmpty else { return }
        try await readLaterRepository.delete(identities: identities)
        selection.clear()
        await load()
    }

    public func toggleSelection(_ key: String) {
        selection.toggle(key)
    }

    public func selectAll() {
        selection.selectAll(entries.map { $0.identity.key })
    }

    public func clearSelection() {
        selection.clear()
    }

    public func invertSelection() {
        selection.invert(among: entries.map { $0.identity.key })
    }
}

// MARK: - ImageFavoritesViewModel

public struct ImageFavoriteComicFilter: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// Presentation state and actions for favorited reader pages.
public actor ImageFavoritesViewModel {
    private let imageFavoritesRepository: ImageFavoritesRepository
    private let preferences: ImageFavoritesPreferences

    public private(set) var allItems: [ImageFavorite] = []
    public private(set) var filteredItems: [ImageFavorite] = []
    public private(set) var selectedSourceId: String?
    public private(set) var selectedComicKey: String?
    public private(set) var availableSources: [String] = []
    public private(set) var availableComics: [ImageFavoriteComicFilter] = []
    public private(set) var isMasonryLayout: Bool = false
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var viewerIndex: Int?
    public private(set) var error: String?

    public init(
        imageFavoritesRepository: ImageFavoritesRepository,
        preferences: ImageFavoritesPreferences
    ) {
        self.imageFavoritesRepository = imageFavoritesRepository
        self.preferences = preferences
    }

    public func load() async {
        error = nil
        isMasonryLayout = await preferences.loadMasonry()
        do {
            allItems = try await imageFavoritesRepository.list()
            recomputeFilters()
            applyFilter()
        } catch {
            self.error = String(describing: error)
        }
    }

    public func setSourceFilter(_ sourceId: String?) {
        selectedSourceId = sourceId
        if let selectedComicKey,
            !allItems.contains(where: {
                (sourceId == nil || $0.comic.sourceId == sourceId) && $0.comic.identity.key == selectedComicKey
            })
        {
            self.selectedComicKey = nil
        }
        recomputeFilters()
        applyFilter()
    }

    public func setComicFilter(_ comicKey: String?) {
        selectedComicKey = comicKey
        applyFilter()
    }

    public func toggleLayout() async throws {
        try await setMasonryLayout(!isMasonryLayout)
    }

    public func setMasonryLayout(_ value: Bool) async throws {
        try await preferences.setMasonry(value)
        isMasonryLayout = value
    }

    public func openViewer(at index: Int) {
        guard filteredItems.indices.contains(index) else { return }
        viewerIndex = index
    }

    public func nextViewerItem() {
        guard let current = viewerIndex, current + 1 < filteredItems.count else { return }
        viewerIndex = current + 1
    }

    public func previousViewerItem() {
        guard let current = viewerIndex, current > 0 else { return }
        viewerIndex = current - 1
    }

    public func closeViewer() {
        viewerIndex = nil
    }

    public func remove(_ item: ImageFavorite) async throws {
        try await imageFavoritesRepository.remove(item)
        selection.selected.remove(item.key)
        await load()
    }

    public func removeSelected() async throws {
        let targets = filteredItems.filter { selection.contains($0.key) }
        for item in targets {
            try await imageFavoritesRepository.remove(item)
        }
        selection.clear()
        await load()
    }

    public func toggleSelection(_ key: String) {
        selection.toggle(key)
    }

    public func selectAll() {
        selection.selectAll(filteredItems.map(\.key))
    }

    public func clearSelection() {
        selection.clear()
    }

    public func invertSelection() {
        selection.invert(among: filteredItems.map(\.key))
    }

    private func recomputeFilters() {
        var sources: Set<String> = []
        var comicsByKey: [String: String] = [:]
        for item in allItems {
            sources.insert(item.comic.sourceId)
            if selectedSourceId == nil || item.comic.sourceId == selectedSourceId {
                comicsByKey[item.comic.identity.key] = item.comic.title
            }
        }
        availableSources = sources.sorted()
        availableComics =
            comicsByKey
            .map { ImageFavoriteComicFilter(id: $0.key, title: $0.value) }
            .sorted { NaturalCompare.compare($0.title, $1.title) == .orderedAscending }
    }

    private func applyFilter() {
        filteredItems = allItems.filter { item in
            if let selectedSourceId, item.comic.sourceId != selectedSourceId {
                return false
            }
            if let selectedComicKey, item.comic.identity.key != selectedComicKey {
                return false
            }
            return true
        }
        if let viewerIndex, !filteredItems.indices.contains(viewerIndex) {
            self.viewerIndex = filteredItems.isEmpty ? nil : filteredItems.count - 1
        }
    }
}
