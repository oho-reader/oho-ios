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
    private var viewSettingsByKey: [String: FavoriteViewSettings] = [:]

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
            var cachedViews: [String: FavoriteViewSettings] = [:]
            cachedViews["all"] = try await favoritesRepository.view(key: "all")
            for list in snapshot.lists {
                let key = "list:\(list.id)"
                cachedViews[key] = try await favoritesRepository.view(key: key)
            }
            viewSettingsByKey = cachedViews
            viewSettings = cachedViews[currentViewKey()] ?? FavoriteViewSettings()
            recomputeDisplayed()
        } catch {
            self.error = String(describing: error)
        }
    }

    /// Switches the active folder purely in memory using cached snapshot and view settings
    /// so UI folder switches render immediately without waiting on SQLite I/O.
    public func selectListInMemory(_ listId: Int?) -> (displayed: [FavoriteComic], viewSettings: FavoriteViewSettings) {
        selectedListId = listId
        viewSettings = viewSettingsByKey[currentViewKey()] ?? FavoriteViewSettings()
        selection.clear()
        recomputeDisplayed()
        return (displayedComics, viewSettings)
    }

    /// Persists the last-visited folder and ensures its view settings are hydrated if not cached.
    public func persistSelectedList(_ listId: Int?) async throws {
        try await favoritesRepository.rememberList(id: listId)
        let key = listId.map { "list:\($0)" } ?? "all"
        if viewSettingsByKey[key] == nil {
            let loaded = try await favoritesRepository.view(key: key)
            viewSettingsByKey[key] = loaded
            if selectedListId == listId, viewSettings != loaded {
                viewSettings = loaded
                recomputeDisplayed()
            }
        }
    }

    public func selectList(_ listId: Int?) async throws {
        _ = selectListInMemory(listId)
        try await persistSelectedList(listId)
    }

    public func setSearchQuery(_ query: String) {
        searchQuery = query
        recomputeDisplayed()
    }

    public func setViewSettings(_ settings: FavoriteViewSettings) async throws {
        viewSettings = settings
        let key = currentViewKey()
        viewSettingsByKey[key] = settings
        try await favoritesRepository.saveView(key: key, settings: settings)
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
    public struct State: Sendable, Equatable {
        public var entries: [FollowingEntry]
        public var updatedEntries: [FollowingEntry]
        public var otherEntries: [FollowingEntry]
        public var autoCheck: Bool
        public var isChecking: Bool
        public var hasLoaded: Bool
        public var selection: SelectionState<String>
        public var error: String?

        public init(
            entries: [FollowingEntry] = [],
            updatedEntries: [FollowingEntry] = [],
            otherEntries: [FollowingEntry] = [],
            autoCheck: Bool = false,
            isChecking: Bool = false,
            hasLoaded: Bool = false,
            selection: SelectionState<String> = SelectionState(),
            error: String? = nil
        ) {
            self.entries = entries
            self.updatedEntries = updatedEntries
            self.otherEntries = otherEntries
            self.autoCheck = autoCheck
            self.isChecking = isChecking
            self.hasLoaded = hasLoaded
            self.selection = selection
            self.error = error
        }
    }

    private let followingRepository: FollowingRepository
    private let followingPreferences: FollowingPreferences
    private let checkCoordinator: FollowingCheckCoordinator?

    public private(set) var state = State()
    private var broadcaster = StateBroadcaster<State>()

    public init(
        followingRepository: FollowingRepository,
        followingPreferences: FollowingPreferences,
        checkCoordinator: FollowingCheckCoordinator? = nil
    ) {
        self.followingRepository = followingRepository
        self.followingPreferences = followingPreferences
        self.checkCoordinator = checkCoordinator
    }

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func load() async {
        let autoCheck = await followingPreferences.isEnabled()
        updateState {
            $0.error = nil
            $0.autoCheck = autoCheck
        }
        do {
            let entries = try await followingRepository.list()
            let updated = entries.filter(\.hasUpdates)
            let other = entries.filter { !$0.hasUpdates }
            updateState {
                $0.entries = entries
                $0.updatedEntries = updated
                $0.otherEntries = other
                $0.hasLoaded = true
            }
        } catch {
            updateState {
                $0.error = String(describing: error)
                $0.hasLoaded = true
            }
        }
    }

    public func setAutoCheck(_ value: Bool) async throws {
        try await followingPreferences.setEnabled(value)
        updateState { $0.autoCheck = value }
    }

    public func checkAll() async {
        guard let checkCoordinator else { return }
        updateState { $0.isChecking = true }
        _ = try? await checkCoordinator.checkAll()
        updateState { $0.isChecking = false }
        await load()
    }

    public func check(identity: ComicIdentity) async {
        guard let checkCoordinator else { return }
        _ = try? await checkCoordinator.check(identity: identity)
        await load()
    }

    public func remove(identities: [ComicIdentity]) async throws {
        try await followingRepository.delete(identities: identities)
        updateState {
            for identity in identities {
                $0.selection.selected.remove(identity.key)
            }
        }
        await load()
    }

    public func removeSelected() async throws {
        let identities =
            state.entries
            .filter { state.selection.contains($0.comic.identity.key) }
            .map(\.comic.identity)
        guard !identities.isEmpty else { return }
        try await followingRepository.delete(identities: identities)
        updateState { $0.selection.clear() }
        await load()
    }

    public func markOpened(identity: ComicIdentity, chapterId: String) async throws {
        try await followingRepository.opened(identity: identity, chapterId: chapterId)
        await load()
    }

    public func setSelecting(_ active: Bool) {
        updateState {
            if active {
                $0.selection.isActive = true
            } else {
                $0.selection.clear()
            }
        }
    }

    public func toggleSelection(_ key: String) {
        updateState { $0.selection.toggle(key) }
    }

    public func selectAll() {
        updateState { $0.selection.selectAll($0.entries.map { $0.comic.identity.key }) }
    }

    public func clearSelection() {
        updateState { $0.selection.clear() }
    }

    public func clearSelectedItems() {
        updateState { $0.selection.selected.removeAll() }
    }

    public func invertSelection() {
        updateState { $0.selection.invert(among: $0.entries.map { $0.comic.identity.key }) }
    }
}

