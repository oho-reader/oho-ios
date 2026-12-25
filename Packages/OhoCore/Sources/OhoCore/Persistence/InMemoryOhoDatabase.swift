import Foundation

/// Transactional in-memory reference database with optional JSON file persistence.
/// Vends lightweight `Sendable` store handles backed by the same isolated actor state,
/// enforcing all relational invariants from `oho`.
public actor InMemoryOhoDatabase {
    private struct StoredFavoriteList: Codable, Sendable {
        var id: Int
        var name: String
        var sortOrder: Int
    }

    private struct StoredFavoriteMembership: Codable, Sendable {
        var listId: Int
        var source: String
        var comicId: String
        var addedAt: Int64
        var sortOrder: Int

        var identity: ComicIdentity { ComicIdentity(source, comicId) }
        var identityKey: String { identity.key }
    }

    private struct State: Codable, Sendable {
        var nextListId: Int = 1
        var lastTimestampMicros: Int64 = 0
        var snapshots: [String: ComicSummary] = [:]
        var displays: [String: SourceDisplay] = [:]
        var favoriteLists: [Int: StoredFavoriteList] = [:]
        var favoriteComics: [String: FavoriteComic] = [:]
        var favoriteMemberships: [String: StoredFavoriteMembership] = [:]
        var favoriteViews: [String: FavoriteViewSettings] = [:]
        var lastVisitedListId: Int?
        var history: [String: HistoryEntry] = [:]
        var readLater: [String: ReadLaterEntry] = [:]
        var following: [String: FollowingEntry] = [:]
        var imageFavorites: [String: ImageFavorite] = [:]
        var localComics: [String: ImportedComic] = [:]
        var downloadTasks: [DownloadTask] = []
        var downloadedChapters: [String: ChapterDownloadInfo] = [:]
        var sources: [String: StoredSourceRecord] = [:]
        var sourceRepositories: [String: SourceRepositoryConfig] = [:]
        var sourceSettings: [String: [String: StoredSourceSetting]] = [:]
        var sourceState: [String: [String: JSONValue]] = [:]
    }

    private let persistenceURL: URL?
    private var state: State

    private var favoritesWatchers: [UUID: AsyncStream<FavoritesSnapshot>.Continuation] = [:]
    private var historyWatchers: [UUID: AsyncStream<[HistoryEntry]>.Continuation] = [:]
    private var readLaterWatchers: [UUID: AsyncStream<[ReadLaterEntry]>.Continuation] = [:]
    private var followingWatchers: [UUID: AsyncStream<[FollowingEntry]>.Continuation] = [:]
    private var imageFavoritesWatchers: [UUID: AsyncStream<[ImageFavorite]>.Continuation] = [:]
    private var importedComicsWatchers: [UUID: AsyncStream<[ImportedComic]>.Continuation] = [:]

    public init(persistenceURL: URL? = nil) throws {
        self.persistenceURL = persistenceURL
        if let persistenceURL, FileManager.default.fileExists(atPath: persistenceURL.path) {
            let data = try Data(contentsOf: persistenceURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            self.state = try decoder.decode(State.self, from: data)
        } else {
            self.state = State()
        }
    }

    // MARK: - Store Handles

    public nonisolated var snapshots: InMemoryComicSnapshotsStore {
        InMemoryComicSnapshotsStore(database: self)
    }

    public nonisolated var favorites: InMemoryFavoritesStore {
        InMemoryFavoritesStore(database: self)
    }

    public nonisolated var history: InMemoryHistoryStore {
        InMemoryHistoryStore(database: self)
    }

    public nonisolated var readLater: InMemoryReadLaterStore {
        InMemoryReadLaterStore(database: self)
    }

    public nonisolated var following: InMemoryFollowingStore {
        InMemoryFollowingStore(database: self)
    }

    public nonisolated var imageFavorites: InMemoryImageFavoritesStore {
        InMemoryImageFavoritesStore(database: self)
    }

    public nonisolated var importedComics: InMemoryImportedComicsStore {
        InMemoryImportedComicsStore(database: self)
    }

    public nonisolated var downloads: InMemoryDownloadsStore {
        InMemoryDownloadsStore(database: self)
    }

    public nonisolated var sources: InMemorySourcesStore {
        InMemorySourcesStore(database: self)
    }

    public nonisolated var sourceRepositories: InMemorySourceRepositoriesStore {
        InMemorySourceRepositoriesStore(database: self)
    }

    public nonisolated var backup: InMemoryBackupStore {
        InMemoryBackupStore(database: self)
    }

    // MARK: - Helpers

    private func nextTimestampMicros() -> Int64 {
        let now = Int64(Date().timeIntervalSince1970 * 1_000_000)
        let next = now > state.lastTimestampMicros ? now : state.lastTimestampMicros + 1
        state.lastTimestampMicros = next
        return next
    }

    private func persistIfNeeded() throws {
        guard let persistenceURL else { return }
        let directory = persistenceURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: persistenceURL, options: .atomic)
    }

    private static func membershipKey(listId: Int, identityKey: String) -> String {
        "\(listId):\(identityKey)"
    }

    private func seedSnapshotIfMissing(_ summary: ComicSummary) {
        let key = summary.identity.key
        state.snapshots[key] = PersistenceHydration.mergeSeedSnapshot(
            existing: state.snapshots[key],
            incoming: summary
        )
    }

    private func cleanOrphanFavoriteComics() {
        let referencedKeys = Set(state.favoriteMemberships.values.map(\.identityKey))
        state.favoriteComics = state.favoriteComics.filter { referencedKeys.contains($0.key) }
    }

    // MARK: - Comic Snapshots Operations

    fileprivate func saveSnapshot(_ summary: ComicSummary) throws {
        state.snapshots[summary.identity.key] = summary
        try persistIfNeeded()
        notifySnapshotDependents()
    }

    fileprivate func loadSnapshot(identity: ComicIdentity) -> ComicSummary? {
        state.snapshots[identity.key]
    }

    fileprivate func loadSnapshots(identities: [ComicIdentity]) -> [String: ComicSummary] {
        var result: [String: ComicSummary] = [:]
        for identity in identities {
            let key = identity.key
            if let summary = state.snapshots[key] {
                result[key] = summary
            }
        }
        return result
    }

    fileprivate func saveDisplay(sourceId: String, display: SourceDisplay) throws {
        state.displays[sourceId] = display
        try persistIfNeeded()
    }

    fileprivate func loadDisplay(sourceId: String) -> SourceDisplay? {
        state.displays[sourceId]
    }

    fileprivate func loadAllDisplays() -> [String: SourceDisplay] {
        state.displays
    }

    // MARK: - Favorites Operations

    fileprivate func loadFavoritesSnapshot() -> FavoritesSnapshot {
        let lists = state.favoriteLists.values
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.id < rhs.id
            }
            .map { FavoriteList(id: $0.id, name: $0.name) }

        let comics = state.favoriteComics.values
            .sorted { lhs, rhs in
                if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
                if lhs.source != rhs.source { return lhs.source < rhs.source }
                return lhs.comicId < rhs.comicId
            }
            .map { comic in
                let hydratedTitle = state.snapshots[comic.identity.key]?.title ?? comic.title
                return FavoriteComic(
                    source: comic.source,
                    comicId: comic.comicId,
                    title: hydratedTitle,
                    addedAt: comic.addedAt
                )
            }

        var summaries: [String: ComicSummary] = [:]
        for comic in comics {
            let key = comic.identity.key
            if let snapshot = state.snapshots[key] {
                summaries[key] = snapshot
            }
        }

        let storedMemberships = Array(state.favoriteMemberships.values)
        var byList: [Int: [StoredFavoriteMembership]] = [:]
        for membership in storedMemberships {
            byList[membership.listId, default: []].append(membership)
        }
        var customOrders: [Int: [String]] = [:]
        for list in lists {
            let sorted = (byList[list.id] ?? []).sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.identityKey < rhs.identityKey
            }
            customOrders[list.id] = sorted.map(\.identityKey)
        }

        let memberships = storedMemberships.map {
            FavoriteMembership(listId: $0.listId, source: $0.source, comicId: $0.comicId, addedAt: $0.addedAt)
        }

        return FavoritesSnapshot(
            lists: lists,
            comics: comics,
            memberships: memberships,
            lastVisitedListId: state.lastVisitedListId,
            summaries: summaries,
            customOrders: customOrders
        )
    }

    fileprivate func registerFavoritesWatcher(id: UUID, continuation: AsyncStream<FavoritesSnapshot>.Continuation) {
        guard !Task.isCancelled else { return }
        favoritesWatchers[id] = continuation
        continuation.yield(loadFavoritesSnapshot())
    }

    fileprivate func unregisterFavoritesWatcher(id: UUID) {
        favoritesWatchers.removeValue(forKey: id)
    }

    fileprivate func createFavoriteList(name: String) throws -> Int {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PersistenceError("收藏列表名称不能为空")
        }
        if state.favoriteLists.values.contains(where: { $0.name == trimmed }) {
            throw PersistenceError("收藏列表名称已存在")
        }
        let maxOrder = state.favoriteLists.values.map(\.sortOrder).max() ?? -1
        let id = state.nextListId
        state.nextListId += 1
        state.favoriteLists[id] = StoredFavoriteList(id: id, name: trimmed, sortOrder: maxOrder + 1)
        try persistIfNeeded()
        notifyFavorites()
        return id
    }

    fileprivate func renameFavoriteList(id: Int, name: String) throws {
        guard var list = state.favoriteLists[id] else {
            throw PersistenceError("收藏列表已不存在")
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PersistenceError("收藏列表名称不能为空")
        }
        if state.favoriteLists.values.contains(where: { $0.id != id && $0.name == trimmed }) {
            throw PersistenceError("收藏列表名称已存在")
        }
        list.name = trimmed
        state.favoriteLists[id] = list
        try persistIfNeeded()
        notifyFavorites()
    }

    fileprivate func deleteFavoriteList(id: Int) throws {
        state.favoriteMemberships = state.favoriteMemberships.filter { $0.value.listId != id }
        state.favoriteLists.removeValue(forKey: id)
        if state.lastVisitedListId == id {
            state.lastVisitedListId = nil
        }
        cleanOrphanFavoriteComics()
        try persistIfNeeded()
        notifyFavorites()
    }

    fileprivate func reorderFavoriteLists(ids: [Int]) throws {
        let existingIds = Set(state.favoriteLists.keys)
        guard ids.count == existingIds.count, Set(ids) == existingIds else {
            throw PersistenceError("收藏文件夹已变化，请重新打开排序")
        }
        for (index, id) in ids.enumerated() {
            state.favoriteLists[id]?.sortOrder = index
        }
        try persistIfNeeded()
        notifyFavorites()
    }

    fileprivate func rememberFavoriteList(id: Int?) throws {
        if let id {
            guard state.favoriteLists[id] != nil else {
                throw PersistenceError("收藏列表已不存在")
            }
        }
        state.lastVisitedListId = id
        try persistIfNeeded()
        notifyFavorites()
    }

    fileprivate func addFavoriteComic(_ item: FavoriteItem, to listIds: Set<Int>) throws {
        for listId in listIds {
            guard state.favoriteLists[listId] != nil else {
                throw PersistenceError("收藏列表已不存在")
            }
        }
        let summary =
            item.summary
            ?? ComicSummary(
                sourceId: item.identity.source,
                id: item.identity.id,
                title: item.title
            )
        seedSnapshotIfMissing(summary)

        let key = item.identity.key
        if state.favoriteComics[key] == nil {
            state.favoriteComics[key] = FavoriteComic(
                source: item.identity.source,
                comicId: item.identity.id,
                title: item.title,
                addedAt: nextTimestampMicros()
            )
        }

        for listId in listIds {
            let memberKey = Self.membershipKey(listId: listId, identityKey: key)
            guard state.favoriteMemberships[memberKey] == nil else { continue }
            let maxOrder =
                state.favoriteMemberships.values
                .filter { $0.listId == listId }
                .map(\.sortOrder)
                .max() ?? -1
            state.favoriteMemberships[memberKey] = StoredFavoriteMembership(
                listId: listId,
                source: item.identity.source,
                comicId: item.identity.id,
                addedAt: nextTimestampMicros(),
                sortOrder: maxOrder + 1
            )
        }
        try persistIfNeeded()
        notifyFavorites()
    }

    fileprivate func setFavoriteComicLists(_ item: FavoriteItem, listIds: Set<Int>) throws {
        for listId in listIds {
            guard state.favoriteLists[listId] != nil else {
                throw PersistenceError("收藏列表已不存在")
            }
        }
        let key = item.identity.key
        state.favoriteMemberships = state.favoriteMemberships.filter { entry in
            entry.value.identityKey != key || listIds.contains(entry.value.listId)
        }
        if !listIds.isEmpty {
            try addFavoriteComic(item, to: listIds)
        } else {
            cleanOrphanFavoriteComics()
            try persistIfNeeded()
            notifyFavorites()
        }
    }

    fileprivate func removeFavoriteComic(identity: ComicIdentity, from listId: Int?) throws {
        let key = identity.key
        state.favoriteMemberships = state.favoriteMemberships.filter { entry in
            guard entry.value.identityKey == key else { return true }
            if let listId {
                return entry.value.listId != listId
            }
            return false
        }
        cleanOrphanFavoriteComics()
        try persistIfNeeded()
        notifyFavorites()
    }

    fileprivate func reorderFavoriteComics(listId: Int, keys: [String]) throws {
        guard state.favoriteLists[listId] != nil else {
            throw PersistenceError("收藏列表已不存在")
        }
        let currentKeys = Set(
            state.favoriteMemberships.values
                .filter { $0.listId == listId }
                .map(\.identityKey)
        )
        guard keys.count == currentKeys.count, Set(keys) == currentKeys else {
            throw PersistenceError("收藏内容已变化，请重新打开排序")
        }
        for (index, key) in keys.enumerated() {
            let memberKey = Self.membershipKey(listId: listId, identityKey: key)
            state.favoriteMemberships[memberKey]?.sortOrder = index
        }
        try persistIfNeeded()
        notifyFavorites()
    }

    fileprivate func loadFavoriteView(key: String) -> FavoriteViewSettings {
        state.favoriteViews[key] ?? FavoriteViewSettings()
    }

    fileprivate func saveFavoriteView(key: String, settings: FavoriteViewSettings) throws {
        state.favoriteViews[key] = settings
        try persistIfNeeded()
    }

    // MARK: - History Operations

    private func hydrateHistory(_ entry: HistoryEntry) -> HistoryEntry {
        PersistenceHydration.hydrateHistory(entry, snapshot: state.snapshots[entry.identity.key])
    }

    fileprivate func listHistory() -> [HistoryEntry] {
        state.history.values
            .sorted { $0.lastReadAt > $1.lastReadAt }
            .map(hydrateHistory)
    }

    fileprivate func registerHistoryWatcher(id: UUID, continuation: AsyncStream<[HistoryEntry]>.Continuation) {
        guard !Task.isCancelled else { return }
        historyWatchers[id] = continuation
        continuation.yield(listHistory())
    }

    fileprivate func unregisterHistoryWatcher(id: UUID) {
        historyWatchers.removeValue(forKey: id)
    }

    fileprivate func findHistory(identity: ComicIdentity) -> HistoryEntry? {
        state.history[identity.key].map(hydrateHistory)
    }

    fileprivate func saveHistory(_ entry: HistoryEntry) throws {
        let summary =
            entry.snapshot
            ?? ComicSummary(
                sourceId: entry.identity.source,
                id: entry.identity.id,
                title: entry.comicTitle ?? entry.title,
                coverUrl: entry.coverUrl
            )
        seedSnapshotIfMissing(summary)
        let stored = HistoryEntry(
            identity: entry.identity,
            chapterId: entry.chapterId,
            chapterNumber: entry.chapterNumber,
            hasMultipleChapters: entry.hasMultipleChapters,
            title: entry.title,
            comicTitle: nil,
            coverUrl: nil,
            snapshot: nil,
            pageCount: entry.pageCount,
            position: entry.position,
            lastReadAt: entry.lastReadAt
        )
        state.history[entry.identity.key] = stored
        try persistIfNeeded()
        notifyHistory()
    }

    fileprivate func deleteHistory(identities: [ComicIdentity]) throws {
        for identity in identities {
            state.history.removeValue(forKey: identity.key)
        }
        try persistIfNeeded()
        notifyHistory()
    }

    // MARK: - Read Later Operations

    fileprivate func listReadLater() -> [ReadLaterEntry] {
        state.readLater.values
            .sorted { $0.addedAt > $1.addedAt }
            .map { PersistenceHydration.hydrateReadLater($0, snapshot: state.snapshots[$0.identity.key]) }
    }

    fileprivate func registerReadLaterWatcher(id: UUID, continuation: AsyncStream<[ReadLaterEntry]>.Continuation) {
        guard !Task.isCancelled else { return }
        readLaterWatchers[id] = continuation
        continuation.yield(listReadLater())
    }

    fileprivate func unregisterReadLaterWatcher(id: UUID) {
        readLaterWatchers.removeValue(forKey: id)
    }

    fileprivate func addReadLater(_ entry: ReadLaterEntry) throws {
        seedSnapshotIfMissing(entry.summary)
        let key = entry.identity.key
        if state.readLater[key] == nil {
            state.readLater[key] = ReadLaterEntry(
                identity: entry.identity,
                title: entry.title,
                coverUrl: entry.coverUrl,
                snapshot: nil,
                addedAt: entry.addedAt
            )
            try persistIfNeeded()
            notifyReadLater()
        }
    }

    fileprivate func deleteReadLater(identities: [ComicIdentity]) throws {
        for identity in identities {
            state.readLater.removeValue(forKey: identity.key)
        }
        try persistIfNeeded()
        notifyReadLater()
    }

    // MARK: - Following Operations

    fileprivate func listFollowing() -> [FollowingEntry] {
        state.following.values
            .map { PersistenceHydration.hydrateFollowing($0, snapshot: state.snapshots[$0.comic.identity.key]) }
            .sorted { lhs, rhs in
                if lhs.hasUpdates != rhs.hasUpdates { return lhs.hasUpdates && !rhs.hasUpdates }
                return lhs.addedAt > rhs.addedAt
            }
    }

    fileprivate func registerFollowingWatcher(id: UUID, continuation: AsyncStream<[FollowingEntry]>.Continuation) {
        guard !Task.isCancelled else { return }
        followingWatchers[id] = continuation
        continuation.yield(listFollowing())
    }

    fileprivate func unregisterFollowingWatcher(id: UUID) {
        followingWatchers.removeValue(forKey: id)
    }

    fileprivate func upsertFollowing(_ entry: FollowingEntry) throws {
        seedSnapshotIfMissing(entry.comic)
        state.following[entry.comic.identity.key] = entry
        try persistIfNeeded()
        notifyFollowing()
    }

    fileprivate func deleteFollowing(identities: [ComicIdentity]) throws {
        for identity in identities {
            state.following.removeValue(forKey: identity.key)
        }
        try persistIfNeeded()
        notifyFollowing()
    }

    // MARK: - Image Favorites Operations

    fileprivate func listImageFavorites() -> [ImageFavorite] {
        state.imageFavorites.values.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            return lhs.key < rhs.key
        }
    }

    fileprivate func registerImageFavoritesWatcher(
        id: UUID,
        continuation: AsyncStream<[ImageFavorite]>.Continuation
    ) {
        guard !Task.isCancelled else { return }
        imageFavoritesWatchers[id] = continuation
        continuation.yield(listImageFavorites())
    }

    fileprivate func unregisterImageFavoritesWatcher(id: UUID) {
        imageFavoritesWatchers.removeValue(forKey: id)
    }

    fileprivate func containsImageFavorite(key: String) -> Bool {
        state.imageFavorites[key] != nil
    }

    fileprivate func addImageFavorite(_ item: ImageFavorite) throws {
        if state.imageFavorites[item.key] == nil {
            state.imageFavorites[item.key] = item
            try persistIfNeeded()
            notifyImageFavorites()
        }
    }

    fileprivate func removeImageFavorites(keys: [String]) throws {
        for key in keys {
            state.imageFavorites.removeValue(forKey: key)
        }
        try persistIfNeeded()
        notifyImageFavorites()
    }

    // MARK: - Imported Comics Operations

    fileprivate func listImportedComics() -> [ImportedComic] {
        state.localComics.values.sorted { lhs, rhs in
            if lhs.importedAt != rhs.importedAt { return lhs.importedAt > rhs.importedAt }
            return lhs.id > rhs.id
        }
    }

    fileprivate func registerImportedComicsWatcher(
        id: UUID,
        continuation: AsyncStream<[ImportedComic]>.Continuation
    ) {
        guard !Task.isCancelled else { return }
        importedComicsWatchers[id] = continuation
        continuation.yield(listImportedComics())
    }

    fileprivate func unregisterImportedComicsWatcher(id: UUID) {
        importedComicsWatchers.removeValue(forKey: id)
    }

    fileprivate func findImportedComic(id: String) -> ImportedComic? {
        state.localComics[id]
    }

    fileprivate func saveImportedComic(_ comic: ImportedComic) throws {
        state.localComics[comic.id] = comic
        try persistIfNeeded()
        notifyImportedComics()
    }

    fileprivate func deleteImportedComic(id: String) throws {
        let localIdentity = ComicIdentity.local(id)
        let hadHistory = state.history.removeValue(forKey: localIdentity.key) != nil
        state.localComics.removeValue(forKey: id)
        try persistIfNeeded()
        notifyImportedComics()
        if hadHistory {
            notifyHistory()
        }
    }

    // MARK: - Downloads Operations

    fileprivate func listDownloadTasks() -> [DownloadTask] {
        state.downloadTasks
    }

    fileprivate func listDownloadedChapters() -> [ChapterDownloadInfo] {
        Array(state.downloadedChapters.values).sorted { $0.id < $1.id }
    }

    fileprivate func upsertDownloadTask(_ task: DownloadTask) throws {
        if let index = state.downloadTasks.firstIndex(where: { $0.id == task.id }) {
            state.downloadTasks[index] = task
        } else {
            state.downloadTasks.append(task)
        }
        try persistIfNeeded()
    }

    fileprivate func removeDownloadTask(id: String) throws {
        state.downloadTasks.removeAll { $0.id == id }
        try persistIfNeeded()
    }

    fileprivate func reorderDownloadTasks(ids: [String]) throws {
        var byId: [String: DownloadTask] = [:]
        for task in state.downloadTasks {
            byId[task.id] = task
        }
        var reordered: [DownloadTask] = []
        var used: Set<String> = []
        for id in ids {
            if let task = byId[id], used.insert(id).inserted {
                reordered.append(task)
            }
        }
        for task in state.downloadTasks where !used.contains(task.id) {
            reordered.append(task)
        }
        state.downloadTasks = reordered
        try persistIfNeeded()
    }

    fileprivate func publishDownload(taskId: String, info: ChapterDownloadInfo) throws {
        state.downloadedChapters[info.id] = info
        state.downloadTasks.removeAll { $0.id == taskId || $0.id == info.id }
        try persistIfNeeded()
    }

    fileprivate func deleteDownloaded(ids: [String]) throws {
        let idSet = Set(ids)
        for id in idSet {
            state.downloadedChapters.removeValue(forKey: id)
        }
        state.downloadTasks.removeAll { idSet.contains($0.id) }
        try persistIfNeeded()
    }

    // MARK: - Sources Operations

    fileprivate func listSources() -> [StoredSourceRecord] {
        state.sources.values.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.id < rhs.id
        }
    }

    fileprivate func upsertSource(_ source: StoredSourceRecord) throws {
        state.sources[source.id] = source
        try persistIfNeeded()
    }

    fileprivate func setSourceEnabled(id: String, enabled: Bool) throws {
        guard let existing = state.sources[id] else {
            throw PersistenceError("漫画源不存在: \(id)")
        }
        state.sources[id] = StoredSourceRecord(
            id: existing.id,
            manifestJson: existing.manifestJson,
            scriptName: existing.scriptName,
            enabled: enabled,
            sortOrder: existing.sortOrder,
            repositoryUrl: existing.repositoryUrl
        )
        try persistIfNeeded()
    }

    fileprivate func reorderSources(ids: [String]) throws {
        for (index, id) in ids.enumerated() {
            guard let existing = state.sources[id] else { continue }
            state.sources[id] = StoredSourceRecord(
                id: existing.id,
                manifestJson: existing.manifestJson,
                scriptName: existing.scriptName,
                enabled: existing.enabled,
                sortOrder: index,
                repositoryUrl: existing.repositoryUrl
            )
        }
        try persistIfNeeded()
    }

    fileprivate func removeSource(id: String) throws {
        state.sourceSettings.removeValue(forKey: id)
        state.sourceState.removeValue(forKey: id)
        state.sources.removeValue(forKey: id)
        try persistIfNeeded()
    }

    // MARK: - Source Repositories Operations

    fileprivate func listSourceRepositories() -> [SourceRepositoryConfig] {
        state.sourceRepositories.values.sorted { lhs, rhs in
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
            return lhs.url < rhs.url
        }
    }

    fileprivate func saveSourceRepository(_ config: SourceRepositoryConfig) throws {
        state.sourceRepositories[config.url] = config
        try persistIfNeeded()
    }

    fileprivate func removeSourceRepository(url: String) throws {
        state.sourceRepositories.removeValue(forKey: url)
        try persistIfNeeded()
    }

    fileprivate func replaceAllSourceRepositories(_ configs: [SourceRepositoryConfig]) throws {
        state.sourceRepositories = Dictionary(uniqueKeysWithValues: configs.map { ($0.url, $0) })
        try persistIfNeeded()
    }

    fileprivate func loadSourceSettings(sourceId: String) -> [StoredSourceSetting] {
        guard let settings = state.sourceSettings[sourceId] else { return [] }
        return settings.values.sorted { $0.key < $1.key }
    }

    fileprivate func saveSourceSetting(
        sourceId: String,
        key: String,
        value: JSONValue?,
        secret: Bool
    ) throws {
        guard let value, !value.isNull else {
            state.sourceSettings[sourceId]?.removeValue(forKey: key)
            try persistIfNeeded()
            return
        }
        let valueJson = secret ? nil : try value.encodeString()
        state.sourceSettings[sourceId, default: [:]][key] = StoredSourceSetting(
            sourceId: sourceId,
            key: key,
            valueJson: valueJson,
            secret: secret
        )
        try persistIfNeeded()
    }

    fileprivate func loadSourceState(sourceId: String) -> [String: JSONValue] {
        state.sourceState[sourceId] ?? [:]
    }

    fileprivate func saveSourceState(sourceId: String, key: String, value: JSONValue) throws {
        if value.isNull {
            state.sourceState[sourceId]?.removeValue(forKey: key)
        } else {
            state.sourceState[sourceId, default: [:]][key] = value
        }
        try persistIfNeeded()
    }

    fileprivate func removeSourceState(sourceId: String, key: String) throws {
        state.sourceState[sourceId]?.removeValue(forKey: key)
        try persistIfNeeded()
    }

    // MARK: - Backup Operations

    fileprivate func exportAll() -> DatabaseBackupPayload {
        let favoriteSnapshot = loadFavoritesSnapshot()
        let allSettings = state.sourceSettings.values.flatMap { $0.values }.sorted {
            if $0.sourceId != $1.sourceId { return $0.sourceId < $1.sourceId }
            return $0.key < $1.key
        }
        return DatabaseBackupPayload(
            schemaVersion: OhoSQLiteSchema.schemaVersion,
            snapshots: state.snapshots,
            displays: state.displays,
            following: listFollowing(),
            imageFavorites: listImageFavorites(),
            favoriteLists: favoriteSnapshot.lists,
            favoriteComics: favoriteSnapshot.comics,
            favoriteMemberships: favoriteSnapshot.memberships,
            favoriteCustomOrders: favoriteSnapshot.customOrders,
            favoriteViews: state.favoriteViews,
            lastVisitedListId: state.lastVisitedListId,
            history: listHistory(),
            readLater: listReadLater(),
            localComics: listImportedComics(),
            sources: listSources(),
            sourceRepositories: listSourceRepositories(),
            sourceSettings: allSettings,
            sourceState: state.sourceState,
            downloadTasks: state.downloadTasks,
            downloadedChapters: listDownloadedChapters()
        )
    }

    fileprivate func restoreAll(_ payload: DatabaseBackupPayload, mode: BackupRestoreMode) throws {
        if mode == .overwrite {
            state = State()
        }

        for (key, summary) in payload.snapshots {
            if mode == .overwrite || state.snapshots[key] == nil {
                state.snapshots[key] = summary
            }
        }
        for (sourceId, display) in payload.displays {
            if mode == .overwrite || state.displays[sourceId] == nil {
                state.displays[sourceId] = display
            }
        }

        var listIdMapping: [Int: Int] = [:]
        var nextOrder = (state.favoriteLists.values.map(\.sortOrder).max() ?? -1) + 1
        for list in payload.favoriteLists {
            if let existing = state.favoriteLists.values.first(where: { $0.name == list.name }) {
                listIdMapping[list.id] = existing.id
            } else {
                let assignedId: Int
                if mode == .overwrite && state.favoriteLists[list.id] == nil {
                    assignedId = list.id
                    if list.id >= state.nextListId {
                        state.nextListId = list.id + 1
                    }
                } else {
                    assignedId = state.nextListId
                    state.nextListId += 1
                }
                state.favoriteLists[assignedId] = StoredFavoriteList(
                    id: assignedId,
                    name: list.name,
                    sortOrder: nextOrder
                )
                nextOrder += 1
                listIdMapping[list.id] = assignedId
            }
        }

        for comic in payload.favoriteComics {
            let key = comic.identity.key
            if state.favoriteComics[key] == nil {
                state.favoriteComics[key] = comic
            }
        }

        var membershipOrderMap: [String: Int] = [:]
        for (oldListId, orderedKeys) in payload.favoriteCustomOrders {
            for (index, key) in orderedKeys.enumerated() {
                membershipOrderMap[Self.membershipKey(listId: oldListId, identityKey: key)] = index
            }
        }
        var nextMemberOrder: [Int: Int] = [:]
        for membership in state.favoriteMemberships.values {
            let current = nextMemberOrder[membership.listId] ?? 0
            if membership.sortOrder + 1 > current {
                nextMemberOrder[membership.listId] = membership.sortOrder + 1
            }
        }
        let sortedMemberships = payload.favoriteMemberships.sorted { lhs, rhs in
            let lOrder =
                membershipOrderMap[Self.membershipKey(listId: lhs.listId, identityKey: lhs.identity.key)]
                ?? Int.max
            let rOrder =
                membershipOrderMap[Self.membershipKey(listId: rhs.listId, identityKey: rhs.identity.key)]
                ?? Int.max
            if lOrder != rOrder { return lOrder < rOrder }
            return lhs.addedAt < rhs.addedAt
        }
        for membership in sortedMemberships {
            guard let mappedListId = listIdMapping[membership.listId] else { continue }
            let memberKey = Self.membershipKey(listId: mappedListId, identityKey: membership.identity.key)
            if state.favoriteMemberships[memberKey] == nil {
                let order = nextMemberOrder[mappedListId] ?? 0
                state.favoriteMemberships[memberKey] = StoredFavoriteMembership(
                    listId: mappedListId,
                    source: membership.source,
                    comicId: membership.comicId,
                    addedAt: membership.addedAt,
                    sortOrder: order
                )
                nextMemberOrder[mappedListId] = order + 1
            }
        }

        for (key, settings) in payload.favoriteViews {
            var targetKey = key
            if key.hasPrefix("local/"), key != "local/all",
                let oldId = Int(key.dropFirst("local/".count))
            {
                guard let mappedId = listIdMapping[oldId] else { continue }
                targetKey = "local/\(mappedId)"
            }
            if mode == .overwrite || state.favoriteViews[targetKey] == nil {
                state.favoriteViews[targetKey] = settings
            }
        }

        if let lastId = payload.lastVisitedListId,
            let mappedId = listIdMapping[lastId],
            mode == .overwrite || state.lastVisitedListId == nil
        {
            state.lastVisitedListId = mappedId
        }

        for entry in payload.history {
            let key = entry.identity.key
            if let existing = state.history[key], mode == .merge, existing.lastReadAt >= entry.lastReadAt {
                continue
            }
            state.history[key] = HistoryEntry(
                identity: entry.identity,
                chapterId: entry.chapterId,
                chapterNumber: entry.chapterNumber,
                hasMultipleChapters: entry.hasMultipleChapters,
                title: entry.title,
                comicTitle: nil,
                coverUrl: nil,
                snapshot: nil,
                pageCount: entry.pageCount,
                position: entry.position,
                lastReadAt: entry.lastReadAt
            )
        }

        for entry in payload.readLater {
            let key = entry.identity.key
            if mode == .overwrite || state.readLater[key] == nil {
                state.readLater[key] = ReadLaterEntry(
                    identity: entry.identity,
                    title: entry.title,
                    coverUrl: entry.coverUrl,
                    snapshot: nil,
                    addedAt: entry.addedAt
                )
            }
        }

        for entry in payload.following {
            let key = entry.comic.identity.key
            if mode == .overwrite || state.following[key] == nil {
                state.following[key] = entry
            }
        }

        for item in payload.imageFavorites {
            if mode == .overwrite || state.imageFavorites[item.key] == nil {
                state.imageFavorites[item.key] = item
            }
        }

        for comic in payload.localComics {
            if mode == .overwrite || state.localComics[comic.id] == nil {
                state.localComics[comic.id] = comic
            }
        }

        for source in payload.sources {
            if mode == .overwrite || state.sources[source.id] == nil {
                state.sources[source.id] = source
            }
        }
        for setting in payload.sourceSettings {
            if mode == .overwrite || state.sourceSettings[setting.sourceId]?[setting.key] == nil {
                state.sourceSettings[setting.sourceId, default: [:]][setting.key] = setting
            }
        }
        for (sourceId, kv) in payload.sourceState {
            for (key, value) in kv {
                if mode == .overwrite || state.sourceState[sourceId]?[key] == nil {
                    state.sourceState[sourceId, default: [:]][key] = value
                }
            }
        }

        if mode == .overwrite {
            state.downloadTasks = payload.downloadTasks
        } else {
            let existingTaskIds = Set(state.downloadTasks.map(\.id))
            for task in payload.downloadTasks where !existingTaskIds.contains(task.id) {
                state.downloadTasks.append(task)
            }
        }
        for chapter in payload.downloadedChapters {
            if mode == .overwrite || state.downloadedChapters[chapter.id] == nil {
                state.downloadedChapters[chapter.id] = chapter
            }
        }

        try persistIfNeeded()
        notifyAll()
    }

    // MARK: - Notifications

    private func notifyFavorites() {
        guard !favoritesWatchers.isEmpty else { return }
        let snapshot = loadFavoritesSnapshot()
        for continuation in favoritesWatchers.values {
            continuation.yield(snapshot)
        }
    }

    private func notifyHistory() {
        guard !historyWatchers.isEmpty else { return }
        let items = listHistory()
        for continuation in historyWatchers.values {
            continuation.yield(items)
        }
    }

    private func notifyReadLater() {
        guard !readLaterWatchers.isEmpty else { return }
        let items = listReadLater()
        for continuation in readLaterWatchers.values {
            continuation.yield(items)
        }
    }

    private func notifyFollowing() {
        guard !followingWatchers.isEmpty else { return }
        let items = listFollowing()
        for continuation in followingWatchers.values {
            continuation.yield(items)
        }
    }

    private func notifyImageFavorites() {
        guard !imageFavoritesWatchers.isEmpty else { return }
        let items = listImageFavorites()
        for continuation in imageFavoritesWatchers.values {
            continuation.yield(items)
        }
    }

    private func notifyImportedComics() {
        guard !importedComicsWatchers.isEmpty else { return }
        let items = listImportedComics()
        for continuation in importedComicsWatchers.values {
            continuation.yield(items)
        }
    }

    private func notifySnapshotDependents() {
        notifyFavorites()
        notifyHistory()
        notifyReadLater()
        notifyFollowing()
    }

    private func notifyAll() {
        notifyFavorites()
        notifyHistory()
        notifyReadLater()
        notifyFollowing()
        notifyImageFavorites()
        notifyImportedComics()
    }
}

