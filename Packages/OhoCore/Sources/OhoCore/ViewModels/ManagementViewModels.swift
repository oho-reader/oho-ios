import Foundation

// MARK: - LocalComicsViewModel

public enum LocalComicItem: Sendable, Equatable, Identifiable {
    case imported(ImportedComic)
    case downloaded(comic: ComicSummary, chapters: [ChapterDownloadInfo])

    public var id: String {
        identity.key
    }

    public var identity: ComicIdentity {
        switch self {
        case .imported(let comic):
            return .local(comic.id)
        case .downloaded(let comic, _):
            return comic.identity
        }
    }

    public var title: String {
        switch self {
        case .imported(let comic):
            return comic.title
        case .downloaded(let comic, _):
            return comic.title
        }
    }

    public var chapterCount: Int {
        switch self {
        case .imported(let comic):
            return comic.chapters.count
        case .downloaded(_, let chapters):
            return chapters.count
        }
    }

    public var pageCount: Int {
        switch self {
        case .imported(let comic):
            return comic.pageCount
        case .downloaded(_, let chapters):
            return chapters.reduce(0) { $0 + $1.pageCount }
        }
    }
}

/// Combines downloaded offline chapters and locally imported comics.
public actor LocalComicsViewModel {
    private let downloadRepository: DownloadRepository
    private let importedComicsRepository: ImportedComicsRepository
    private let exportCoordinator: ComicExportCoordinator

    public private(set) var items: [LocalComicItem] = []
    public private(set) var filteredItems: [LocalComicItem] = []
    public private(set) var searchQuery: String = ""
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var pendingImport: ImportCandidate?
    public private(set) var lastImportResult: ImportResult?
    public private(set) var error: String?

    public init(
        downloadRepository: DownloadRepository,
        importedComicsRepository: ImportedComicsRepository,
        exportCoordinator: ComicExportCoordinator? = nil
    ) {
        self.downloadRepository = downloadRepository
        self.importedComicsRepository = importedComicsRepository
        self.exportCoordinator = exportCoordinator ?? ComicExportCoordinator(deflateCodec: importedComicsRepository.deflateCodec)
    }

    public func load() async {
        error = nil
        do {
            let imported = try await importedComicsRepository.list()
            let downloaded = await downloadRepository.downloaded()

            var grouped: [String: (comic: ComicSummary, chapters: [ChapterDownloadInfo])] = [:]
            for info in downloaded {
                let key = info.comic.identity.key
                if var existing = grouped[key] {
                    existing.chapters.append(info)
                    grouped[key] = existing
                } else {
                    grouped[key] = (comic: info.comic, chapters: [info])
                }
            }

            var combined: [LocalComicItem] = imported.map { .imported($0) }
            let downloadItems: [LocalComicItem] = grouped.values.map { entry in
                let sortedChapters = entry.chapters.sorted { $0.chapter.order < $1.chapter.order }
                return .downloaded(comic: entry.comic, chapters: sortedChapters)
            }
            combined.append(contentsOf: downloadItems)
            combined.sort { NaturalCompare.compare($0.title, $1.title) == .orderedAscending }
            items = combined
            applySearch()
        } catch {
            self.error = String(describing: error)
        }
    }

    public func setSearchQuery(_ query: String) {
        searchQuery = query
        applySearch()
    }

    public func deleteSelected() async throws {
        let targets = filteredItems.filter { selection.contains($0.id) }
        for item in targets {
            try await deleteItem(item)
        }
        selection.clear()
        await load()
    }

    public func deleteComic(id: String) async throws {
        guard let item = items.first(where: { $0.id == id }) else { return }
        try await deleteItem(item)
        selection.selected.remove(id)
        await load()
    }

    public func deleteImportedChapters(comicId: String, chapterIds: [String]) async throws {
        try await importedComicsRepository.deleteChapters(comicId: comicId, chapterIds: chapterIds)
        await load()
    }

    public func deleteDownloadedChapters(downloadIds: [String]) async throws {
        try await downloadRepository.deleteChapters(ids: downloadIds)
        await load()
    }

    public func exportComic(id: String) async throws -> Data {
        guard let item = items.first(where: { $0.id == id }) else {
            throw LibraryValidationError("本地漫画不存在: \(id)")
        }
        var chapters: [(title: String, pages: [Data])] = []
        let metadata: ComicMetadata
        switch item {
        case .imported(let comic):
            metadata = comic.metadata
            for chapter in comic.chapters {
                let content = try await importedComicsRepository.chapterContent(
                    comicId: comic.id,
                    chapterId: chapter.id
                )
                var pages: [Data] = []
                pages.reserveCapacity(content.pageCount)
                for idx in 0..<content.pageCount {
                    pages.append(try await content.readPage(idx))
                }
                chapters.append((title: chapter.title, pages: pages))
            }
        case .downloaded(_, let downloadedChapters):
            metadata = ComicMetadata()
            for info in downloadedChapters {
                guard let content = await downloadRepository.chapterContent(downloadId: info.id) else {
                    continue
                }
                var pages: [Data] = []
                pages.reserveCapacity(content.pageCount)
                for idx in 0..<content.pageCount {
                    pages.append(try await content.readPage(idx))
                }
                chapters.append((title: info.chapter.title, pages: pages))
            }
        }
        return try await exportCoordinator.exportComic(
            title: item.title,
            metadata: metadata,
            chapters: chapters
        )
    }

    @discardableResult
    public func previewZIPImport(
        data: Data,
        filename: String
    ) async throws -> ImportCandidate {
        let candidate = try await importedComicsRepository.prepareZIPImport(
            archiveData: data,
            filename: filename
        )
        pendingImport = candidate
        return candidate
    }

    @discardableResult
    public func commitPendingImport(replaceConflicts: Bool) async throws -> ImportResult? {
        guard let pendingImport else { return nil }
        let result = try await importedComicsRepository.importCandidates(
            [pendingImport],
            replaceConflicts: replaceConflicts
        )
        self.pendingImport = nil
        lastImportResult = result
        await load()
        return result
    }

    public func clearPendingImport() {
        pendingImport = nil
    }

    public func toggleSelection(_ id: String) {
        selection.toggle(id)
    }

    public func selectAll() {
        selection.selectAll(filteredItems.map(\.id))
    }

    public func clearSelection() {
        selection.clear()
    }

    public func invertSelection() {
        selection.invert(among: filteredItems.map(\.id))
    }

    private func deleteItem(_ item: LocalComicItem) async throws {
        switch item {
        case .imported(let comic):
            try await importedComicsRepository.delete(comicId: comic.id)
        case .downloaded(_, let chapters):
            try await downloadRepository.deleteChapters(ids: chapters.map(\.id))
        }
    }

    private func applySearch() {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else {
            filteredItems = items
            return
        }
        filteredItems = items.filter { item in
            if item.title.lowercased().contains(needle) { return true }
            if case .imported(let comic) = item {
                if comic.metadata.authors.contains(where: { $0.lowercased().contains(needle) }) {
                    return true
                }
            }
            return false
        }
    }
}