// MARK: - HistoryViewModel

/// Presentation state and actions for reading history.
public actor HistoryViewModel {
    public struct State: Sendable, Equatable {
        public var entries: [HistoryEntry]
        public var hasLoaded: Bool
        public var selection: SelectionState<String>
        public var error: String?

        public init(
            entries: [HistoryEntry] = [],
            hasLoaded: Bool = false,
            selection: SelectionState<String> = SelectionState(),
            error: String? = nil
        ) {
            self.entries = entries
            self.hasLoaded = hasLoaded
            self.selection = selection
            self.error = error
        }
    }

    private let historyRepository: HistoryRepository
    private let favoritesRepository: FavoritesRepository?
    private let comicRepository: ComicRepository?

    public private(set) var state = State()
    private var broadcaster = StateBroadcaster<State>()

    public init(
        historyRepository: HistoryRepository,
        favoritesRepository: FavoritesRepository? = nil,
        comicRepository: ComicRepository? = nil
    ) {
        self.historyRepository = historyRepository
        self.favoritesRepository = favoritesRepository
        self.comicRepository = comicRepository
    }

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func load() async {
        updateState { $0.error = nil }
        do {
            let entries = try await historyRepository.list()
            updateState {
                $0.entries = entries
                $0.hasLoaded = true
            }
        } catch {
            updateState {
                $0.error = String(describing: error)
                $0.hasLoaded = true
            }
        }
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await historyRepository.delete(identities: identities)
        updateState {
            for identity in identities {
                $0.selection.selected.remove(identity.key)
            }
        }
        await load()
    }

    public func deleteSelected() async throws {
        let identities =
            state.entries
            .filter { state.selection.contains($0.identity.key) }
            .map(\.identity)
        guard !identities.isEmpty else { return }
        try await historyRepository.delete(identities: identities)
        updateState { $0.selection.clear() }
        await load()
    }

    public func favoriteSelected(targetListId: Int? = nil) async throws {
        guard let favoritesRepository else { return }
        let comics =
            state.entries
            .filter { state.selection.contains($0.identity.key) }
            .map(\.summary)
        guard !comics.isEmpty else { return }
        if let targetListId {
            _ = try await favoritesRepository.copyToLocal(comics: comics, targetListId: targetListId)
        } else if let defaultListId = try await favoritesRepository.load().lists.first?.id {
            _ = try await favoritesRepository.copyToLocal(comics: comics, targetListId: defaultListId)
        } else {
            _ = try await favoritesRepository.copyToLocal(comics: comics, newListName: "默认收藏")
        }
    }

    public func refreshSelected() async {
        guard let comicRepository else { return }
        let ids =
            state.entries
            .filter { state.selection.contains($0.identity.key) }
            .map(\.identity)
        for id in ids {
            _ = try? await comicRepository.refreshInformation(identity: id)
        }
        await load()
    }

    public func deleteAll() async throws {
        let identities = state.entries.map(\.identity)
        guard !identities.isEmpty else { return }
        try await historyRepository.delete(identities: identities)
        updateState { $0.selection.clear() }
        await load()
    }

    public func setSelecting(_ active: Bool) {
        updateState {
            if active {
                $0.selection.isActive = true
            } else {
                $0.selection.clear()
            }
        }
    }

    public func toggleSelection(_ key: String) {
        updateState { $0.selection.toggle(key) }
    }

    public func selectAll() {
        updateState { $0.selection.selectAll($0.entries.map { $0.identity.key }) }
    }

    public func clearSelection() {
        updateState { $0.selection.clear() }
    }

    public func clearSelectedItems() {
        updateState { $0.selection.selected.removeAll() }
    }

    public func invertSelection() {
        updateState { $0.selection.invert(among: $0.entries.map { $0.identity.key }) }
    }
}

