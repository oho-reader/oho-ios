import Foundation

public struct PersistenceError: Error, Sendable, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

public struct StoredSourceRecord: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let manifestJson: String
    public let scriptName: String
    public let enabled: Bool
    public let sortOrder: Int
    public let repositoryUrl: String?

    public init(
        id: String,
        manifestJson: String,
        scriptName: String,
        enabled: Bool = true,
        sortOrder: Int = 0,
        repositoryUrl: String? = nil
    ) {
        self.id = id
        self.manifestJson = manifestJson
        self.scriptName = scriptName
        self.enabled = enabled
        self.sortOrder = sortOrder
        self.repositoryUrl = repositoryUrl
    }
}

public struct StoredSourceSetting: Sendable, Codable, Equatable, Hashable {
    public let sourceId: String
    public let key: String
    public let valueJson: String?
    public let secret: Bool

    public init(sourceId: String, key: String, valueJson: String?, secret: Bool = false) {
        self.sourceId = sourceId
        self.key = key
        self.valueJson = valueJson
        self.secret = secret
    }
}

public enum BackupRestoreMode: String, Sendable, Codable, Equatable, Hashable {
    case merge
    case overwrite
}

public struct DatabaseBackupPayload: Sendable, Codable, Equatable {
    public var schemaVersion: Int
    public var snapshots: [String: ComicSummary]
    public var displays: [String: SourceDisplay]
    public var following: [FollowingEntry]
    public var imageFavorites: [ImageFavorite]
    public var favoriteLists: [FavoriteList]
    public var favoriteComics: [FavoriteComic]
    public var favoriteMemberships: [FavoriteMembership]
    public var favoriteCustomOrders: [Int: [String]]
    public var favoriteViews: [String: FavoriteViewSettings]
    public var lastVisitedListId: Int?
    public var history: [HistoryEntry]
    public var readLater: [ReadLaterEntry]
    public var localComics: [ImportedComic]
    public var sources: [StoredSourceRecord]
    public var sourceRepositories: [SourceRepositoryConfig]
    public var sourceSettings: [StoredSourceSetting]
    public var sourceState: [String: [String: JSONValue]]
    public var downloadTasks: [DownloadTask]
    public var downloadedChapters: [ChapterDownloadInfo]

    public init(
        schemaVersion: Int = OhoSQLiteSchema.schemaVersion,
        snapshots: [String: ComicSummary] = [:],
        displays: [String: SourceDisplay] = [:],
        following: [FollowingEntry] = [],
        imageFavorites: [ImageFavorite] = [],
        favoriteLists: [FavoriteList] = [],
        favoriteComics: [FavoriteComic] = [],
        favoriteMemberships: [FavoriteMembership] = [],
        favoriteCustomOrders: [Int: [String]] = [:],
        favoriteViews: [String: FavoriteViewSettings] = [:],
        lastVisitedListId: Int? = nil,
        history: [HistoryEntry] = [],
        readLater: [ReadLaterEntry] = [],
        localComics: [ImportedComic] = [],
        sources: [StoredSourceRecord] = [],
        sourceRepositories: [SourceRepositoryConfig] = [],
        sourceSettings: [StoredSourceSetting] = [],
        sourceState: [String: [String: JSONValue]] = [:],
        downloadTasks: [DownloadTask] = [],
        downloadedChapters: [ChapterDownloadInfo] = []
    ) {
        self.schemaVersion = schemaVersion
        self.snapshots = snapshots
        self.displays = displays
        self.following = following
        self.imageFavorites = imageFavorites
        self.favoriteLists = favoriteLists
        self.favoriteComics = favoriteComics
        self.favoriteMemberships = favoriteMemberships
        self.favoriteCustomOrders = favoriteCustomOrders
        self.favoriteViews = favoriteViews
        self.lastVisitedListId = lastVisitedListId
        self.history = history
        self.readLater = readLater
        self.localComics = localComics
        self.sources = sources
        self.sourceRepositories = sourceRepositories
        self.sourceSettings = sourceSettings
        self.sourceState = sourceState
        self.downloadTasks = downloadTasks
        self.downloadedChapters = downloadedChapters
    }
}

public protocol ComicSnapshotsStoreProtocol: Sendable {
    func saveSnapshot(_ summary: ComicSummary) async throws
    func loadSnapshot(identity: ComicIdentity) async throws -> ComicSummary?
    func loadSnapshots(identities: [ComicIdentity]) async throws -> [String: ComicSummary]
    func saveDisplay(sourceId: String, display: SourceDisplay) async throws
    func loadDisplay(sourceId: String) async throws -> SourceDisplay?
    func loadAllDisplays() async throws -> [String: SourceDisplay]
}