// MARK: - DownloadsViewModel

public struct DownloadComicGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public let comic: ComicSummary
    public let tasks: [DownloadTask]
    public let progress: DownloadProgress

    public init(comic: ComicSummary, tasks: [DownloadTask]) {
        self.id = comic.identity.key
        self.comic = comic
        self.tasks = tasks
        self.progress = DownloadProgress(tasks)
    }
}

/// Presentation state and actions for the download queue.
public actor DownloadsViewModel {
    public struct State: Sendable, Equatable {
        public var tasks: [DownloadTask]
        public var groups: [DownloadComicGroup]
        public var overallProgress: DownloadProgress
        public var filterComicIdentity: ComicIdentity?
        public var connectivity: NetworkConnectivity
        public var wifiOnly: Bool
        public var networkBanner: String?
        public var error: String?

        public init(
            tasks: [DownloadTask] = [],
            groups: [DownloadComicGroup] = [],
            overallProgress: DownloadProgress = DownloadProgress([]),
            filterComicIdentity: ComicIdentity? = nil,
            connectivity: NetworkConnectivity = .wifi,
            wifiOnly: Bool = false,
            networkBanner: String? = nil,
            error: String? = nil
        ) {
            self.tasks = tasks
            self.groups = groups
            self.overallProgress = overallProgress
            self.filterComicIdentity = filterComicIdentity
            self.connectivity = connectivity
            self.wifiOnly = wifiOnly
            self.networkBanner = networkBanner
            self.error = error
        }
    }

    private let downloadRepository: DownloadRepository

    public private(set) var state: State
    private var broadcaster = StateBroadcaster<State>()

    public init(
        downloadRepository: DownloadRepository,
        initialConnectivity: NetworkConnectivity = .wifi
    ) {
        self.downloadRepository = downloadRepository
        self.state = State(connectivity: initialConnectivity)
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
            try await downloadRepository.initialize()
            let wifiOnly = await downloadRepository.preferences.isWifiOnly()
            let allTasks = await downloadRepository.tasks()
            let filterIdentity = state.filterComicIdentity
            let filteredTasks: [DownloadTask]
            if let filterIdentity {
                let targetKey = filterIdentity.key
                filteredTasks = allTasks.filter { $0.content.comic.identity.key == targetKey }
            } else {
                filteredTasks = allTasks
            }
            updateState {
                $0.wifiOnly = wifiOnly
                $0.tasks = filteredTasks
                Self.rebuildGroups(in: &$0)
                Self.updateBanner(in: &$0)
            }
        } catch {
            updateState { $0.error = String(describing: error) }
        }
    }

    public func setComicFilter(_ identity: ComicIdentity?) async {
        updateState { $0.filterComicIdentity = identity }
        await load()
    }

    public func updateNetwork(_ next: NetworkConnectivity) async {
        updateState {
            $0.connectivity = next
            Self.updateBanner(in: &$0)
        }
        await downloadRepository.updateNetwork(next)
        await load()
    }

    public func setWifiOnly(_ value: Bool) async throws {
        try await downloadRepository.setWifiOnly(value)
        updateState {
            $0.wifiOnly = value
            Self.updateBanner(in: &$0)
        }
        await load()
    }

    public func pause(taskId: String) async throws {
        try await downloadRepository.pause(taskId: taskId)
        await load()
    }

    public func resume(taskId: String) async throws {
        try await downloadRepository.resume(taskId: taskId)
        await load()
    }

    public func pauseAll() async throws {
        try await downloadRepository.pauseAll()
        await load()
    }

    public func resumeAll() async throws {
        try await downloadRepository.resumeAll()
        await load()
    }

    public func controlComic(identity: ComicIdentity, pause: Bool) async throws {
        try await downloadRepository.controlComic(identity: identity, pause: pause)
        await load()
    }

    public func reorderComics(keys: [String]) async throws {
        try await downloadRepository.reorderComics(keys: keys)
        await load()
    }

    public func reorderChapters(comicKey: String, taskIds: [String]) async throws {
        try await downloadRepository.reorderChapters(comicKey: comicKey, taskIds: taskIds)
        await load()
    }

    public func cancel(taskId: String) async throws {
        try await downloadRepository.cancel(taskId: taskId)
        await load()
    }

    private static func rebuildGroups(in state: inout State) {
        state.overallProgress = DownloadProgress(state.tasks)
        var order: [String] = []
        var byKey: [String: (comic: ComicSummary, tasks: [DownloadTask])] = [:]
        for task in state.tasks {
            let key = task.content.comic.identity.key
            if var entry = byKey[key] {
                entry.tasks.append(task)
                byKey[key] = entry
            } else {
                order.append(key)
                byKey[key] = (comic: task.content.comic, tasks: [task])
            }
        }
        state.groups = order.compactMap { key in
            guard let entry = byKey[key] else { return nil }
            return DownloadComicGroup(comic: entry.comic, tasks: entry.tasks)
        }
    }

    private static func updateBanner(in state: inout State) {
        switch state.connectivity {
        case .none:
            state.networkBanner = "等待网络连接"
        case .cellular where state.wifiOnly:
            state.networkBanner = "等待 Wi-Fi..."
        case .cellular, .wifi:
            state.networkBanner = nil
        }
    }
}

