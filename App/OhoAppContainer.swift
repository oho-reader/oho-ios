import Foundation
import OhoCore
import SwiftUI

/// Root composition container wiring native iOS adapters with `OhoCore` repositories,
/// caches, preferences, and LIFO `AppResources` cleanup.
@MainActor
public final class OhoAppContainer: ObservableObject {
    public let resources: AppResources
    public let database: SQLiteDatabase
    public let preferencesStore: UserDefaultsPreferencesStore
    public let appLog: AppLog
    public let diagnosticsRepository: DiagnosticsRepository
    public let privacyService: BiometricAppPrivacy
    public let appLockRepository: AppLockRepository
    public let networkMonitor: NetworkConnectivityMonitor
    public let webViewSession: WKWebViewSourceSession
    public let secretsStore: KeychainSourceSecrets
    public let deflateCodec: ZlibDeflateCodec

    // Caches & file stores
    public let comicCache: ComicCache
    public let coverCache: CoverCache
    public let downloadFileStore: DownloadFileStore
    public let downloadCoverStore: DownloadCoverStore
    public let favoriteImageStore: FavoriteImageStore
    public let importedComicFileStore: ImportedComicFileStore

    // Library repositories
    public let snapshotRepository: ComicSnapshotRepository
    public let favoritesRepository: FavoritesRepository
    public let historyRepository: HistoryRepository
    public let readLaterRepository: ReadLaterRepository
    public let followingRepository: FollowingRepository
    public let imageFavoritesRepository: ImageFavoritesRepository
    public let importedComicsRepository: ImportedComicsRepository

    // Sources, discovery & reading
    public let sourceRegistry: SourceRegistry
    public let sourceRepository: SourceRepository
    public let remoteSourceRepository: RemoteSourceRepository
    public let downloadRepository: DownloadRepository
    public let backupRepository: BackupRepository
    public let backupCoordinator: BackupCoordinator
    public let tagTranslationRepository: TagTranslationRepository
    public let appUpdateService: AppUpdateService
    public let comicRepository: ComicRepository
    public let exploreRepository: ExploreRepository
    public let categoryRepository: CategoryRepository
    public let searchRepository: SearchRepository
    public let sourceFavoritesRepository: SourceFavoritesRepository
    public let followingCheckCoordinator: FollowingCheckCoordinator
    public let comicCacheRetention: ComicCacheRetention

    // Typed preference controllers
    public let downloadPreferences: DownloadPreferences
    public let explorePreferences: ExplorePreferences
    public let categoryPreferences: CategoryPreferences
    public let searchPreferences: SearchPreferences
    public let searchFilterPreferences: SearchFilterPreferences
    public let followingPreferences: FollowingPreferences
    public let favoriteOpenActionPreferences: FavoriteOpenActionPreferences

    // Focused @Observable state modules (fine-grained SwiftUI tracking without container-wide invalidation)
    public let notifications: AppNotificationState
    public let annotations: ComicAnnotationsState
    public let displayMetadata: DisplayMetadataState

    @Published public private(set) var isReady = false
    @Published public private(set) var startupError: String?