// MARK: - Lightweight Sendable Store Handles

public struct InMemoryComicSnapshotsStore: ComicSnapshotsStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func saveSnapshot(_ summary: ComicSummary) async throws {
        try await database.saveSnapshot(summary)
    }

    public func loadSnapshot(identity: ComicIdentity) async throws -> ComicSummary? {
        await database.loadSnapshot(identity: identity)
    }

    public func loadSnapshots(identities: [ComicIdentity]) async throws -> [String: ComicSummary] {
        await database.loadSnapshots(identities: identities)
    }

    public func saveDisplay(sourceId: String, display: SourceDisplay) async throws {
        try await database.saveDisplay(sourceId: sourceId, display: display)
    }

    public func loadDisplay(sourceId: String) async throws -> SourceDisplay? {
        await database.loadDisplay(sourceId: sourceId)
    }

    public func loadAllDisplays() async throws -> [String: SourceDisplay] {
        await database.loadAllDisplays()
    }
}

public struct InMemoryFavoritesStore: FavoritesStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func loadSnapshot() async throws -> FavoritesSnapshot {
        await database.loadFavoritesSnapshot()
    }

    public func watchSnapshot() -> AsyncStream<FavoritesSnapshot> {
        let db = database
        return AsyncStream { continuation in
            let id = UUID()
            let task = Task {
                await db.registerFavoritesWatcher(id: id, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await db.unregisterFavoritesWatcher(id: id) }
            }
        }
    }

    public func createList(name: String) async throws -> Int {
        try await database.createFavoriteList(name: name)
    }

    public func renameList(id: Int, name: String) async throws {
        try await database.renameFavoriteList(id: id, name: name)
    }

    public func deleteList(id: Int) async throws {
        try await database.deleteFavoriteList(id: id)
    }

    public func reorderLists(ids: [Int]) async throws {
        try await database.reorderFavoriteLists(ids: ids)
    }

    public func rememberList(id: Int?) async throws {
        try await database.rememberFavoriteList(id: id)
    }

    public func addComic(_ item: FavoriteItem, to listIds: Set<Int>) async throws {
        try await database.addFavoriteComic(item, to: listIds)
    }

    public func setComicLists(_ item: FavoriteItem, listIds: Set<Int>) async throws {
        try await database.setFavoriteComicLists(item, listIds: listIds)
    }

    public func removeComic(identity: ComicIdentity, from listId: Int?) async throws {
        try await database.removeFavoriteComic(identity: identity, from: listId)
    }

    public func reorderComics(listId: Int, keys: [String]) async throws {
        try await database.reorderFavoriteComics(listId: listId, keys: keys)
    }

    public func loadView(key: String) async throws -> FavoriteViewSettings {
        await database.loadFavoriteView(key: key)
    }

    public func saveView(key: String, settings: FavoriteViewSettings) async throws {
        try await database.saveFavoriteView(key: key, settings: settings)
    }
}