// MARK: - SourcesViewModel

/// Presentation state and actions for managing installed comic sources.
public actor SourcesViewModel {
    private let sourceRepository: SourceRepository
    private let remoteSourceRepository: RemoteSourceRepository?

    public private(set) var sources: [InstalledSource] = []
    public private(set) var availableUpdates: [String: RemoteSourceEntry] = [:]
    public private(set) var hasRepositories: Bool = false
    public private(set) var selectedSourceId: String?
    public private(set) var selectedSettingDeclarations: [[String: JSONValue]] = []
    public private(set) var selectedSettings: [String: JSONValue] = [:]
    public private(set) var lastActionResult: JSONValue?
    public private(set) var isBusy: Bool = false
    public private(set) var error: String?

    public init(
        sourceRepository: SourceRepository,
        remoteSourceRepository: RemoteSourceRepository? = nil
    ) {
        self.sourceRepository = sourceRepository
        self.remoteSourceRepository = remoteSourceRepository
    }

    public func load() async {
        error = nil
        do {
            sources = try await sourceRepository.listInstalled()
            if let remoteSourceRepository {
                hasRepositories = !(try await remoteSourceRepository.listRepositories()).isEmpty
                availableUpdates = await remoteSourceRepository.availableUpdates()
            } else {
                hasRepositories = false
                availableUpdates = [:]
            }
        } catch {
            self.error = String(describing: error)
        }
    }

    public func checkForUpdates() async {
        guard let remoteSourceRepository else { return }
        isBusy = true
        error = nil
        defer { isBusy = false }
        await remoteSourceRepository.refreshAll()
        availableUpdates = await remoteSourceRepository.availableUpdates()
    }

    public func updateSource(sourceId: String) async throws {
        guard let remoteSourceRepository else { return }
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            try await remoteSourceRepository.updateSource(sourceId: sourceId)
            await load()
        } catch {
            self.error = String(describing: error)
            throw error
        }
    }

    @discardableResult
    public func updateAll() async throws -> Int {
        guard let remoteSourceRepository else { return 0 }
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            let count = try await remoteSourceRepository.updateAll()
            await load()
            return count
        } catch {
            self.error = String(describing: error)
            throw error
        }
    }

    @discardableResult
    public func install(scriptData: Data, replaceExisting: Bool = true) async throws -> SourceManifest {
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            let manifest = try await sourceRepository.install(scriptData: scriptData, replaceExisting: replaceExisting)
            await load()
            return manifest
        } catch {
            self.error = String(describing: error)
            throw error
        }
    }

    public func setEnabled(sourceId: String, enabled: Bool) async throws {
        try await sourceRepository.setEnabled(sourceId: sourceId, enabled: enabled)
        await load()
    }

    public func reorder(ids: [String]) async throws {
        try await sourceRepository.reorder(ids: ids)
        await load()
    }

    public func remove(sourceId: String) async throws {
        try await sourceRepository.remove(sourceId: sourceId)
        if selectedSourceId == sourceId {
            selectedSourceId = nil
            selectedSettingDeclarations = []
            selectedSettings = [:]
        }
        await load()
    }

    public func loadSettings(sourceId: String) async throws {
        selectedSourceId = sourceId
        selectedSettingDeclarations = try await sourceRepository.settingDeclarations(sourceId: sourceId)
        selectedSettings = try await sourceRepository.settings(sourceId: sourceId)
    }

    public func saveSetting(sourceId: String, key: String, value: JSONValue?) async throws {
        try await sourceRepository.setSetting(sourceId: sourceId, key: key, value: value)
        if selectedSourceId == sourceId {
            selectedSettings = try await sourceRepository.settings(sourceId: sourceId)
        }
    }

    public func applySettings(sourceId: String, values: [String: JSONValue]) async throws {
        try await sourceRepository.applySettings(sourceId: sourceId, values: values)
        if selectedSourceId == sourceId {
            selectedSettings = try await sourceRepository.settings(sourceId: sourceId)
        }
    }

    @discardableResult
    public func runAction(
        sourceId: String,
        key: String,
        values: [String: JSONValue] = [:]
    ) async throws -> JSONValue {
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            let result = try await sourceRepository.runAction(sourceId: sourceId, key: key, values: values)
            lastActionResult = result
            return result
        } catch {
            self.error = String(describing: error)
            throw error
        }
    }
}