    public init(baseDirectory: URL? = nil) throws {
        let fm = FileManager.default
        let appSupport =
            baseDirectory
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory.appendingPathComponent("Oho", isDirectory: true)
        let cachesDir =
            fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? appSupport.appendingPathComponent("Caches", isDirectory: true)

        try fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try fm.createDirectory(at: cachesDir, withIntermediateDirectories: true)

        let resources = AppResources()
        self.resources = resources

        let appLog = AppLog(directory: appSupport.appendingPathComponent("logs", isDirectory: true))
        self.appLog = appLog
        self.diagnosticsRepository = DiagnosticsRepository(appLog: appLog)

        let dbURL = appSupport.appendingPathComponent("oho.sqlite")
        let database = try SQLiteDatabase(fileURL: dbURL, log: appLog)
        self.database = database

        let preferencesStore = UserDefaultsPreferencesStore()
        self.preferencesStore = preferencesStore

        let privacyService = BiometricAppPrivacy()
        self.privacyService = privacyService
        self.appLockRepository = AppLockRepository(authentication: privacyService, privacy: privacyService)

        let networkMonitor = NetworkConnectivityMonitor()
        self.networkMonitor = networkMonitor

        let webViewSession = WKWebViewSourceSession()
        self.webViewSession = webViewSession

        let secretsStore = KeychainSourceSecrets()
        self.secretsStore = secretsStore
        self.deflateCodec = ZlibDeflateCodec()

        // Caches & file stores
        let comicCache = ComicCache(directory: cachesDir.appendingPathComponent("comic_cache", isDirectory: true))
        let coverCache = CoverCache(directory: cachesDir.appendingPathComponent("cover_cache", isDirectory: true))
        let downloadFileStore = DownloadFileStore(
            rootDirectory: appSupport.appendingPathComponent("downloads", isDirectory: true)
        )
        let downloadCoverStore = DownloadCoverStore(
            rootDirectory: appSupport.appendingPathComponent("download_covers", isDirectory: true)
        )
        let favoriteImageStore = FavoriteImageStore(baseDirectory: appSupport)
        let importedComicFileStore = ImportedComicFileStore(baseDirectory: appSupport)

        self.comicCache = comicCache
        self.coverCache = coverCache
        self.downloadFileStore = downloadFileStore
        self.downloadCoverStore = downloadCoverStore
        self.favoriteImageStore = favoriteImageStore
        self.importedComicFileStore = importedComicFileStore

        // Library repositories
        self.snapshotRepository = ComicSnapshotRepository(store: database.snapshots)
        let favoritesRepository = FavoritesRepository(store: database.favorites)
        let historyRepository = HistoryRepository(store: database.history)
        let readLaterRepository = ReadLaterRepository(store: database.readLater)
        let followingRepository = FollowingRepository(store: database.following)
        let importedComicsRepository = ImportedComicsRepository(
            store: database.importedComics,
            files: importedComicFileStore,
            historyStore: database.history,
            deflateCodec: deflateCodec,
            log: appLog
        )
        self.favoritesRepository = favoritesRepository
        self.historyRepository = historyRepository
        self.readLaterRepository = readLaterRepository
        self.followingRepository = followingRepository
        self.importedComicsRepository = importedComicsRepository

        // Preferences
        let downloadPreferences = DownloadPreferences(store: preferencesStore)
        let explorePreferences = ExplorePreferences(store: preferencesStore)
        let categoryPreferences = CategoryPreferences(store: preferencesStore)
        let searchPreferences = SearchPreferences(store: preferencesStore)
        let searchFilterPreferences = SearchFilterPreferences(store: preferencesStore)
        let followingPreferences = FollowingPreferences(store: preferencesStore)
        let favoriteOpenActionPreferences = FavoriteOpenActionPreferences(store: preferencesStore)
        self.downloadPreferences = downloadPreferences
        self.explorePreferences = explorePreferences
        self.categoryPreferences = categoryPreferences
        self.searchPreferences = searchPreferences
        self.searchFilterPreferences = searchFilterPreferences
        self.followingPreferences = followingPreferences
        self.favoriteOpenActionPreferences = favoriteOpenActionPreferences

        // Source runtime stack (JavaScriptCore + SwiftSoup + CoreGraphics + Keychain + WKWebView)
        let sourceRegistry = SourceRegistry(
            sourcesStore: database.sources,
            snapshotsStore: database.snapshots,
            secretsStore: secretsStore
        )
        let sourceRepository = SourceRepository(
            rootDirectory: appSupport.appendingPathComponent("sources", isDirectory: true),
            registry: sourceRegistry,
            runtimeFactory: JavaScriptCoreRuntimeFactory(),
            httpTransport: URLSessionHTTPTransport(),
            htmlEngine: SwiftSoupHTMLQueryService(),
            imageService: CoreGraphicsImageHost(),
            webViewService: webViewSession,
            log: appLog
        )
        self.sourceRegistry = sourceRegistry
        self.sourceRepository = sourceRepository

        let remoteSourceRepository = RemoteSourceRepository(
            store: database.sourceRepositories,
            sourceRepository: sourceRepository,
            client: RemoteSourceCatalogClient(httpTransport: URLSessionHTTPTransport()),
            log: appLog
        )
        self.remoteSourceRepository = remoteSourceRepository

        let downloadRepository = DownloadRepository(
            store: database.downloads,
            fileStore: downloadFileStore,
            coverStore: downloadCoverStore,
            preferences: downloadPreferences,
            sourceRepository: sourceRepository,
            log: appLog
        )
        self.downloadRepository = downloadRepository

        let backupRepository = BackupRepository(
            backupStore: database.backup,
            preferencesStore: preferencesStore,
            sourceRepository: sourceRepository,
            remoteSourceRepository: remoteSourceRepository,
            deflateCodec: deflateCodec,
            log: appLog
        )
        self.backupRepository = backupRepository

        let comicCacheRetention = ComicCacheRetention(
            comicCache: comicCache,
            coverCache: coverCache,
            favoritesRepository: favoritesRepository,
            historyRepository: historyRepository,
            readLaterRepository: readLaterRepository,
            followingRepository: followingRepository,
            downloadRepository: downloadRepository
        )
        self.comicCacheRetention = comicCacheRetention

        self.backupCoordinator = BackupCoordinator(
            repository: backupRepository,
            onBeforeExport: {
                try? await comicCache.flush()
                try? await coverCache.flush()
            },
            onAfterRestore: { _ in
                try? await comicCacheRetention.sync()
            }
        )

        let tagTranslationRepository = TagTranslationRepository(
            preferencesStore: preferencesStore,
            cacheFileURL: appSupport.appendingPathComponent("tag_translation_db.json"),
            log: appLog
        )
        self.tagTranslationRepository = tagTranslationRepository

        self.appUpdateService = AppUpdateService(
            httpTransport: URLSessionHTTPTransport(),
            log: appLog
        )

        let comicRepository = ComicRepository(
            sourceRepository: sourceRepository,
            importedComicsRepository: importedComicsRepository,
            downloadRepository: downloadRepository,
            comicCache: comicCache,
            coverCache: coverCache,
            snapshotRepository: snapshotRepository,
            followingRepository: followingRepository,
            httpTransport: URLSessionHTTPTransport(),
            log: appLog
        )
        self.comicRepository = comicRepository

        let imageFavoritesRepository = ImageFavoritesRepository(
            store: database.imageFavorites,
            files: favoriteImageStore,
            fetcher: { item in
                let chapter = try await comicRepository.chapter(
                    comic: item.comic,
                    chapterId: item.chapterId
                )
                guard item.pageIndex >= 0, item.pageIndex < chapter.pageCount else {
                    throw LibraryValidationError("收藏的图片已不可用")
                }
                return try await chapter.readPage(item.pageIndex)
            }
        )
        self.imageFavoritesRepository = imageFavoritesRepository

        self.exploreRepository = ExploreRepository(
            sourceRepository: sourceRepository,
            preferences: explorePreferences,
            comicCache: comicCache
        )
        self.categoryRepository = CategoryRepository(
            sourceRepository: sourceRepository,
            preferences: categoryPreferences,
            comicCache: comicCache
        )
        self.searchRepository = SearchRepository(
            sourceRepository: sourceRepository,
            preferences: searchPreferences,
            filterPreferences: searchFilterPreferences,
            tagTranslationRepository: tagTranslationRepository,
            comicCache: comicCache
        )
        self.sourceFavoritesRepository = SourceFavoritesRepository(
            sourceRepository: sourceRepository,
            comicCache: comicCache
        )
        self.followingCheckCoordinator = FollowingCheckCoordinator(
            followingRepository: followingRepository,
            comicRepository: comicRepository,
            preferences: followingPreferences
        )

        self.notifications = AppNotificationState(appLog: appLog)
        self.annotations = ComicAnnotationsState(
            favoritesRepository: favoritesRepository,
            historyRepository: historyRepository,
            preferencesStore: preferencesStore
        )
        self.displayMetadata = DisplayMetadataState(
            sourceRegistry: sourceRegistry,
            sourceRepository: sourceRepository,
            tagTranslationRepository: tagTranslationRepository,
            preferencesStore: preferencesStore
        )
    }