public protocol FavoritesStoreProtocol: Sendable {
    func loadSnapshot() async throws -> FavoritesSnapshot
    func watchSnapshot() -> AsyncStream<FavoritesSnapshot>
    func createList(name: String) async throws -> Int
    func renameList(id: Int, name: String) async throws
    func deleteList(id: Int) async throws
    func reorderLists(ids: [Int]) async throws
    func rememberList(id: Int?) async throws
    func addComic(_ item: FavoriteItem, to listIds: Set<Int>) async throws
    func setComicLists(_ item: FavoriteItem, listIds: Set<Int>) async throws
    func removeComic(identity: ComicIdentity, from listId: Int?) async throws
    func reorderComics(listId: Int, keys: [String]) async throws
    func loadView(key: String) async throws -> FavoriteViewSettings
    func saveView(key: String, settings: FavoriteViewSettings) async throws
}

public protocol HistoryStoreProtocol: Sendable {
    func list() async throws -> [HistoryEntry]
    func watch() -> AsyncStream<[HistoryEntry]>
    func find(identity: ComicIdentity) async throws -> HistoryEntry?
    func save(_ entry: HistoryEntry) async throws
    func delete(identities: [ComicIdentity]) async throws
}

public protocol ReadLaterStoreProtocol: Sendable {
    func list() async throws -> [ReadLaterEntry]
    func watch() -> AsyncStream<[ReadLaterEntry]>
    func add(_ entry: ReadLaterEntry) async throws
    func delete(identities: [ComicIdentity]) async throws
}

public protocol FollowingStoreProtocol: Sendable {
    func list() async throws -> [FollowingEntry]
    func watch() -> AsyncStream<[FollowingEntry]>
    func upsert(_ entry: FollowingEntry) async throws
    func delete(identities: [ComicIdentity]) async throws
}

public protocol ImageFavoritesStoreProtocol: Sendable {
    func list() async throws -> [ImageFavorite]
    func watch() -> AsyncStream<[ImageFavorite]>
    func contains(key: String) async throws -> Bool
    func add(_ item: ImageFavorite) async throws
    func remove(keys: [String]) async throws
}

public protocol ImportedComicsStoreProtocol: Sendable {
    func list() async throws -> [ImportedComic]
    func watch() -> AsyncStream<[ImportedComic]>
    func find(id: String) async throws -> ImportedComic?
    func save(_ comic: ImportedComic) async throws
    func delete(id: String) async throws
}

public protocol DownloadsStoreProtocol: Sendable {
    func listTasks() async throws -> [DownloadTask]
    func listDownloaded() async throws -> [ChapterDownloadInfo]
    func upsertTask(_ task: DownloadTask) async throws
    func removeTask(id: String) async throws
    func reorderTasks(ids: [String]) async throws
    func publishDownload(taskId: String, info: ChapterDownloadInfo) async throws
    func deleteDownloaded(ids: [String]) async throws
}

public protocol SourcesStoreProtocol: Sendable {
    func listSources() async throws -> [StoredSourceRecord]
    func upsertSource(_ source: StoredSourceRecord) async throws
    func setEnabled(id: String, enabled: Bool) async throws
    func reorderSources(ids: [String]) async throws
    func removeSource(id: String) async throws
    func loadSettings(sourceId: String) async throws -> [StoredSourceSetting]
    func saveSetting(sourceId: String, key: String, value: JSONValue?, secret: Bool) async throws
    func loadState(sourceId: String) async throws -> [String: JSONValue]
    func saveState(sourceId: String, key: String, value: JSONValue) async throws
    func removeState(sourceId: String, key: String) async throws
}

public protocol SourceRepositoriesStoreProtocol: Sendable {
    func listRepositories() async throws -> [SourceRepositoryConfig]
    func saveRepository(_ config: SourceRepositoryConfig) async throws
    func removeRepository(url: String) async throws
    func replaceAllRepositories(_ configs: [SourceRepositoryConfig]) async throws
}

public protocol BackupStoreProtocol: Sendable {
    func exportAll() async throws -> DatabaseBackupPayload
    func restoreAll(_ payload: DatabaseBackupPayload, mode: BackupRestoreMode) async throws
}