// MARK: - BackupViewModel

/// Presentation state and actions for `.ohobackup` and `.ohofavorites` archives.
public actor BackupViewModel {
    private let backupRepository: BackupRepository
    private let backupCoordinator: BackupCoordinator?

    public private(set) var isBusy: Bool = false
    public private(set) var lastSummary: BackupSummary?
    public private(set) var lastError: String?
    public private(set) var lastExportedKind: BackupKind?

    public init(backupRepository: BackupRepository, backupCoordinator: BackupCoordinator? = nil) {
        self.backupRepository = backupRepository
        self.backupCoordinator = backupCoordinator
    }

    public func exportBackup(
        kind: BackupKind,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations,
        now: Date = Date()
    ) async throws -> Data {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        do {
            let data: Data
            if let backupCoordinator {
                data = try await backupCoordinator.exportBackup(
                    kind: kind,
                    password: password,
                    iterations: iterations,
                    now: now
                )
            } else {
                data = try await backupRepository.export(
                    kind: kind,
                    password: password,
                    iterations: iterations,
                    now: now
                )
            }
            lastExportedKind = kind
            return data
        } catch {
            lastError = String(describing: error)
            throw error
        }
    }

    public func inspectBackup(
        data: Data,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations
    ) async throws -> BackupSummary {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        do {
            let summary: BackupSummary
            if let backupCoordinator {
                summary = try await backupCoordinator.inspectBackup(
                    data: data,
                    password: password,
                    iterations: iterations
                )
            } else {
                summary = try await backupRepository.inspect(
                    data: data,
                    password: password,
                    iterations: iterations
                )
            }
            lastSummary = summary
            return summary
        } catch {
            lastError = String(describing: error)
            throw error
        }
    }

    @discardableResult
    public func restoreBackup(
        data: Data,
        password: String? = nil,
        mode: BackupRestoreMode,
        iterations: Int = BackupEncryption.defaultIterations
    ) async throws -> BackupSummary {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        do {
            let summary: BackupSummary
            if let backupCoordinator {
                summary = try await backupCoordinator.restoreBackup(
                    data: data,
                    password: password,
                    mode: mode,
                    iterations: iterations
                )
            } else {
                summary = try await backupRepository.restore(
                    data: data,
                    password: password,
                    mode: mode,
                    iterations: iterations
                )
            }
            lastSummary = summary
            return summary
        } catch {
            lastError = String(describing: error)
            throw error
        }
    }

    public func clearStatus() {
        lastSummary = nil
        lastError = nil
        lastExportedKind = nil
    }
}