// MARK: - ReadLaterViewModel

/// Presentation state and actions for the read-later queue.
public actor ReadLaterViewModel {
    public struct State: Sendable, Equatable {
        public var entries: [ReadLaterEntry]
        public var hasLoaded: Bool
        public var selection: SelectionState<String>
        public var error: String?

        public init(
            entries: [ReadLaterEntry] = [],
            hasLoaded: Bool = false,
            selection: SelectionState<String> = SelectionState(),
            error: String? = nil
        ) {
            self.entries = entries
            self.hasLoaded = hasLoaded
            self.selection = selection
            self.error = error
        }
    }

    private let readLaterRepository: ReadLaterRepository
    private let comicRepository: ComicRepository?

    public private(set) var state = State()
    private var broadcaster = StateBroadcaster<State>()

    public init(
        readLaterRepository: ReadLaterRepository,
        comicRepository: ComicRepository? = nil
    ) {
        self.readLaterRepository = readLaterRepository
        self.comicRepository = comicRepository
    }

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func load() async {
        updateState { $0.error = nil }
        do {
            let entries = try await readLaterRepository.list()
            updateState {
                $0.entries = entries
                $0.hasLoaded = true
            }
        } catch {
            updateState {
                $0.error = String(describing: error)
                $0.hasLoaded = true
            }
        }
    }

    public func add(_ entry: ReadLaterEntry) async throws {
        try await readLaterRepository.add(entry)
        await load()
    }

    public func remove(identities: [ComicIdentity]) async throws {
        try await readLaterRepository.delete(identities: identities)
        updateState {
            for identity in identities {
                $0.selection.selected.remove(identity.key)
            }
        }
        await load()
    }

    public func removeSelected() async throws {
        let identities =
            state.entries
            .filter { state.selection.contains($0.identity.key) }
            .map(\.identity)
        guard !identities.isEmpty else { return }
        try await readLaterRepository.delete(identities: identities)
        updateState { $0.selection.clear() }
        await load()
    }

    public func refreshSelected() async {
        guard let comicRepository else { return }
        let ids =
            state.entries
            .filter { state.selection.contains($0.identity.key) }
            .map(\.identity)
        for id in ids {
            _ = try? await comicRepository.refreshInformation(identity: id)
        }
        await load()
    }

    public func setSelecting(_ active: Bool) {
        updateState {
            if active {
                $0.selection.isActive = true
            } else {
                $0.selection.clear()
            }
        }
    }

    public func toggleSelection(_ key: String) {
        updateState { $0.selection.toggle(key) }
    }

    public func selectAll() {
        updateState { $0.selection.selectAll($0.entries.map { $0.identity.key }) }
    }

    public func clearSelection() {
        updateState { $0.selection.clear() }
    }

    public func clearSelectedItems() {
        updateState { $0.selection.selected.removeAll() }
    }

    public func invertSelection() {
        updateState { $0.selection.invert(among: $0.entries.map { $0.identity.key }) }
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
    public struct State: Sendable, Equatable {
        public var allItems: [ImageFavorite]
        public var filteredItems: [ImageFavorite]
        public var selectedSourceId: String?
        public var selectedComicKey: String?
        public var availableSources: [String]
        public var availableComics: [ImageFavoriteComicFilter]
        public var isMasonryLayout: Bool
        public var selection: SelectionState<String>
        public var viewerIndex: Int?
        public var error: String?

        public init(
            allItems: [ImageFavorite] = [],
            filteredItems: [ImageFavorite] = [],
            selectedSourceId: String? = nil,
            selectedComicKey: String? = nil,
            availableSources: [String] = [],
            availableComics: [ImageFavoriteComicFilter] = [],
            isMasonryLayout: Bool = false,
            selection: SelectionState<String> = SelectionState(),
            viewerIndex: Int? = nil,
            error: String? = nil
        ) {
            self.allItems = allItems
            self.filteredItems = filteredItems
            self.selectedSourceId = selectedSourceId
            self.selectedComicKey = selectedComicKey
            self.availableSources = availableSources
            self.availableComics = availableComics
            self.isMasonryLayout = isMasonryLayout
            self.selection = selection
            self.viewerIndex = viewerIndex
            self.error = error
        }
    }

    private let imageFavoritesRepository: ImageFavoritesRepository
    private let preferences: ImageFavoritesPreferences

    public private(set) var state = State()
    private var broadcaster = StateBroadcaster<State>()

    public init(
        imageFavoritesRepository: ImageFavoritesRepository,
        preferences: ImageFavoritesPreferences
    ) {
        self.imageFavoritesRepository = imageFavoritesRepository
        self.preferences = preferences
    }

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func load() async {
        let masonry = await preferences.loadMasonry()
        updateState {
            $0.error = nil
            $0.isMasonryLayout = masonry
        }
        do {
            let items = try await imageFavoritesRepository.list()
            updateState {
                $0.allItems = items
                Self.recomputeFilters(in: &$0)
                Self.applyFilter(in: &$0)
            }
        } catch {
            updateState { $0.error = String(describing: error) }
        }
    }

    public func setSourceFilter(_ sourceId: String?) {
        updateState {
            $0.selectedSourceId = sourceId
            if let selectedComicKey = $0.selectedComicKey,
                !$0.allItems.contains(where: {
                    (sourceId == nil || $0.comic.sourceId == sourceId) && $0.comic.identity.key == selectedComicKey
                })
            {
                $0.selectedComicKey = nil
            }
            Self.recomputeFilters(in: &$0)
            Self.applyFilter(in: &$0)
        }
    }

    public func setComicFilter(_ comicKey: String?) {
        updateState {
            $0.selectedComicKey = comicKey
            Self.applyFilter(in: &$0)
        }
    }

    public func toggleLayout() async throws {
        try await setMasonryLayout(!state.isMasonryLayout)
    }

    public func setMasonryLayout(_ value: Bool) async throws {
        try await preferences.setMasonry(value)
        updateState { $0.isMasonryLayout = value }
    }

    public func openViewer(at index: Int) {
        updateState {
            guard $0.filteredItems.indices.contains(index) else { return }
            $0.viewerIndex = index
        }
    }

    public func nextViewerItem() {
        updateState {
            guard let current = $0.viewerIndex, current + 1 < $0.filteredItems.count else { return }
            $0.viewerIndex = current + 1
        }
    }

    public func previousViewerItem() {
        updateState {
            guard let current = $0.viewerIndex, current > 0 else { return }
            $0.viewerIndex = current - 1
        }
    }

    public func closeViewer() {
        updateState { $0.viewerIndex = nil }
    }

    public func remove(_ item: ImageFavorite) async throws {
        try await imageFavoritesRepository.remove(item)
        updateState { $0.selection.selected.remove(item.key) }
        await load()
    }

    public func removeSelected() async throws {
        let targets = state.filteredItems.filter { state.selection.contains($0.key) }
        for item in targets {
            try await imageFavoritesRepository.remove(item)
        }
        updateState { $0.selection.clear() }
        await load()
    }

    public func selectedItems() -> [ImageFavorite] {
        state.filteredItems.filter { state.selection.contains($0.key) }
    }

    public func setSelecting(_ active: Bool) {
        updateState {
            if active {
                $0.selection.isActive = true
            } else {
                $0.selection.clear()
            }
        }
    }

    public func toggleSelection(_ key: String) {
        updateState { $0.selection.toggle(key) }
    }

    public func selectAll() {
        updateState { $0.selection.selectAll($0.filteredItems.map(\.key)) }
    }

    public func clearSelection() {
        updateState { $0.selection.clear() }
    }

    public func clearSelectedItems() {
        updateState { $0.selection.selected.removeAll() }
    }

    public func invertSelection() {
        updateState { $0.selection.invert(among: $0.filteredItems.map(\.key)) }
    }

    private static func recomputeFilters(in state: inout State) {
        var sources: Set<String> = []
        var comicsByKey: [String: String] = [:]
        for item in state.allItems {
            sources.insert(item.comic.sourceId)
            if state.selectedSourceId == nil || item.comic.sourceId == state.selectedSourceId {
                comicsByKey[item.comic.identity.key] = item.comic.title
            }
        }
        state.availableSources = sources.sorted()
        state.availableComics =
            comicsByKey
            .map { ImageFavoriteComicFilter(id: $0.key, title: $0.value) }
            .sorted { NaturalCompare.compare($0.title, $1.title) == .orderedAscending }
    }

    private static func applyFilter(in state: inout State) {
        state.filteredItems = state.allItems.filter { item in
            if let selectedSourceId = state.selectedSourceId, item.comic.sourceId != selectedSourceId {
                return false
            }
            if let selectedComicKey = state.selectedComicKey, item.comic.identity.key != selectedComicKey {
                return false
            }
            return true
        }
        if let viewerIndex = state.viewerIndex, !state.filteredItems.indices.contains(viewerIndex) {
            state.viewerIndex = state.filteredItems.isEmpty ? nil : state.filteredItems.count - 1
        }
    }
}