public struct InMemoryHistoryStore: HistoryStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func list() async throws -> [HistoryEntry] {
        await database.listHistory()
    }

    public func watch() -> AsyncStream<[HistoryEntry]> {
        let db = database
        return AsyncStream { continuation in
            let id = UUID()
            let task = Task {
                await db.registerHistoryWatcher(id: id, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await db.unregisterHistoryWatcher(id: id) }
            }
        }
    }

    public func find(identity: ComicIdentity) async throws -> HistoryEntry? {
        await database.findHistory(identity: identity)
    }

    public func save(_ entry: HistoryEntry) async throws {
        try await database.saveHistory(entry)
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await database.deleteHistory(identities: identities)
    }
}

public struct InMemoryReadLaterStore: ReadLaterStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func list() async throws -> [ReadLaterEntry] {
        await database.listReadLater()
    }

    public func watch() -> AsyncStream<[ReadLaterEntry]> {
        let db = database
        return AsyncStream { continuation in
            let id = UUID()
            let task = Task {
                await db.registerReadLaterWatcher(id: id, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await db.unregisterReadLaterWatcher(id: id) }
            }
        }
    }

    public func add(_ entry: ReadLaterEntry) async throws {
        try await database.addReadLater(entry)
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await database.deleteReadLater(identities: identities)
    }
}