// MARK: - DiagnosticsViewModel

/// Presentation state and actions for viewing, filtering, and exporting diagnostic logs.
public actor DiagnosticsViewModel {
    private let diagnosticsRepository: DiagnosticsRepository

    public private(set) var filter: LogFilter = LogFilter()
    public private(set) var allEntries: [LogEntry] = []
    public private(set) var filteredEntries: [LogEntry] = []
    public private(set) var isVerbose: Bool = false
    public private(set) var storageAvailable: Bool = true
    public private(set) var holdUpdatesWhenScrolled: Bool = false
    public private(set) var pendingNewCount: Int = 0
    public private(set) var error: String?

    private var latestEntries: [LogEntry] = []

    public init(diagnosticsRepository: DiagnosticsRepository) {
        self.diagnosticsRepository = diagnosticsRepository
    }

    public func load(forceRefresh: Bool = false) async {
        error = nil
        isVerbose = await diagnosticsRepository.isVerbose()
        let history = await diagnosticsRepository.snapshot(forceRefresh: forceRefresh)
        storageAvailable = history.storageAvailable
        if holdUpdatesWhenScrolled && !allEntries.isEmpty {
            latestEntries = history.entries
            let knownIds = Set(allEntries.map(\.id))
            pendingNewCount = history.entries.filter { !knownIds.contains($0.id) }.count
            return
        }
        allEntries = history.entries
        latestEntries = history.entries
        pendingNewCount = 0
        applyFilter()
    }

    public func refresh() async {
        await load(forceRefresh: true)
    }

    public func setFilter(_ next: LogFilter) {
        filter = next
        applyFilter()
    }

    public func setQuery(_ query: String) {
        filter = LogFilter(levels: filter.levels, tags: filter.tags, sources: filter.sources, query: query)
        applyFilter()
    }

    public func setLevels(_ levels: Set<LogLevel>) {
        filter = LogFilter(levels: levels, tags: filter.tags, sources: filter.sources, query: filter.query)
        applyFilter()
    }

    public func toggleVerbose() async {
        await setVerbose(!isVerbose)
    }

    public func setVerbose(_ value: Bool) async {
        await diagnosticsRepository.setVerbose(value)
        isVerbose = value
    }

    public func setHoldUpdatesWhenScrolled(_ hold: Bool) {
        holdUpdatesWhenScrolled = hold
        if !hold && pendingNewCount > 0 {
            applyPendingUpdates()
        }
    }

    public func applyPendingUpdates() {
        allEntries = latestEntries
        pendingNewCount = 0
        applyFilter()
    }

    public func clear() async {
        await diagnosticsRepository.clear()
        allEntries = []
        latestEntries = []
        filteredEntries = []
        pendingNewCount = 0
    }

    public func exportText(appVersion: String = "0.0.1") async -> String {
        await diagnosticsRepository.exportText(filter: filter, appVersion: appVersion)
    }

    private func applyFilter() {
        filteredEntries = allEntries.filter { filter.matches($0) }
    }
}

