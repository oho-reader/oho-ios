import Foundation
import Observation
import OhoCore

// MARK: - AppNotificationState

/// Focused global notification state observed only by `AppNotificationHostView`.
@MainActor
@Observable
public final class AppNotificationState {
    public private(set) var activeNotification: AppNotification?

    @ObservationIgnored
    private var dismissTask: Task<Void, Never>?
    @ObservationIgnored
    private let appLog: AppLog?

    public init(appLog: AppLog? = nil) {
        self.appLog = appLog
    }

    public func notify(
        _ message: String,
        kind: AppNotification.Kind = .info,
        duration: TimeInterval? = nil,
        logToAppLog: Bool = true
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if kind == .error, logToAppLog, let appLog {
            Task {
                await appLog.error(
                    tag: "ui",
                    message: trimmed,
                    error: trimmed,
                    deduplicate: false
                )
            }
        }
        let notification = AppNotification(kind: kind, message: trimmed)
        activeNotification = notification
        dismissTask?.cancel()
        let seconds = duration ?? (kind == .error ? 4.5 : 3.0)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if self?.activeNotification?.id == notification.id {
                self?.activeNotification = nil
            }
        }
    }

    public func success(_ message: String) {
        notify(message, kind: .success)
    }

    public func warning(_ message: String) {
        notify(message, kind: .warning)
    }

    public func error(_ message: String, logToAppLog: Bool = true) {
        notify(message, kind: .error, logToAppLog: logToAppLog)
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        activeNotification = nil
    }
}

// MARK: - ComicAnnotationsState

/// Global favorite and reading-progress badge state observed only by cover/row views.
@MainActor
@Observable
public final class ComicAnnotationsState {
    public private(set) var favoriteComicKeys: Set<String> = []
    public private(set) var historyProgressByKey: [String: String] = [:]
    public private(set) var historyEntryByKey: [String: HistoryEntry] = [:]
    public private(set) var showFavoriteBadge: Bool = true
    public private(set) var showProgressBadge: Bool = true

    @ObservationIgnored private let favoritesRepository: FavoritesRepository
    @ObservationIgnored private let historyRepository: HistoryRepository
    @ObservationIgnored private let preferencesStore: UserDefaultsPreferencesStore

    public init(
        favoritesRepository: FavoritesRepository,
        historyRepository: HistoryRepository,
        preferencesStore: UserDefaultsPreferencesStore
    ) {
        self.favoritesRepository = favoritesRepository
        self.historyRepository = historyRepository
        self.preferencesStore = preferencesStore
    }

    public func refresh() async {
        if let snapshot = try? await favoritesRepository.load() {
            favoriteComicKeys = Set(snapshot.comics.map { $0.identity.key })
        }
        if let entries = try? await historyRepository.list() {
            historyProgressByKey = Self.buildHistoryProgressMap(entries)
            historyEntryByKey = Self.buildHistoryEntryMap(entries)
        }
        await refreshCardPreferences()
    }

    public func refreshCardPreferences() async {
        let cardPrefs = await ComicCardPreferences(store: preferencesStore).load()
        showFavoriteBadge = cardPrefs.showFavoriteBadge
        showProgressBadge = cardPrefs.showProgressBadge
    }

    public func startObserving() -> [Task<Void, Never>] {
        let cardPrefsTask = Task { [weak self] in
            guard let self else { return }
            let cardPrefs = ComicCardPreferences(store: self.preferencesStore)
            let stream = await cardPrefs.watch()
            for await next in stream {
                self.showFavoriteBadge = next.showFavoriteBadge
                self.showProgressBadge = next.showProgressBadge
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
                self.historyEntryByKey = Self.buildHistoryEntryMap(entries)
            }
        }
        return [cardPrefsTask, favoritesWatchTask, historyWatchTask]
    }

    private static func buildHistoryEntryMap(_ entries: [HistoryEntry]) -> [String: HistoryEntry] {
        var map: [String: HistoryEntry] = [:]
        map.reserveCapacity(entries.count)
        for entry in entries {
            map[entry.identity.key] = entry
        }
        return map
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
}

// MARK: - DisplayMetadataState

/// Global source display descriptors and tag translation cache.
@MainActor
@Observable
public final class DisplayMetadataState {
    public private(set) var sourceDisplays: [String: SourceDisplay] = [:]
    public private(set) var tagTranslationEnabled: Bool = false
    public private(set) var tagDictionary: TagDictionary?

    @ObservationIgnored private let sourceRegistry: SourceRegistry
    @ObservationIgnored private let sourceRepository: SourceRepository
    @ObservationIgnored private let tagTranslationRepository: TagTranslationRepository
    @ObservationIgnored private let preferencesStore: UserDefaultsPreferencesStore
    @ObservationIgnored private var loadingDisplayIds: Set<String> = []

    public init(
        sourceRegistry: SourceRegistry,
        sourceRepository: SourceRepository,
        tagTranslationRepository: TagTranslationRepository,
        preferencesStore: UserDefaultsPreferencesStore
    ) {
        self.sourceRegistry = sourceRegistry
        self.sourceRepository = sourceRepository
        self.tagTranslationRepository = tagTranslationRepository
        self.preferencesStore = preferencesStore
    }

    public func refresh() async {
        let displays = (try? await sourceRegistry.loadAllDisplays()) ?? [:]
        sourceDisplays = displays
        let tagSnap = await tagTranslationRepository.snapshot()
        tagTranslationEnabled = tagSnap.enabled
        tagDictionary = tagSnap.dictionary
    }

    public func startObserving() -> [Task<Void, Never>] {
        let tagPrefsTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.tagTranslationRepository.watchEnabled()
            for await _ in stream {
                await self.refresh()
            }
        }
        return [tagPrefsTask]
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