    /// Initializes repositories, registers LIFO cleanup closures in `AppResources`,
    /// starts network monitoring, and syncs cache retention.
    public func start() async {
        guard !isReady else { return }
        do {
            // Register LIFO cleanup (last registered runs first).
            try await resources.own { [database] in
                await database.close()
            }
            try await resources.own { [sourceRepository] in
                await sourceRepository.close()
            }
            try await resources.own { [downloadRepository] in
                await downloadRepository.close()
            }
            try await resources.own { [networkMonitor] in
                await networkMonitor.stop()
            }
            try await resources.own { [comicCache, coverCache] in
                try? await comicCache.flush()
                try? await coverCache.flush()
            }

            try await appLockRepository.load()
            try await sourceRepository.initialize()
            try await downloadRepository.initialize()
            await tagTranslationRepository.restore()
            await displayMetadata.refresh()
            await annotations.refresh()
            try? await comicCacheRetention.sync()

            let downloads = self.downloadRepository
            let tags = self.tagTranslationRepository
            let metadata = self.displayMetadata
            await networkMonitor.start { connectivity in
                Task {
                    await downloads.updateNetwork(connectivity)
                    let updated = (try? await tags.checkForUpdates(connectivity: connectivity)) ?? false
                    if updated {
                        await metadata.refresh()
                    }
                }
            }

            let observationTasks = displayMetadata.startObserving() + annotations.startObserving()
            try await resources.own {
                for task in observationTasks {
                    task.cancel()
                }
            }

            isReady = true
            startupError = nil
            await appLog.info(tag: "app", message: "App initialized")
        } catch {
            startupError = "\(error)"
            await appLog.error(tag: "app", message: "App initialization failed", error: "\(error)")
        }
    }

    /// Tears down all app-owned resources in LIFO order.
    public func shutdown() async {
        notifications.dismiss()
        try? await resources.close()
    }
}