// MARK: - SettingsViewModel

public struct SettingsSnapshot: Sendable, Equatable {
    public var theme: ThemePreferencesState
    public var comicCard: ComicCardPreferencesState
    public var home: HomePreferencesState
    public var favoriteOpenAction: FavoriteOpenAction
    public var searchFilterRules: [SearchFilterRule]
    public var commentKeywords: [String]
    public var followingAutoCheck: Bool
    public var tagTranslationEnabled: Bool
    public var reader: ReaderSettings
    public var downloadsWifiOnly: Bool
    public var downloadsConcurrency: Int

    public init(
        theme: ThemePreferencesState = ThemePreferencesState(),
        comicCard: ComicCardPreferencesState = ComicCardPreferencesState(),
        home: HomePreferencesState = HomePreferencesState(),
        favoriteOpenAction: FavoriteOpenAction = .menu,
        searchFilterRules: [SearchFilterRule] = [],
        commentKeywords: [String] = [],
        followingAutoCheck: Bool = false,
        tagTranslationEnabled: Bool = false,
        reader: ReaderSettings = ReaderSettings(),
        downloadsWifiOnly: Bool = false,
        downloadsConcurrency: Int = DownloadPreferences.defaultConcurrency
    ) {
        self.theme = theme
        self.comicCard = comicCard
        self.home = home
        self.favoriteOpenAction = favoriteOpenAction
        self.searchFilterRules = searchFilterRules
        self.commentKeywords = commentKeywords
        self.followingAutoCheck = followingAutoCheck
        self.tagTranslationEnabled = tagTranslationEnabled
        self.reader = reader
        self.downloadsWifiOnly = downloadsWifiOnly
        self.downloadsConcurrency = downloadsConcurrency
    }
}