public struct InMemoryFollowingStore: FollowingStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func list() async throws -> [FollowingEntry] {
        await database.listFollowing()
    }

    public func watch() -> AsyncStream<[FollowingEntry]> {
        let db = database
        return AsyncStream { continuation in
            let id = UUID()
            let task = Task {
                await db.registerFollowingWatcher(id: id, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await db.unregisterFollowingWatcher(id: id) }
            }
        }
    }

    public func upsert(_ entry: FollowingEntry) async throws {
        try await database.upsertFollowing(entry)
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await database.deleteFollowing(identities: identities)
    }
}

public struct InMemoryImageFavoritesStore: ImageFavoritesStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func list() async throws -> [ImageFavorite] {
        await database.listImageFavorites()
    }

    public func watch() -> AsyncStream<[ImageFavorite]> {
        let db = database
        return AsyncStream { continuation in
            let id = UUID()
            let task = Task {
                await db.registerImageFavoritesWatcher(id: id, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await db.unregisterImageFavoritesWatcher(id: id) }
            }
        }
    }

    public func contains(key: String) async throws -> Bool {
        await database.containsImageFavorite(key: key)
    }

    public func add(_ item: ImageFavorite) async throws {
        try await database.addImageFavorite(item)
    }

    public func remove(keys: [String]) async throws {
        try await database.removeImageFavorites(keys: keys)
    }
}

