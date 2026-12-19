import Foundation

// MARK: - ComicSnapshotRepository

/// Canonical source observations with sequence-based stale-write rejection.
public actor ComicSnapshotRepository {
    private let store: any ComicSnapshotsStoreProtocol
    private var sequence: Int
    private var lastSequences: [String: Int] = [:]

    public init(store: any ComicSnapshotsStoreProtocol) {
        self.store = store
        self.sequence = Int(Date().timeIntervalSince1970 * 1_000_000)
    }

    public func beginRequest() -> Int {
        let now = Int(Date().timeIntervalSince1970 * 1_000_000)
        sequence = now > sequence ? now : sequence + 1
        return sequence
    }

    public func saveDisplay(sourceId: String, display: SourceDisplay) async throws {
        try await store.saveDisplay(sourceId: sourceId, display: display)
    }

    public func loadDisplays() async throws -> [String: SourceDisplay] {
        try await store.loadAllDisplays()
    }

    public func load(identity: ComicIdentity) async throws -> ComicSummary? {
        try await store.loadSnapshot(identity: identity)
    }

    public func observe(
        sourceId: String,
        comic: [String: JSONValue],
        requestSequence: Int
    ) async throws {
        if comic["observed"]?.boolValue == false { return }
        let summary = try ComicSummary.fromJSON(sourceId: sourceId, comic)
        try await persistIfNewer(summary, requestSequence: requestSequence)
    }

    public func observeResult(
        sourceId: String,
        method: String,
        result: JSONValue,
        requestSequence: Int
    ) async throws {
        guard let map = result.objectValue else { return }
        var batch: [[String: JSONValue]] = []

        func collect(_ value: JSONValue?) {
            guard let obj = value?.objectValue, obj["observed"]?.boolValue != false else { return }
            batch.append(obj)
        }

        switch method {
        case "getComic":
            collect(.object(map))
        case "getHome":
            for section in map["sections"]?.arrayValue ?? [] {
                for item in section.objectValue?["comics"]?.arrayValue ?? [] {
                    collect(item)
                }
            }
        case "getRecommendations", "search", "getList", "getFavoriteComics":
            for item in map["items"]?.arrayValue ?? [] {
                collect(item)
            }
        default:
            break
        }

        for raw in batch {
            guard let summary = try? ComicSummary.fromJSON(sourceId: sourceId, raw) else { continue }
            try await persistIfNewer(summary, requestSequence: requestSequence)
        }
    }

    private func persistIfNewer(_ summary: ComicSummary, requestSequence: Int) async throws {
        let key = summary.identity.key
        if let existing = lastSequences[key], requestSequence < existing {
            return
        }
        try await store.saveSnapshot(summary)
        lastSequences[key] = requestSequence
    }
}

// MARK: - FavoritesRepository

/// Coordinates local favorite lists, memberships, custom order, view settings, and copy-to-local.
public actor FavoritesRepository {
    private let store: any FavoritesStoreProtocol

    public init(store: any FavoritesStoreProtocol) {
        self.store = store
    }

    public nonisolated func watch() -> AsyncStream<FavoritesSnapshot> {
        store.watchSnapshot()
    }

    public func load() async throws -> FavoritesSnapshot {
        try await store.loadSnapshot()
    }

    public func createList(name: String) async throws -> Int {
        try await store.createList(name: name)
    }

    public func renameList(id: Int, name: String) async throws {
        try await store.renameList(id: id, name: name)
    }

    public func rememberList(id: Int?) async throws {
        try await store.rememberList(id: id)
    }

    public func add(_ item: FavoriteItem, to listIds: Set<Int>) async throws {
        try await store.addComic(item, to: listIds)
    }

    public func setLists(_ item: FavoriteItem, listIds: Set<Int>) async throws {
        try await store.setComicLists(item, listIds: listIds)
    }

    public func remove(identity: ComicIdentity, from listId: Int? = nil) async throws {
        try await store.removeComic(identity: identity, from: listId)
    }

    public func deleteList(id: Int) async throws {
        try await store.deleteList(id: id)
    }

    public func reorderLists(ids: [Int]) async throws {
        try await store.reorderLists(ids: ids)
    }

    public func reorderComics(listId: Int, keys: [String]) async throws {
        try await store.reorderComics(listId: listId, keys: keys)
    }

    public func view(key: String) async throws -> FavoriteViewSettings {
        try await store.loadView(key: key)
    }

    public func saveView(key: String, settings: FavoriteViewSettings) async throws {
        try await store.saveView(key: key, settings: settings)
    }

    /// Copies comics into an existing local list or creates a new list and returns its ID.
    @discardableResult
    public func copyToLocal(
        comics: [ComicSummary],
        targetListId: Int? = nil,
        newListName: String? = nil
    ) async throws -> Int {
        let resolvedListId: Int
        if let targetListId {
            resolvedListId = targetListId
        } else if let name = newListName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            resolvedListId = try await store.createList(name: name)
        } else {
            throw LibraryValidationError("请指定目标收藏夹或输入新收藏夹名称")
        }
        for comic in comics {
            let item = FavoriteItem(identity: comic.identity, title: comic.title, summary: comic)
            try await store.addComic(item, to: [resolvedListId])
        }
        return resolvedListId
    }
}

// MARK: - HistoryRepository