/// Unified async state and actions for Appearance, Browsing, Reader, Downloads & Cache, and Security settings.
public actor SettingsViewModel {
    private let themePreferences: ThemePreferences
    private let comicCardPreferences: ComicCardPreferences
    private let homePreferences: HomePreferences
    private let favoriteOpenActionPreferences: FavoriteOpenActionPreferences
    private let searchFilterPreferences: SearchFilterPreferences
    private let commentFilterPreferences: CommentFilterPreferences
    private let followingPreferences: FollowingPreferences
    private let tagTranslationRepository: TagTranslationRepository
    private let readerPreferences: ReaderPreferences
    private let downloadPreferences: DownloadPreferences
    private let coverCache: CoverCache
    private let appLockRepository: AppLockRepository

    public private(set) var snapshot: SettingsSnapshot = SettingsSnapshot()
    public private(set) var coverCacheBytes: Int = 0
    public private(set) var isAppLockEnabled: Bool = false
    public private(set) var isAppLockLocked: Bool = false
    public private(set) var lastAppLockError: String?
    public private(set) var error: String?

    public init(
        themePreferences: ThemePreferences,
        comicCardPreferences: ComicCardPreferences,
        homePreferences: HomePreferences,
        favoriteOpenActionPreferences: FavoriteOpenActionPreferences,
        searchFilterPreferences: SearchFilterPreferences,
        commentFilterPreferences: CommentFilterPreferences,
        followingPreferences: FollowingPreferences,
        tagTranslationRepository: TagTranslationRepository,
        readerPreferences: ReaderPreferences,
        downloadPreferences: DownloadPreferences,
        coverCache: CoverCache,
        appLockRepository: AppLockRepository
    ) {
        self.themePreferences = themePreferences
        self.comicCardPreferences = comicCardPreferences
        self.homePreferences = homePreferences
        self.favoriteOpenActionPreferences = favoriteOpenActionPreferences
        self.searchFilterPreferences = searchFilterPreferences
        self.commentFilterPreferences = commentFilterPreferences
        self.followingPreferences = followingPreferences
        self.tagTranslationRepository = tagTranslationRepository
        self.readerPreferences = readerPreferences
        self.downloadPreferences = downloadPreferences
        self.coverCache = coverCache
        self.appLockRepository = appLockRepository
    }

    public func load() async {
        error = nil
        let theme = await themePreferences.load()
        let comicCard = await comicCardPreferences.load()
        let home = await homePreferences.load()
        let favoriteOpenAction = await favoriteOpenActionPreferences.openAction()
        let searchFilterRules = await searchFilterPreferences.loadRules()
        let commentKeywords = await commentFilterPreferences.loadKeywords()
        let followingAutoCheck = await followingPreferences.isEnabled()
        let tagTranslationEnabled = await tagTranslationRepository.isEnabled()
        let reader = await readerPreferences.load()
        let wifiOnly = await downloadPreferences.isWifiOnly()
        let concurrency = await downloadPreferences.concurrency()

        snapshot = SettingsSnapshot(
            theme: theme,
            comicCard: comicCard,
            home: home,
            favoriteOpenAction: favoriteOpenAction,
            searchFilterRules: searchFilterRules,
            commentKeywords: commentKeywords,
            followingAutoCheck: followingAutoCheck,
            tagTranslationEnabled: tagTranslationEnabled,
            reader: reader,
            downloadsWifiOnly: wifiOnly,
            downloadsConcurrency: concurrency
        )
        coverCacheBytes = await coverCache.totalBytes()
        isAppLockEnabled = await appLockRepository.isEnabled
        isAppLockLocked = await appLockRepository.isLocked
        lastAppLockError = await appLockRepository.lastError
    }

    // MARK: - Appearance

    public func setThemeMode(_ mode: ThemeAppearance) async throws {
        try await themePreferences.setMode(mode)
        snapshot.theme = await themePreferences.load()
    }

    public func setThemePalette(_ palette: ThemePalette) async throws {
        try await themePreferences.setPalette(palette)
        snapshot.theme = await themePreferences.load()
    }

    public func setShowFavoriteBadge(_ value: Bool) async throws {
        try await comicCardPreferences.setShowFavoriteBadge(value)
        snapshot.comicCard = await comicCardPreferences.load()
    }

    public func setShowProgressBadge(_ value: Bool) async throws {
        try await comicCardPreferences.setShowProgressBadge(value)
        snapshot.comicCard = await comicCardPreferences.load()
    }

    public func setHomeCardVisible(_ card: HomeCard, _ visible: Bool) async throws {
        try await homePreferences.setVisible(card, visible)
        snapshot.home = await homePreferences.load()
    }

    public func setHomeCardThumbnails(_ card: HomeCard, _ shown: Bool) async throws {
        try await homePreferences.setThumbnails(card, shown)
        snapshot.home = await homePreferences.load()
    }

    public func reorderHomeCards(from oldIndex: Int, to newIndex: Int) async throws {
        try await homePreferences.reorder(from: oldIndex, to: newIndex)
        snapshot.home = await homePreferences.load()
    }

    // MARK: - Browsing

    public func setFavoriteOpenAction(_ action: FavoriteOpenAction) async throws {
        try await favoriteOpenActionPreferences.setOpenAction(action)
        snapshot.favoriteOpenAction = action
    }

    public func addSearchFilterRule(_ rule: SearchFilterRule) async throws {
        try await searchFilterPreferences.add(rule)
        snapshot.searchFilterRules = await searchFilterPreferences.loadRules()
    }

    public func removeSearchFilterRule(at index: Int) async throws {
        try await searchFilterPreferences.remove(at: index)
        snapshot.searchFilterRules = await searchFilterPreferences.loadRules()
    }

    public func saveSearchFilterRules(_ rules: [SearchFilterRule]) async throws {
        try await searchFilterPreferences.saveRules(rules)
        snapshot.searchFilterRules = await searchFilterPreferences.loadRules()
    }

    @discardableResult
    public func addCommentKeyword(_ keyword: String) async throws -> Bool {
        let added = try await commentFilterPreferences.add(keyword)
        snapshot.commentKeywords = await commentFilterPreferences.loadKeywords()
        return added
    }

    public func removeCommentKeyword(at index: Int) async throws {
        try await commentFilterPreferences.remove(at: index)
        snapshot.commentKeywords = await commentFilterPreferences.loadKeywords()
    }

    public func setCommentKeywords(_ keywords: [String]) async throws {
        try await commentFilterPreferences.setKeywords(keywords)
        snapshot.commentKeywords = await commentFilterPreferences.loadKeywords()
    }

    public func setFollowingAutoCheck(_ value: Bool) async throws {
        try await followingPreferences.setEnabled(value)
        snapshot.followingAutoCheck = value
    }

    public func setTagTranslationEnabled(_ value: Bool) async throws {
        try await tagTranslationRepository.setEnabled(value)
        snapshot.tagTranslationEnabled = value
    }

    // MARK: - Reader

    public func saveReaderSettings(_ settings: ReaderSettings) async throws {
        try await readerPreferences.save(settings)
        snapshot.reader = await readerPreferences.load()
    }

    public func setReadingMode(_ mode: ReadingMode) async throws {
        try await readerPreferences.setMode(mode)
        snapshot.reader = await readerPreferences.load()
    }

    public func setPreloadPages(_ count: Int) async throws {
        try await readerPreferences.setPreloadPages(count)
        snapshot.reader = await readerPreferences.load()
    }

    public func setTapToTurn(_ enabled: Bool) async throws {
        try await readerPreferences.setTapToTurn(enabled)
        snapshot.reader = await readerPreferences.load()
    }

    public func setDoubleTapZoom(_ enabled: Bool) async throws {
        try await readerPreferences.setDoubleTapZoom(enabled)
        snapshot.reader = await readerPreferences.load()
    }

    public func setLongPressZoom(_ enabled: Bool) async throws {
        try await readerPreferences.setLongPressZoom(enabled)
        snapshot.reader = await readerPreferences.load()
    }

    // MARK: - Downloads & Cache

    public func setDownloadsWifiOnly(_ value: Bool) async throws {
        try await downloadPreferences.setWifiOnly(value)
        snapshot.downloadsWifiOnly = value
    }

    public func setDownloadsConcurrency(_ value: Int) async throws {
        try await downloadPreferences.setConcurrency(value)
        snapshot.downloadsConcurrency = await downloadPreferences.concurrency()
    }

    public func refreshCoverCacheSize() async {
        coverCacheBytes = await coverCache.totalBytes()
    }

    public func clearCoverCache() async {
        await coverCache.clear()
        coverCacheBytes = await coverCache.totalBytes()
    }

    // MARK: - Security

    public func setAppLockEnabled(_ enabled: Bool) async {
        await appLockRepository.setEnabled(enabled)
        isAppLockEnabled = await appLockRepository.isEnabled
        isAppLockLocked = await appLockRepository.isLocked
        lastAppLockError = await appLockRepository.lastError
    }

    public func unlockApp() async {
        await appLockRepository.unlock()
        isAppLockLocked = await appLockRepository.isLocked
        lastAppLockError = await appLockRepository.lastError
    }
}
