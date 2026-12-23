import Foundation

// MARK: - ThemePreferences

public struct ThemePreferencesState: Sendable, Equatable {
    public var mode: ThemeAppearance
    public var palette: ThemePalette

    public init(mode: ThemeAppearance = .system, palette: ThemePalette = .pink) {
        self.mode = mode
        self.palette = palette
    }
}

private func watchPreferences<State: Sendable>(
    store: any PreferencesStore,
    keys: Set<PrefKey>,
    load: @escaping @Sendable () async -> State
) -> AsyncStream<State> {
    AsyncStream { continuation in
        let task = Task {
            let stream = await store.changes(for: keys)
            for await _ in stream {
                if Task.isCancelled { break }
                continuation.yield(await load())
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            task.cancel()
        }
    }
}

public actor ThemePreferences {
    public static let storageKey = PrefKey.themeSettings
    private let store: any PreferencesStore

    public func watch() -> AsyncStream<ThemePreferencesState> {
        watchPreferences(store: store, keys: [Self.storageKey]) { [self] in
            await self.load()
        }
    }

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func load() async -> ThemePreferencesState {
        guard let map = await store.getJSONMap(.themeSettings) else {
            return ThemePreferencesState()
        }
        let mode = map["mode"]?.stringValue.flatMap { ThemeAppearance(rawValue: $0) } ?? .system
        let palette = map["palette"]?.stringValue.flatMap { ThemePalette(rawValue: $0) } ?? .pink
        return ThemePreferencesState(mode: mode, palette: palette)
    }

    public func save(_ state: ThemePreferencesState) async throws {
        try await store.setJSONMap(
            .themeSettings,
            [
                "mode": .string(state.mode.rawValue),
                "palette": .string(state.palette.rawValue),
            ])
    }

    public func setMode(_ mode: ThemeAppearance) async throws {
        var state = await load()
        state.mode = mode
        try await save(state)
    }

    public func setPalette(_ palette: ThemePalette) async throws {
        var state = await load()
        state.palette = palette
        try await save(state)
    }
}

// MARK: - HomePreferences

public struct HomePreferencesState: Sendable, Equatable {
    public var order: [HomeCard]
    public var hidden: Set<HomeCard>
    public var withoutThumbnails: Set<HomeCard>

    public init(
        order: [HomeCard] = HomeCard.allCases,
        hidden: Set<HomeCard> = [],
        withoutThumbnails: Set<HomeCard> = []
    ) {
        self.order = order
        self.hidden = hidden
        self.withoutThumbnails = withoutThumbnails
    }

    public func isVisible(_ card: HomeCard) -> Bool {
        !hidden.contains(card)
    }

    public func showsThumbnails(_ card: HomeCard) -> Bool {
        !withoutThumbnails.contains(card)
    }
}

public actor HomePreferences {
    public static let storageKey = PrefKey.homeSettings
    private let store: any PreferencesStore

    public func watch() -> AsyncStream<HomePreferencesState> {
        watchPreferences(store: store, keys: [Self.storageKey]) { [self] in
            await self.load()
        }
    }

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func load() async -> HomePreferencesState {
        guard let map = await store.getJSONMap(.homeSettings) else {
            return HomePreferencesState()
        }
        var order: [HomeCard] = []
        if let rawOrder = map["order"]?.arrayValue {
            for item in rawOrder {
                if let name = item.stringValue, let card = HomeCard(rawValue: name), !order.contains(card) {
                    order.append(card)
                }
            }
        }
        for card in HomeCard.allCases where !order.contains(card) {
            order.append(card)
        }
        func decodeSet(_ key: String) -> Set<HomeCard> {
            guard let items = map[key]?.arrayValue else { return [] }
            return Set(items.compactMap(\.stringValue).compactMap { HomeCard(rawValue: $0) })
        }
        return HomePreferencesState(
            order: order,
            hidden: decodeSet("hidden"),
            withoutThumbnails: decodeSet("withoutThumbnails")
        )
    }

    public func save(_ state: HomePreferencesState) async throws {
        try await store.setJSONMap(
            .homeSettings,
            [
                "order": .array(state.order.map { .string($0.rawValue) }),
                "hidden": .array(state.hidden.map { .string($0.rawValue) }),
                "withoutThumbnails": .array(state.withoutThumbnails.map { .string($0.rawValue) }),
            ])
    }

    public func reorder(from oldIndex: Int, to newIndex: Int) async throws {
        var state = await load()
        guard state.order.indices.contains(oldIndex),
            (0..<state.order.count).contains(newIndex)
        else { return }
        let card = state.order.remove(at: oldIndex)
        state.order.insert(card, at: newIndex)
        try await save(state)
    }

    public func setVisible(_ card: HomeCard, _ visible: Bool) async throws {
        var state = await load()
        if visible {
            state.hidden.remove(card)
        } else {
            state.hidden.insert(card)
        }
        try await save(state)
    }

    public func setThumbnails(_ card: HomeCard, _ shown: Bool) async throws {
        var state = await load()
        if shown {
            state.withoutThumbnails.remove(card)
        } else {
            state.withoutThumbnails.insert(card)
        }
        try await save(state)
    }
}

// MARK: - ComicCardPreferences

public struct ComicCardPreferencesState: Sendable, Equatable {
    public var showFavoriteBadge: Bool
    public var showProgressBadge: Bool

    public init(showFavoriteBadge: Bool = true, showProgressBadge: Bool = true) {
        self.showFavoriteBadge = showFavoriteBadge
        self.showProgressBadge = showProgressBadge
    }
}

public actor ComicCardPreferences {
    public static let storageKey = PrefKey.comicCardSettings
    private let store: any PreferencesStore

    public func watch() -> AsyncStream<ComicCardPreferencesState> {
        watchPreferences(store: store, keys: [Self.storageKey]) { [self] in
            await self.load()
        }
    }

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func load() async -> ComicCardPreferencesState {
        guard let map = await store.getJSONMap(.comicCardSettings) else {
            return ComicCardPreferencesState()
        }
        return ComicCardPreferencesState(
            showFavoriteBadge: map["showFavoriteBadge"]?.boolValue ?? true,
            showProgressBadge: map["showProgressBadge"]?.boolValue ?? true
        )
    }

    public func save(_ state: ComicCardPreferencesState) async throws {
        try await store.setJSONMap(
            .comicCardSettings,
            [
                "showFavoriteBadge": .bool(state.showFavoriteBadge),
                "showProgressBadge": .bool(state.showProgressBadge),
            ])
    }

    public func setShowFavoriteBadge(_ value: Bool) async throws {
        var state = await load()
        state.showFavoriteBadge = value
        try await save(state)
    }

    public func setShowProgressBadge(_ value: Bool) async throws {
        var state = await load()
        state.showProgressBadge = value
        try await save(state)
    }
}

// MARK: - ReaderPreferences

public actor ReaderPreferences {
    public static let storageKey = PrefKey.readerSettings
    private let store: any PreferencesStore

    public func watch() -> AsyncStream<ReaderSettings> {
        watchPreferences(store: store, keys: [Self.storageKey]) { [self] in
            await self.load()
        }
    }

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func load() async -> ReaderSettings {
        guard let map = await store.getJSONMap(.readerSettings) else {
            return ReaderSettings()
        }
        return ReaderSettings.fromJSON(map)
    }

    public func save(_ settings: ReaderSettings) async throws {
        try await store.setJSONMap(.readerSettings, settings.toJSON())
    }

    public func setMode(_ mode: ReadingMode) async throws {
        let current = await load()
        try await save(current.with(mode: mode))
    }

    public func setPreloadPages(_ count: Int) async throws {
        let current = await load()
        try await save(current.with(preloadPages: count))
    }

    public func setTapToTurn(_ enabled: Bool) async throws {
        let current = await load()
        try await save(current.with(tapToTurn: enabled))
    }

    public func setDoubleTapZoom(_ enabled: Bool) async throws {
        let current = await load()
        try await save(current.with(doubleTapZoom: enabled))
    }

    public func setLongPressZoom(_ enabled: Bool) async throws {
        let current = await load()
        try await save(current.with(longPressZoom: enabled))
    }
}

// MARK: - SearchPreferences

public struct SearchPreferencesState: Sendable, Equatable {
    public var history: [String]
    public var selectedSourceId: String?
    public var filters: [String: [String: JSONValue]]
    public var order: [String]
    public var disabled: Set<String>

    public init(
        history: [String] = [],
        selectedSourceId: String? = nil,
        filters: [String: [String: JSONValue]] = [:],
        order: [String] = [],
        disabled: Set<String> = []
    ) {
        self.history = history
        self.selectedSourceId = selectedSourceId
        self.filters = filters
        self.order = order
        self.disabled = disabled
    }
}

public actor SearchPreferences {
    public static let storageKey = PrefKey.searchPreferences
    public static let historyLimit = 50
    private let store: any PreferencesStore

    public func watch() -> AsyncStream<SearchPreferencesState> {
        watchPreferences(store: store, keys: [Self.storageKey]) { [self] in
            await self.load()
        }
    }

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func load() async -> SearchPreferencesState {
        guard let map = await store.getJSONMap(.searchPreferences) else {
            return SearchPreferencesState()
        }
        var history: [String] = []
        if let rawHistory = map["history"]?.arrayValue {
            var seen: Set<String> = []
            for item in rawHistory {
                guard let trimmed = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !trimmed.isEmpty,
                    seen.insert(trimmed).inserted
                else { continue }
                history.append(trimmed)
                if history.count >= Self.historyLimit { break }
            }
        }
        var filters: [String: [String: JSONValue]] = [:]
        if let rawFilters = map["filters"]?.objectValue {
            for (sourceId, entry) in rawFilters {
                if let obj = entry.objectValue {
                    filters[sourceId] = obj
                }
            }
        }
        var order: [String] = []
        if let rawOrder = map["order"]?.arrayValue {
            var seen: Set<String> = []
            for item in rawOrder {
                if let id = item.stringValue, seen.insert(id).inserted {
                    order.append(id)
                }
            }
        }
        let disabled = Set(map["disabled"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        return SearchPreferencesState(
            history: history,
            selectedSourceId: map["source"]?.stringValue,
            filters: filters,
            order: order,
            disabled: disabled
        )
    }

    public func save(_ state: SearchPreferencesState) async throws {
        var filterJSON: [String: JSONValue] = [:]
        for (sourceId, values) in state.filters {
            filterJSON[sourceId] = .object(values)
        }
        try await store.setJSONMap(
            .searchPreferences,
            [
                "source": state.selectedSourceId.map { .string($0) } ?? .null,
                "history": .array(state.history.prefix(Self.historyLimit).map { .string($0) }),
                "filters": .object(filterJSON),
                "order": .array(state.order.map { .string($0) }),
                "disabled": .array(state.disabled.sorted().map { .string($0) }),
            ])
    }

    public func recordQuery(_ query: String) async throws {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var state = await load()
        state.history.removeAll { $0 == trimmed }
        state.history.insert(trimmed, at: 0)
        if state.history.count > Self.historyLimit {
            state.history.removeSubrange(Self.historyLimit...)
        }
        try await save(state)
    }

    public func removeHistory(_ query: String) async throws {
        var state = await load()
        state.history.removeAll { $0 == query }
        try await save(state)
    }

    public func clearHistory() async throws {
        var state = await load()
        state.history.removeAll()
        try await save(state)
    }

    public func selectSource(_ sourceId: String?) async throws {
        var state = await load()
        state.selectedSourceId = sourceId
        try await save(state)
    }

    public func setFilters(for sourceId: String, values: [String: JSONValue]) async throws {
        var state = await load()
        state.filters[sourceId] = values
        try await save(state)
    }

    public func setEnabled(_ sourceId: String, _ enabled: Bool) async throws {
        var state = await load()
        if enabled {
            state.disabled.remove(sourceId)
        } else {
            state.disabled.insert(sourceId)
        }
        try await save(state)
    }

    public func setOrder(_ order: [String]) async throws {
        var state = await load()
        state.order = order
        try await save(state)
    }
}

// MARK: - SearchFilterPreferences

public actor SearchFilterPreferences {
    public static let storageKey = PrefKey.searchSettings
    private let store: any PreferencesStore

    public func watch() -> AsyncStream<[SearchFilterRule]> {
        watchPreferences(store: store, keys: [Self.storageKey]) { [self] in
            await self.loadRules()
        }
    }

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func loadRules() async -> [SearchFilterRule] {
        guard let map = await store.getJSONMap(.searchSettings),
            let rawRules = map["rules"]?.arrayValue
        else {
            return []
        }
        return rawRules.compactMap { SearchFilterRule.fromJSON($0) }
    }

    public func saveRules(_ rules: [SearchFilterRule]) async throws {
        try await store.setJSONMap(
            .searchSettings,
            [
                "rules": .array(rules.map { .object($0.toJSON()) })
            ])
    }

    public func hides(_ comic: ComicSummary, display: SourceDisplay? = nil) async -> Bool {
        let rules = await loadRules()
        return rules.contains { $0.matches(comic, display: display) }
    }

    public func add(_ rule: SearchFilterRule) async throws {
        var rules = await loadRules()
        rules.append(rule)
        try await saveRules(rules)
    }

    public func update(at index: Int, rule: SearchFilterRule) async throws {
        var rules = await loadRules()
        guard rules.indices.contains(index) else { return }
        rules[index] = rule
        try await saveRules(rules)
    }

    public func reorder(from oldIndex: Int, to newIndex: Int) async throws {
        var rules = await loadRules()
        guard rules.indices.contains(oldIndex), (0..<rules.count).contains(newIndex) else { return }
        let moved = rules.remove(at: oldIndex)
        rules.insert(moved, at: newIndex)
        try await saveRules(rules)
    }

    public func remove(at index: Int) async throws {
        var rules = await loadRules()
        guard rules.indices.contains(index) else { return }
        rules.remove(at: index)
        try await saveRules(rules)
    }
}

// MARK: - ExplorePreferences

public struct ExplorePreferencesState: Sendable, Equatable {
    public var order: [String]
    public var disabled: Set<String>
    public var filters: [String: [String: JSONValue]]

    public init(
        order: [String] = [],
        disabled: Set<String> = [],
        filters: [String: [String: JSONValue]] = [:]
    ) {
        self.order = order
        self.disabled = disabled
        self.filters = filters
    }

    public func isEnabled(_ key: String) -> Bool {
        !disabled.contains(key)
    }
}

public actor ExplorePreferences {
    public static let orderKey = PrefKey.exploreOrder
    public static let disabledKey = PrefKey.exploreDisabled
    public static let filtersKey = PrefKey.exploreFilters

    public func watch() -> AsyncStream<ExplorePreferencesState> {
        watchPreferences(store: store, keys: [Self.orderKey, Self.disabledKey]) { [self] in
            await self.load()
        }
    }
    private let store: any PreferencesStore

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func load() async -> ExplorePreferencesState {
        let order = await store.getStringList(.exploreOrder) ?? []
        let disabled = Set(await store.getStringList(.exploreDisabled) ?? [])
        let rawFilters = await store.getJSONMap(.exploreFilters) ?? [:]
        var filters: [String: [String: JSONValue]] = [:]
        for (key, value) in rawFilters {
            if let obj = value.objectValue {
                filters[key] = obj
            }
        }
        return ExplorePreferencesState(order: order, disabled: disabled, filters: filters)
    }

    public func setOrder(_ order: [String]) async throws {
        var seen: Set<String> = []
        let deduped = order.filter { seen.insert($0).inserted }
        try await store.setStringList(.exploreOrder, deduped)
    }

    public func setEnabled(_ key: String, _ enabled: Bool) async throws {
        var disabled = Set(await store.getStringList(.exploreDisabled) ?? [])
        if enabled {
            disabled.remove(key)
        } else {
            disabled.insert(key)
        }
        try await store.setStringList(.exploreDisabled, disabled.sorted())
    }

    public func filters(for key: String) async -> [String: JSONValue] {
        let raw = await store.getJSONMap(.exploreFilters) ?? [:]
        return raw[key]?.objectValue ?? [:]
    }

    public func setFilters(_ values: [String: JSONValue], for key: String) async throws {
        var raw = await store.getJSONMap(.exploreFilters) ?? [:]
        raw[key] = .object(values)
        try await store.setJSONMap(.exploreFilters, raw)
    }
}

// MARK: - CategoryPreferences

public struct CategoryPreferencesState: Sendable, Equatable {
    public var selectedSourceId: String?
    public var order: [String]
    public var disabled: Set<String>
    public var filters: [String: [String: JSONValue]]

    public init(
        selectedSourceId: String? = nil,
        order: [String] = [],
        disabled: Set<String> = [],
        filters: [String: [String: JSONValue]] = [:]
    ) {
        self.selectedSourceId = selectedSourceId
        self.order = order
        self.disabled = disabled
        self.filters = filters
    }

    public func isEnabled(_ sourceId: String) -> Bool {
        !disabled.contains(sourceId)
    }
}

public actor CategoryPreferences {
    public static let sourceKey = PrefKey.categorySource
    public static let orderKey = PrefKey.categoryOrder
    public static let disabledKey = PrefKey.categoryDisabled

    public func watch() -> AsyncStream<CategoryPreferencesState> {
        watchPreferences(store: store, keys: [Self.orderKey, Self.disabledKey]) { [self] in
            await self.load()
        }
    }
    public static let filtersKey = PrefKey.categoryFilters
    private let store: any PreferencesStore

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func load() async -> CategoryPreferencesState {
        let selected = await store.getString(.categorySource)
        let order = await store.getStringList(.categoryOrder) ?? []
        let disabled = Set(await store.getStringList(.categoryDisabled) ?? [])
        let rawFilters = await store.getJSONMap(.categoryFilters) ?? [:]
        var filters: [String: [String: JSONValue]] = [:]
        for (key, value) in rawFilters {
            if let obj = value.objectValue {
                filters[key] = obj
            }
        }
        return CategoryPreferencesState(
            selectedSourceId: selected,
            order: order,
            disabled: disabled,
            filters: filters
        )
    }

    public func selectSource(_ sourceId: String) async throws {
        try await store.setString(.categorySource, sourceId)
    }

    public func setOrder(_ order: [String]) async throws {
        var seen: Set<String> = []
        let deduped = order.filter { seen.insert($0).inserted }
        try await store.setStringList(.categoryOrder, deduped)
    }

    public func setEnabled(_ sourceId: String, _ enabled: Bool) async throws {
        var disabled = Set(await store.getStringList(.categoryDisabled) ?? [])
        if enabled {
            disabled.remove(sourceId)
        } else {
            disabled.insert(sourceId)
        }
        try await store.setStringList(.categoryDisabled, disabled.sorted())
    }

    public func filters(for key: String) async -> [String: JSONValue] {
        let raw = await store.getJSONMap(.categoryFilters) ?? [:]
        return raw[key]?.objectValue ?? [:]
    }

    public func setFilters(_ values: [String: JSONValue], for key: String) async throws {
        var raw = await store.getJSONMap(.categoryFilters) ?? [:]
        raw[key] = .object(values)
        try await store.setJSONMap(.categoryFilters, raw)
    }
}

// MARK: - FollowingPreferences

public actor FollowingPreferences {
    public static let enabledKey = PrefKey.followingAutoCheck
    public static let dayKey = PrefKey.followingLastAutomaticDay
    private let store: any PreferencesStore

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func isEnabled() async -> Bool {
        await store.getBool(.followingAutoCheck) ?? false
    }

    public func setEnabled(_ value: Bool) async throws {
        try await store.setBool(.followingAutoCheck, value)
    }

    public func lastAutomaticDay() async -> String? {
        await store.getString(.followingLastAutomaticDay)
    }

    public func claimDay(_ date: Date = Date()) async throws -> Bool {
        guard await isEnabled() else { return false }
        let day = Self.formatDay(date)
        if await lastAutomaticDay() == day {
            return false
        }
        try await store.setString(.followingLastAutomaticDay, day)
        return true
    }

    private static func formatDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }
}

// MARK: - ImageFavoritesPreferences

public actor ImageFavoritesPreferences {
    public static let layoutKey = PrefKey.imageFavoritesMasonry
    private let store: any PreferencesStore

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func loadMasonry() async -> Bool {
        await store.getBool(.imageFavoritesMasonry) ?? false
    }

    public func setMasonry(_ value: Bool) async throws {
        try await store.setBool(.imageFavoritesMasonry, value)
    }
}

// MARK: - CommentFilterPreferences

public actor CommentFilterPreferences {
    public static let storageKey = PrefKey.commentKeywords
    private let store: any PreferencesStore

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func loadKeywords() async -> [String] {
        let raw = await store.getStringList(.commentKeywords) ?? []
        return Self.normalize(raw)
    }

    public func hides(_ content: String) async -> Bool {
        let keywords = await loadKeywords()
        let lower = content.lowercased()
        return keywords.contains { lower.contains($0.lowercased()) }
    }

    @discardableResult
    public func add(_ keyword: String) async throws -> Bool {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var keywords = await loadKeywords()
        guard !keywords.contains(where: { $0.lowercased() == trimmed.lowercased() }) else {
            return false
        }
        keywords.append(trimmed)
        try await store.setStringList(.commentKeywords, keywords)
        return true
    }

    public func setKeywords(_ keywords: [String]) async throws {
        try await store.setStringList(.commentKeywords, Self.normalize(keywords))
    }

    public func reorder(from oldIndex: Int, to newIndex: Int) async throws {
        var keywords = await loadKeywords()
        guard keywords.indices.contains(oldIndex), (0..<keywords.count).contains(newIndex) else { return }
        let moved = keywords.remove(at: oldIndex)
        keywords.insert(moved, at: newIndex)
        try await store.setStringList(.commentKeywords, keywords)
    }

    public func remove(at index: Int) async throws {
        var keywords = await loadKeywords()
        guard keywords.indices.contains(index) else { return }
        keywords.remove(at: index)
        try await store.setStringList(.commentKeywords, keywords)
    }

    public static func normalize(_ raw: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for value in raw {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if seen.insert(lower).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

// MARK: - FavoriteOpenActionPreferences

public actor FavoriteOpenActionPreferences {
    public static let storageKey = PrefKey.favoritesOpenAction
    private let store: any PreferencesStore

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func openAction() async -> FavoriteOpenAction {
        guard let name = await store.getString(.favoritesOpenAction),
            let action = FavoriteOpenAction(rawValue: name)
        else {
            return .menu
        }
        return action
    }

    public func setOpenAction(_ action: FavoriteOpenAction) async throws {
        try await store.setString(.favoritesOpenAction, action.rawValue)
    }
}

// MARK: - DownloadPreferences

public actor DownloadPreferences {
    public static let wifiOnlyKey = PrefKey.downloadsWifiOnly
    public static let concurrencyKey = PrefKey.downloadsConcurrency
    public static let defaultConcurrency = 4
    public static let minConcurrency = 1
    public static let maxConcurrency = 6

    private let store: any PreferencesStore

    public init(store: any PreferencesStore) {
        self.store = store
    }

    public func isWifiOnly() async -> Bool {
        await store.getBool(.downloadsWifiOnly) ?? false
    }

    public func setWifiOnly(_ value: Bool) async throws {
        try await store.setBool(.downloadsWifiOnly, value)
    }

    public func concurrency() async -> Int {
        guard let raw = await store.getString(.downloadsConcurrency),
            let value = Int(raw)
        else {
            return Self.defaultConcurrency
        }
        return min(max(value, Self.minConcurrency), Self.maxConcurrency)
    }

    public func setConcurrency(_ value: Int) async throws {
        let clamped = min(max(value, Self.minConcurrency), Self.maxConcurrency)
        try await store.setString(.downloadsConcurrency, String(clamped))
    }
}