/// Manages reading history records.
public actor HistoryRepository {
    private let store: any HistoryStoreProtocol

    public init(store: any HistoryStoreProtocol) {
        self.store = store
    }

    public func list() async throws -> [HistoryEntry] {
        try await store.list()
    }

    public nonisolated func watch() -> AsyncStream<[HistoryEntry]> {
        store.watch()
    }

    public func find(identity: ComicIdentity) async throws -> HistoryEntry? {
        try await store.find(identity: identity)
    }

    public func save(_ entry: HistoryEntry) async throws {
        try await store.save(entry)
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await store.delete(identities: identities)
    }
}

// MARK: - ReadLaterRepository

/// Manages the read-later queue.
public actor ReadLaterRepository {
    private let store: any ReadLaterStoreProtocol

    public init(store: any ReadLaterStoreProtocol) {
        self.store = store
    }

    public func list() async throws -> [ReadLaterEntry] {
        try await store.list()
    }

    public nonisolated func watch() -> AsyncStream<[ReadLaterEntry]> {
        store.watch()
    }

    public func add(_ entry: ReadLaterEntry) async throws {
        try await store.add(entry)
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await store.delete(identities: identities)
    }
}

// MARK: - FollowingRepository

/// Tracks followed comics and unread chapter updates.
public actor FollowingRepository {
    private let store: any FollowingStoreProtocol

    public init(store: any FollowingStoreProtocol) {
        self.store = store
    }

    public func list() async throws -> [FollowingEntry] {
        try await store.list()
    }

    public nonisolated func watch() -> AsyncStream<[FollowingEntry]> {
        store.watch()
    }

    public func add(summary: ComicSummary, chapters: [ChapterInfo]) async throws {
        let entry = FollowingEntry(
            comic: summary,
            addedAt: Int64(Date().timeIntervalSince1970 * 1_000_000),
            known: Set(chapters.map(\.id))
        )
        try await store.upsert(entry)
    }

    public func delete(identities: [ComicIdentity]) async throws {
        try await store.delete(identities: identities)
    }

    public func observe(identity: ComicIdentity, summary: ComicSummary, chapters: [ChapterInfo]) async throws {
        let entries = try await store.list()
        guard let existing = entries.first(where: { $0.comic.identity == identity }) else {
            return
        }
        let updated = existing.observe(summary: summary, chapters: chapters)
        try await store.upsert(updated)
    }

    public func opened(identity: ComicIdentity, chapterId: String) async throws {
        let entries = try await store.list()
        guard let existing = entries.first(where: { $0.comic.identity == identity }) else {
            return
        }
        let updated = existing.open(chapterId)
        try await store.upsert(updated)
    }
}

// MARK: - ImageFavoritesRepository

/// Manages favorited page references and their persisted bytes, capping remote re-fetches at 2 concurrent tasks.
public actor ImageFavoritesRepository {
    public typealias RemoteFetcher = @Sendable (ImageFavorite) async throws -> Data

    private static let maxConcurrentFetches = 2

    private let store: any ImageFavoritesStoreProtocol
    private let files: FavoriteImageStore
    private let fetcher: RemoteFetcher?

    private var activeFetches = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var inFlight: [String: Task<Data, Error>] = [:]

    public init(
        store: any ImageFavoritesStoreProtocol,
        files: FavoriteImageStore,
        fetcher: RemoteFetcher? = nil
    ) {
        self.store = store
        self.files = files
        self.fetcher = fetcher
    }

    public func list() async throws -> [ImageFavorite] {
        try await store.list()
    }

    public nonisolated func watch() -> AsyncStream<[ImageFavorite]> {
        store.watch()
    }

    public func contains(_ item: ImageFavorite) async throws -> Bool {
        try await store.contains(key: item.key)
    }

    public func prune() async throws {
        let activeKeys = Set(try await store.list().map(\.key))
        await files.prune(keeping: activeKeys)
    }

    public func add(_ item: ImageFavorite, data: Data) async throws {
        guard item.comic.sourceId != "local" else {
            throw LibraryValidationError("本地导入漫画不支持图片收藏")
        }
        if try await store.contains(key: item.key) {
            return
        }
        try await files.save(key: item.key, data: data)
        do {
            try await store.add(item)
        } catch {
            await files.delete(key: item.key)
            throw error
        }
    }

    public func remove(_ item: ImageFavorite) async throws {
        try await store.remove(keys: [item.key])
        await files.delete(key: item.key)
    }

    public func image(for item: ImageFavorite) async throws -> Data {
        if let cached = await files.load(key: item.key) {
            return cached
        }
        if let existingTask = inFlight[item.key] {
            return try await existingTask.value
        }
        guard let fetcher else {
            throw LibraryValidationError("收藏的图片未缓存且未配置远程获取器")
        }

        let task = Task<Data, Error> {
            try await self.performLimitedFetch(for: item, fetcher: fetcher)
        }
        inFlight[item.key] = task
        defer { inFlight.removeValue(forKey: item.key) }
        return try await task.value
    }

    private func performLimitedFetch(
        for item: ImageFavorite,
        fetcher: RemoteFetcher
    ) async throws -> Data {
        await acquireFetchSlot()
        defer { releaseFetchSlot() }

        guard try await store.contains(key: item.key) else {
            throw LibraryValidationError("图片收藏已移除")
        }
        let data = try await fetcher(item)
        // Deletion wins over a late remote fetch.
        if try await store.contains(key: item.key) {
            try await files.save(key: item.key, data: data)
        }
        return data
    }

    private func acquireFetchSlot() async {
        if activeFetches < Self.maxConcurrentFetches {
            activeFetches += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseFetchSlot() {
        if waiters.isEmpty {
            activeFetches -= 1
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}