public struct InMemoryImportedComicsStore: ImportedComicsStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func list() async throws -> [ImportedComic] {
        await database.listImportedComics()
    }

    public func watch() -> AsyncStream<[ImportedComic]> {
        let db = database
        return AsyncStream { continuation in
            let id = UUID()
            let task = Task {
                await db.registerImportedComicsWatcher(id: id, continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
                Task { await db.unregisterImportedComicsWatcher(id: id) }
            }
        }
    }

    public func find(id: String) async throws -> ImportedComic? {
        await database.findImportedComic(id: id)
    }

    public func save(_ comic: ImportedComic) async throws {
        try await database.saveImportedComic(comic)
    }

    public func delete(id: String) async throws {
        try await database.deleteImportedComic(id: id)
    }
}

public struct InMemoryDownloadsStore: DownloadsStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func listTasks() async throws -> [DownloadTask] {
        await database.listDownloadTasks()
    }

    public func listDownloaded() async throws -> [ChapterDownloadInfo] {
        await database.listDownloadedChapters()
    }

    public func upsertTask(_ task: DownloadTask) async throws {
        try await database.upsertDownloadTask(task)
    }

    public func removeTask(id: String) async throws {
        try await database.removeDownloadTask(id: id)
    }

    public func reorderTasks(ids: [String]) async throws {
        try await database.reorderDownloadTasks(ids: ids)
    }

    public func publishDownload(taskId: String, info: ChapterDownloadInfo) async throws {
        try await database.publishDownload(taskId: taskId, info: info)
    }

    public func deleteDownloaded(ids: [String]) async throws {
        try await database.deleteDownloaded(ids: ids)
    }
}

