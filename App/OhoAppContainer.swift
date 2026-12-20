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
    public let downloadRepository: DownloadRepository
    public let backupRepository: BackupRepository
    public let backupCoordinator: BackupCoordinator
    public let tagTranslationRepository: TagTranslationRepository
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

    @Published public private(set) var isReady = false
    @Published public private(set) var startupError: String?
    @Published public private(set) var sourceDisplays: [String: SourceDisplay] = [:]
    @Published public private(set) var tagTranslationEnabled: Bool = false
    @Published public private(set) var tagDictionary: TagDictionary?
    @Published public private(set) var favoriteComicKeys: Set<String> = []
    @Published public private(set) var historyProgressByKey: [String: String] = [:]
    @Published public private(set) var showFavoriteBadge: Bool = true
    @Published public private(set) var showProgressBadge: Bool = true
    @Published public private(set) var activeNotification: AppNotification?
    private var loadingDisplayIds: Set<String> = []
    private var notificationDismissTask: Task<Void, Never>?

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

        let dbURL = appSupport.appendingPathComponent("oho.sqlite")
        let database = try SQLiteDatabase(fileURL: dbURL)
        self.database = database

        let preferencesStore = UserDefaultsPreferencesStore()
        self.preferencesStore = preferencesStore

        let appLog = AppLog(directory: appSupport.appendingPathComponent("logs", isDirectory: true))
        self.appLog = appLog
        self.diagnosticsRepository = DiagnosticsRepository(appLog: appLog)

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
            historyStore: database.history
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
        self.downloadPreferences = downloadPreferences
        self.explorePreferences = explorePreferences
        self.categoryPreferences = categoryPreferences
        self.searchPreferences = searchPreferences
        self.searchFilterPreferences = searchFilterPreferences
        self.followingPreferences = followingPreferences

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

        let downloadRepository = DownloadRepository(
            store: database.downloads,
            fileStore: downloadFileStore,
            coverStore: downloadCoverStore,
            preferences: downloadPreferences,
            sourceRepository: sourceRepository
        )
        self.downloadRepository = downloadRepository

        let backupRepository = BackupRepository(
            backupStore: database.backup,
            preferencesStore: preferencesStore,
            sourceRepository: sourceRepository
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
            cacheFileURL: appSupport.appendingPathComponent("tag_translation_db.json")
        )
        self.tagTranslationRepository = tagTranslationRepository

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
            await refreshDisplayMetadata()
            await refreshComicAnnotations()
            try? await comicCacheRetention.sync()

            let downloads = self.downloadRepository
            let tags = self.tagTranslationRepository
            await networkMonitor.start { connectivity in
                Task {
                    await downloads.updateNetwork(connectivity)
                    let updated = (try? await tags.checkForUpdates(connectivity: connectivity)) ?? false
                    if updated {
                        await self.refreshDisplayMetadata()
                    }
                }
            }

            let tagPrefsTask = Task { [weak self] in
                guard let self else { return }
                let stream = await self.preferencesStore.changes(for: [.tagTranslationEnabled])
                for await _ in stream {
                    await self.refreshDisplayMetadata()
                }
            }
            let cardPrefsTask = Task { [weak self] in
                guard let self else { return }
                let stream = await self.preferencesStore.changes(for: [.comicCardSettings])
                for await _ in stream {
                    await self.refreshComicCardPreferences()
                }
            }
            let favoritesWatchTask = Task { [weak self] in
                guard let self else { return }
                let stream = self.favoritesRepository.watch()
                for await snapshot in stream {
                    self.favoriteComicKeys = Set(snapshot.comics.map { $0.identity.key })
                }
            }
            let historyWatchTask = Task { [weak self] in
                guard let self else { return }
                let stream = self.historyRepository.watch()
                for await entries in stream {
                    self.historyProgressByKey = Self.buildHistoryProgressMap(entries)
                }
            }
            try await resources.own {
                tagPrefsTask.cancel()
                cardPrefsTask.cancel()
                favoritesWatchTask.cancel()
                historyWatchTask.cancel()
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
        notificationDismissTask?.cancel()
        notificationDismissTask = nil
        try? await resources.close()
    }

    // MARK: - Unified Notification System

    public func notify(_ message: String, kind: AppNotification.Kind = .info, duration: TimeInterval? = nil) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let notification = AppNotification(kind: kind, message: trimmed)
        activeNotification = notification
        notificationDismissTask?.cancel()
        let seconds = duration ?? (kind == .error ? 4.5 : 3.0)
        notificationDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if self?.activeNotification?.id == notification.id {
                self?.activeNotification = nil
            }
        }
    }

    public func notifySuccess(_ message: String) {
        notify(message, kind: .success)
    }

    public func notifyWarning(_ message: String) {
        notify(message, kind: .warning)
    }

    public func notifyError(_ message: String) {
        notify(message, kind: .error)
    }

    public func dismissNotification() {
        notificationDismissTask?.cancel()
        notificationDismissTask = nil
        activeNotification = nil
    }

    // MARK: - Display & Tag Translation Cache

    public func refreshDisplayMetadata() async {
        let displays = (try? await sourceRegistry.loadAllDisplays()) ?? [:]
        sourceDisplays = displays
        let tagSnap = await tagTranslationRepository.snapshot()
        tagTranslationEnabled = tagSnap.enabled
        tagDictionary = tagSnap.dictionary
    }

    public func refreshComicAnnotations() async {
        if let snapshot = try? await favoritesRepository.load() {
            favoriteComicKeys = Set(snapshot.comics.map { $0.identity.key })
        }
        if let entries = try? await historyRepository.list() {
            historyProgressByKey = Self.buildHistoryProgressMap(entries)
        }
        await refreshComicCardPreferences()
    }

    private func refreshComicCardPreferences() async {
        let cardPrefs = await ComicCardPreferences(store: preferencesStore).load()
        showFavoriteBadge = cardPrefs.showFavoriteBadge
        showProgressBadge = cardPrefs.showProgressBadge
    }

    private static func buildHistoryProgressMap(_ entries: [HistoryEntry]) -> [String: String] {
        var map: [String: String] = [:]
        map.reserveCapacity(entries.count)
        for entry in entries {
            let label = entry.progressLabel
            if !label.isEmpty {
                map[entry.identity.key] = label
            }
        }
        return map
    }

    public func display(for sourceId: String) -> SourceDisplay? {
        if sourceId == "local" {
            return importedComicDisplay
        }
        return sourceDisplays[sourceId]
    }

    public func ensureDisplayLoaded(for sourceId: String) async {
        guard sourceId != "local", sourceDisplays[sourceId] == nil, !loadingDisplayIds.contains(sourceId) else {
            return
        }
        loadingDisplayIds.insert(sourceId)
        defer { loadingDisplayIds.remove(sourceId) }
        if let saved = try? await sourceRegistry.loadDisplay(sourceId: sourceId) {
            sourceDisplays[sourceId] = saved
            return
        }
        if let instance = try? await sourceRepository.load(sourceId: sourceId) {
            sourceDisplays[sourceId] = await instance.descriptor.display
        }
    }

    public func displayLabel(for item: ComicDisplayItem) -> String {
        if tagTranslationEnabled,
            let translation = item.translation,
            let translated = tagDictionary?.translate(namespace: translation.namespace, name: translation.name),
            !translated.isEmpty
        {
            return translated
        }
        return item.text ?? ""
    }

    public func displayLabel(for item: ResolvedComicDisplayItem) -> String {
        displayLabel(for: item.item)
    }

    public func translateGroupLabel(_ label: String, fieldId: String) -> String {
        guard tagTranslationEnabled, let dict = tagDictionary else { return label }
        return dict.translateGroup(label) ?? dict.translateGroup(fieldId) ?? label
    }
}