public struct InMemorySourcesStore: SourcesStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func listSources() async throws -> [StoredSourceRecord] {
        await database.listSources()
    }

    public func upsertSource(_ source: StoredSourceRecord) async throws {
        try await database.upsertSource(source)
    }

    public func setEnabled(id: String, enabled: Bool) async throws {
        try await database.setSourceEnabled(id: id, enabled: enabled)
    }

    public func reorderSources(ids: [String]) async throws {
        try await database.reorderSources(ids: ids)
    }

    public func removeSource(id: String) async throws {
        try await database.removeSource(id: id)
    }

    public func loadSettings(sourceId: String) async throws -> [StoredSourceSetting] {
        await database.loadSourceSettings(sourceId: sourceId)
    }

    public func saveSetting(sourceId: String, key: String, value: JSONValue?, secret: Bool) async throws {
        try await database.saveSourceSetting(sourceId: sourceId, key: key, value: value, secret: secret)
    }

    public func loadState(sourceId: String) async throws -> [String: JSONValue] {
        await database.loadSourceState(sourceId: sourceId)
    }

    public func saveState(sourceId: String, key: String, value: JSONValue) async throws {
        try await database.saveSourceState(sourceId: sourceId, key: key, value: value)
    }

    public func removeState(sourceId: String, key: String) async throws {
        try await database.removeSourceState(sourceId: sourceId, key: key)
    }
}

public struct InMemorySourceRepositoriesStore: SourceRepositoriesStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    fileprivate init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func listRepositories() async throws -> [SourceRepositoryConfig] {
        await database.listSourceRepositories()
    }

    public func saveRepository(_ config: SourceRepositoryConfig) async throws {
        try await database.saveSourceRepository(config)
    }

    public func removeRepository(url: String) async throws {
        try await database.removeSourceRepository(url: url)
    }

    public func replaceAllRepositories(_ configs: [SourceRepositoryConfig]) async throws {
        try await database.replaceAllSourceRepositories(configs)
    }
}

public struct InMemoryBackupStore: BackupStoreProtocol, Sendable {
    private let database: InMemoryOhoDatabase

    init(database: InMemoryOhoDatabase) {
        self.database = database
    }

    public func exportAll() async throws -> DatabaseBackupPayload {
        await database.exportAll()
    }

    public func restoreAll(_ payload: DatabaseBackupPayload, mode: BackupRestoreMode) async throws {
        try await database.restoreAll(payload, mode: mode)
    }
}
