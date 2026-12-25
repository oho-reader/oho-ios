import Foundation

public enum ReadingMode: String, CaseIterable, Sendable, Codable, Hashable {
    case leftToRight
    case rightToLeft
    case continuous

    public var label: String {
        switch self {
        case .leftToRight: return "从左到右"
        case .rightToLeft: return "从右到左"
        case .continuous: return "连续滚动"
        }
    }
}

/// Application-wide reader choices; position and zoom belong to the session.
public struct ReaderSettings: Sendable, Codable, Equatable, Hashable {
    public static let maxPreloadPages = 10

    public let mode: ReadingMode
    public let preloadPages: Int
    public let tapToTurn: Bool
    public let doubleTapZoom: Bool
    public let longPressZoom: Bool

    public init(
        mode: ReadingMode = .leftToRight,
        preloadPages: Int = 3,
        tapToTurn: Bool = false,
        doubleTapZoom: Bool = true,
        longPressZoom: Bool = false
    ) {
        self.mode = mode
        self.preloadPages = min(max(preloadPages, 0), Self.maxPreloadPages)
        self.tapToTurn = tapToTurn
        self.doubleTapZoom = doubleTapZoom
        self.longPressZoom = longPressZoom
    }

    public func with(
        mode: ReadingMode? = nil,
        preloadPages: Int? = nil,
        tapToTurn: Bool? = nil,
        doubleTapZoom: Bool? = nil,
        longPressZoom: Bool? = nil
    ) -> ReaderSettings {
        ReaderSettings(
            mode: mode ?? self.mode,
            preloadPages: preloadPages ?? self.preloadPages,
            tapToTurn: tapToTurn ?? self.tapToTurn,
            doubleTapZoom: doubleTapZoom ?? self.doubleTapZoom,
            longPressZoom: longPressZoom ?? self.longPressZoom
        )
    }

    public func toJSON() -> [String: JSONValue] {
        [
            "mode": .string(mode.rawValue),
            "preloadPages": .int(Int64(preloadPages)),
            "tapToTurn": .bool(tapToTurn),
            "doubleTapZoom": .bool(doubleTapZoom),
            "longPressZoom": .bool(longPressZoom),
        ]
    }

    public static func fromJSON(_ json: [String: JSONValue]) -> ReaderSettings {
        let mode = json["mode"]?.stringValue.flatMap { ReadingMode(rawValue: $0) } ?? .leftToRight
        let preload = json["preloadPages"]?.intValue.flatMap { (0...maxPreloadPages).contains($0) ? $0 : nil } ?? 3
        return ReaderSettings(
            mode: mode,
            preloadPages: preload,
            tapToTurn: json["tapToTurn"]?.boolValue == true,
            doubleTapZoom: json["doubleTapZoom"]?.boolValue != false,
            longPressZoom: json["longPressZoom"]?.boolValue == true
        )
    }
}

/// Zero-based page and the fraction of its height above the viewport.
public struct ReadingPosition: Sendable, Codable, Equatable, Hashable {
    public let pageIndex: Int
    public let pageOffset: Double
    public let completed: Bool

    public init(pageIndex: Int = 0, pageOffset: Double = 0, completed: Bool = false) {
        self.pageIndex = pageIndex
        self.pageOffset = pageOffset
        self.completed = completed
    }
}

public enum ReadingResumePolicy: String, Sendable, Codable, Hashable {
    case requireSavedChapter
    case firstAvailableChapter
}

/// Viewport-relative leading/trailing edges (in viewport fractions) of a visible continuous-mode page.
public struct VisiblePageEdge: Sendable, Equatable, Hashable {
    public let index: Int
    public let leading: Double
    public let trailing: Double

    public init(index: Int, leading: Double, trailing: Double) {
        self.index = index
        self.leading = leading
        self.trailing = trailing
    }
}

/// Exact 1:1 port of Flutter `selectReadingPage`: edges are viewport fractions, not image-center positions.
public func selectReadingPage(_ positions: [VisiblePageEdge], pageCount: Int) -> Int {
    let visible = positions.filter { $0.trailing > 0.001 && $0.leading < 1.0 }
    guard let first = visible.first else { return 0 }
    if visible.contains(where: { $0.index == 0 && $0.leading >= -0.001 }) {
        return 0
    }
    if pageCount > 0 && visible.contains(where: { $0.index == pageCount - 1 && $0.trailing <= 1.001 }) {
        return pageCount - 1
    }
    func distance(_ p: VisiblePageEdge) -> Double {
        if 0.5 < p.leading {
            return p.leading - 0.5
        }
        if 0.5 > p.trailing {
            return 0.5 - p.trailing
        }
        return 0
    }
    var best = first
    var bestDist = distance(first)
    for item in visible.dropFirst() {
        let dist = distance(item)
        if dist < bestDist {
            best = item
            bestDist = dist
        }
    }
    return best.index
}

/// Serializes one chapter's reported positions independently of view lifetime.
/// First write runs immediately; subsequent writes debounce by `debounceNanoseconds` (default 300ms).
public actor ReadingProgressWriter {
    public typealias SaveHandler = @Sendable (ReadingPosition) async throws -> Void
    public typealias ErrorHandler = @Sendable (Error) -> Void

    private let save: SaveHandler
    private let onError: ErrorHandler?
    private let debounceNanoseconds: UInt64
    private var failed = false
    private var lastPosition: ReadingPosition?
    private var pendingPosition: ReadingPosition?
    private var debounceTask: Task<Void, Never>?
    private var activeSaveTask: Task<Void, Never>?

    public init(
        debounceNanoseconds: UInt64 = 300_000_000,
        save: @escaping SaveHandler,
        onError: ErrorHandler? = nil
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.save = save
        self.onError = onError
    }

    public func report(_ position: ReadingPosition) {
        if let previous = lastPosition,
            previous.pageIndex == position.pageIndex,
            abs(previous.pageOffset - position.pageOffset) < 0.0001,
            previous.completed == position.completed
        {
            return
        }
        let isFirstReport = lastPosition == nil
        lastPosition = position
        pendingPosition = position
        debounceTask?.cancel()
        debounceTask = nil

        if isFirstReport {
            enqueueFlush()
        } else {
            let delay = debounceNanoseconds
            debounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                await self?.flush()
            }
        }
    }

    /// Drains the latest pending position and awaits any in-flight save.
    public func flush() async {
        debounceTask?.cancel()
        debounceTask = nil
        enqueueFlush()
        while let currentTask = activeSaveTask {
            await currentTask.value
            if currentTask == activeSaveTask {
                break
            }
        }
    }

    private func enqueueFlush() {
        guard let position = pendingPosition else { return }
        pendingPosition = nil
        let previousTask = activeSaveTask
        let saveHandler = save
        let errorHandler = onError

        let task = Task { [weak self] in
            if let previousTask {
                await previousTask.value
            }
            do {
                try await saveHandler(position)
                await self?.markSaveSucceeded()
            } catch {
                await self?.markSaveFailed(position: position, error: error, handler: errorHandler)
            }
        }
        activeSaveTask = task
    }

    private func markSaveSucceeded() {
        failed = false
    }

    private func markSaveFailed(position: ReadingPosition, error: Error, handler: ErrorHandler?) {
        if lastPosition == position, pendingPosition == nil {
            pendingPosition = position
        }
        if !failed {
            failed = true
            handler?(error)
        }
    }
}

public enum SearchFilterScope: String, CaseIterable, Sendable, Codable, Hashable {
    case both
    case title
    case tags

    public var label: String {
        switch self {
        case .both: return "标题和标签"
        case .title: return "标题"
        case .tags: return "标签（含作者）"
        }
    }
}

public enum SearchFilterMatch: String, CaseIterable, Sendable, Codable, Hashable {
    case contains
    case exact

    public var label: String {
        switch self {
        case .contains: return "包含"
        case .exact: return "完全相同"
        }
    }
}

public struct SearchFilterRule: Sendable, Codable, Equatable, Hashable {
    public let keyword: String
    public let scope: SearchFilterScope
    public let match: SearchFilterMatch

    public init(
        keyword: String,
        scope: SearchFilterScope = .both,
        match: SearchFilterMatch = .contains
    ) throws {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LibraryValidationError("Search filter keyword must not be empty")
        }
        self.keyword = trimmed
        self.scope = scope
        self.match = match
    }

    public func matches(_ comic: ComicSummary, display: SourceDisplay? = nil) -> Bool {
        let needle = keyword.lowercased()
        func matchesText(_ text: String) -> Bool {
            switch match {
            case .contains:
                return text.lowercased().contains(needle)
            case .exact:
                return text.lowercased() == needle
            }
        }

        var contentIds: Set<String> = []
        if let display {
            contentIds.formUnion(display.list.tags)
            for (key, field) in display.fields where field.role == "author" {
                contentIds.insert(key)
            }
        }
        var contentText: [String] = []
        for id in contentIds {
            guard let field = comic.fields[id], field.state == "value" else { continue }
            for item in field.items {
                if let text = item.text {
                    contentText.append(text)
                }
            }
        }
        let titleMatched = scope != .tags && matchesText(comic.title)
        let tagsMatched = scope != .title && contentText.contains(where: matchesText)
        return titleMatched || tagsMatched
    }

    public func toJSON() -> [String: JSONValue] {
        [
            "keyword": .string(keyword),
            "scope": .string(scope.rawValue),
            "match": .string(match.rawValue),
        ]
    }

    public static func fromJSON(_ value: JSONValue?) -> SearchFilterRule? {
        guard let map = value?.objectValue,
            let rawKeyword = map["keyword"]?.stringValue,
            let rawScope = map["scope"]?.stringValue,
            let scope = SearchFilterScope(rawValue: rawScope),
            let rawMatch = map["match"]?.stringValue,
            let match = SearchFilterMatch(rawValue: rawMatch)
        else {
            return nil
        }
        return try? SearchFilterRule(keyword: rawKeyword, scope: scope, match: match)
    }
}

/// A dictionary match and the input span it replaces.
public struct TagSuggestion: Sendable, Codable, Equatable, Hashable {
    public let namespace: String
    public let name: String
    public let translation: String
    public let start: Int
    public let end: Int
    public let excluded: Bool

    public init(
        namespace: String,
        name: String,
        translation: String,
        start: Int,
        end: Int,
        excluded: Bool
    ) {
        self.namespace = namespace
        self.name = name
        self.translation = translation
        self.start = start
        self.end = end
        self.excluded = excluded
    }
}

public enum HomeCard: String, CaseIterable, Sendable, Codable, Hashable {
    case history
    case readLater
    case localComics
    case imageFavorites
    case following

    public var label: String {
        switch self {
        case .history: return "历史"
        case .readLater: return "稍后再看"
        case .localComics: return "本地"
        case .imageFavorites: return "图片收藏"
        case .following: return "追更"
        }
    }
}

public enum FavoriteOpenDecision: Sendable, Equatable, Hashable {
    case menu(actions: [FavoriteOpenAction], offlineEnabled: Bool)
    case openDetails
    case openReader(isOffline: Bool, resumePolicy: ReadingResumePolicy)
}

public enum FavoriteOpenAction: String, CaseIterable, Sendable, Codable, Hashable {
    case menu
    case details
    case read
    case offline

    public var label: String {
        switch self {
        case .menu: return "显示菜单"
        case .details: return "查看详情"
        case .read: return "阅读"
        case .offline: return "离线阅读"
        }
    }

    /// Resolves how tapping a favorite comic should open, matching `oho` (`FavoriteNavigation`).
    public func resolveOpenDecision(
        isLocal: Bool,
        hasDownloads: Bool,
        showActions: Bool = false
    ) -> FavoriteOpenDecision {
        let effectiveAction: FavoriteOpenAction =
            isLocal
            ? .offline
            : showActions
            ? .menu
            : self

        if showActions
            || effectiveAction == .menu
            || (effectiveAction == .offline && !isLocal && !hasDownloads)
        {
            var actions: [FavoriteOpenAction] = []
            if !isLocal {
                actions.append(.details)
            }
            actions.append(.read)
            if !isLocal {
                actions.append(.offline)
            }
            return .menu(actions: actions, offlineEnabled: hasDownloads)
        }

        return effectiveAction.directOpenDecision(isLocal: isLocal)
    }

    /// Maps an explicitly chosen action (e.g. from the action menu) to a navigation decision.
    public func directOpenDecision(isLocal: Bool) -> FavoriteOpenDecision {
        switch self {
        case .details:
            return .openDetails
        case .read:
            return .openReader(
                isOffline: false,
                resumePolicy: isLocal ? .firstAvailableChapter : .requireSavedChapter
            )
        case .offline:
            return .openReader(
                isOffline: !isLocal,
                resumePolicy: .firstAvailableChapter
            )
        case .menu:
            return .openDetails
        }
    }
}

public enum ThemeAppearance: String, CaseIterable, Sendable, Codable, Hashable {
    case light
    case dark
    case system
}

public enum ThemePalette: String, CaseIterable, Sendable, Codable, Hashable {
    case dynamicColors
    case pink
    case red
    case orange
    case amber
    case yellow
    case lime
    case lightGreen
    case green
    case teal
    case cyan
    case lightBlue
    case blue
    case indigo
    case purple
    case deepPurple
    case blueGrey
    case brown
    case grey

    public var label: String {
        switch self {
        case .dynamicColors: return "系统动态"
        case .pink: return "淡粉色"
        case .red: return "红色"
        case .orange: return "橙色"
        case .amber: return "琥珀色"
        case .yellow: return "黄色"
        case .lime: return "酸橙色"
        case .lightGreen: return "浅绿色"
        case .green: return "绿色"
        case .teal: return "青色"
        case .cyan: return "蓝绿色"
        case .lightBlue: return "浅蓝色"
        case .blue: return "蓝色"
        case .indigo: return "靛蓝色"
        case .purple: return "紫色"
        case .deepPurple: return "深紫色"
        case .blueGrey: return "蓝灰色"
        case .brown: return "棕色"
        case .grey: return "灰色"
        }
    }

    public var seed: UInt32? {
        switch self {
        case .dynamicColors: return nil
        case .pink: return 0xFFF4_B8C8
        case .red: return 0xFFF4_4336
        case .orange: return 0xFFFF_9800
        case .amber: return 0xFFFF_C107
        case .yellow: return 0xFFFF_EB3B
        case .lime: return 0xFFCD_DC39
        case .lightGreen: return 0xFF8B_C34A
        case .green: return 0xFF4C_AF50
        case .teal: return 0xFF00_9688
        case .cyan: return 0xFF00_BCD4
        case .lightBlue: return 0xFF03_A9F4
        case .blue: return 0xFF21_96F3
        case .indigo: return 0xFF3F_51B5
        case .purple: return 0xFF9C_27B0
        case .deepPurple: return 0xFF67_3AB7
        case .blueGrey: return 0xFF60_7D8B
        case .brown: return 0xFF79_5548
        case .grey: return 0xFF9E_9E9E
        }
    }

    /// Adaptive light-mode accent derived from Flutter's Material 3 `ColorScheme.fromSeed` Tone 40,
    /// guaranteeing >= 4.5:1 contrast against white backgrounds and white button labels.
    public var lightAccentHex: UInt32? {
        switch self {
        case .dynamicColors: return nil
        case .pink: return 0xFF8E_495B
        case .red: return 0xFFB7_241D
        case .orange: return 0xFF8B_5000
        case .amber: return 0xFF7A_5900
        case .yellow: return 0xFF6B_5F00
        case .lime: return 0xFF5A_6400
        case .lightGreen: return 0xFF42_6915
        case .green: return 0xFF2B_6B2E
        case .teal: return 0xFF00_6A60
        case .cyan: return 0xFF00_6874
        case .lightBlue: return 0xFF00_6495
        case .blue: return 0xFF19_60A5
        case .indigo: return 0xFF43_55B9
        case .purple: return 0xFF8E_24AA
        case .deepPurple: return 0xFF62_42B0
        case .blueGrey: return 0xFF45_6170
        case .brown: return 0xFF74_5143
        case .grey: return 0xFF5E_5E5E
        }
    }

    /// Adaptive dark-mode accent calibrated as a comfortable mid-tone (not glaring pastel),
    /// readable both on dark surfaces and behind white filled-button labels.
    public var darkAccentHex: UInt32? {
        switch self {
        case .dynamicColors: return nil
        case .pink: return 0xFFBA_5F77
        case .red: return 0xFFD9_4B43
        case .orange: return 0xFFBA_6C00
        case .amber: return 0xFFA3_7700
        case .yellow: return 0xFF8B_7C00
        case .lime: return 0xFF76_8400
        case .lightGreen: return 0xFF5A_8921
        case .green: return 0xFF41_8E45
        case .teal: return 0xFF19_8E82
        case .cyan: return 0xFF13_8998
        case .lightBlue: return 0xFF1D_85BF
        case .blue: return 0xFF3C_7FC6
        case .indigo: return 0xFF63_74D6
        case .purple: return 0xFFB5_51CE
        case .deepPurple: return 0xFF86_68D3
        case .blueGrey: return 0xFF62_8192
        case .brown: return 0xFF9B_7262
        case .grey: return 0xFF7C_7C7C
        }
    }
}

public struct DownloadEnqueueResult: Sendable, Equatable, Hashable {
    public let added: Int
    public let alreadyQueued: Int
    public let alreadyDownloaded: Int

    public init(added: Int, alreadyQueued: Int, alreadyDownloaded: Int) {
        self.added = added
        self.alreadyQueued = alreadyQueued
        self.alreadyDownloaded = alreadyDownloaded
    }
}

public struct ChapterDownloadInfo: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let comic: ComicSummary
    public let chapter: ChapterInfo
    public let pageCount: Int

    public init(id: String, comic: ComicSummary, chapter: ChapterInfo, pageCount: Int) {
        self.id = id
        self.comic = comic
        self.chapter = chapter
        self.pageCount = pageCount
    }

    public var key: String {
        let array: [JSONValue] = [.string(comic.sourceId), .string(comic.id), .string(chapter.id)]
        return (try? JSONValue.array(array).encodeString()) ?? ""
    }

    public var metadata: String {
        var map: [String: JSONValue] = [
            "source": .string(comic.sourceId),
            "summary": .object(comic.toJSON()),
            "chapter": .string(chapter.id),
            "chapterTitle": .string(chapter.title),
            "order": .double(chapter.order),
        ]
        if let group = chapter.group {
            map["group"] = .string(group)
        }
        if let groupId = chapter.groupId {
            map["groupId"] = .string(groupId)
        }
        return (try? JSONValue.object(map).encodeString()) ?? "{}"
    }

    public static func decode(id: String, metadata: String, count: Int) throws -> ChapterDownloadInfo {
        guard SourceConstraints.matchesRegex(id, pattern: #"^[a-f0-9]{32}$"#) else {
            throw LibraryValidationError("无效的下载文件标识")
        }
        let parsed = try JSONValue.parse(string: metadata)
        let data = try SourceConstraints.sourceObject(parsed, label: "metadata")
        guard let source = data["source"]?.stringValue,
            let summaryMap = data["summary"]?.objectValue,
            let chapterId = data["chapter"]?.stringValue,
            let chapterTitle = data["chapterTitle"]?.stringValue,
            let order = data["order"]?.doubleValue
        else {
            throw LibraryValidationError("无效的下载元数据")
        }
        return ChapterDownloadInfo(
            id: id,
            comic: try ComicSummary.fromJSON(sourceId: source, summaryMap),
            chapter: ChapterInfo(
                id: chapterId,
                title: chapterTitle,
                order: order,
                group: data["group"]?.stringValue,
                groupId: data["groupId"]?.stringValue
            ),
            pageCount: count
        )
    }
}

public enum DownloadState: String, Sendable, Codable, Hashable {
    case queued
    case downloading
    case paused
    case failed
    case completed
}

public struct DownloadTask: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var content: ChapterDownloadInfo
    public var state: DownloadState
    public var error: String?
    public var completed: Int

    public var id: String { content.id }

    public init(content: ChapterDownloadInfo, state: DownloadState, error: String? = nil, completed: Int = 0) {
        self.content = content
        self.state = state
        self.error = error
        self.completed = completed
    }

    public mutating func update(
        content: ChapterDownloadInfo? = nil,
        state: DownloadState? = nil,
        completed: Int? = nil,
        error: String? = nil,
        clearError: Bool = false
    ) {
        if let content { self.content = content }
        if let state { self.state = state }
        if let completed { self.completed = completed }
        if error != nil || clearError { self.error = error }
    }
}

public struct DownloadProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let unknownTotal: Bool
    public let downloading: Bool
    public let failed: Bool
    public let paused: Bool
    public let runnable: Bool

    public init(_ tasks: [DownloadTask]) {
        var completed = 0
        var total = 0
        var unknownTotal = false
        var downloading = false
        var failed = false
        var paused = false
        var runnable = false
        for task in tasks {
            completed += task.completed
            total += task.content.pageCount
            unknownTotal = unknownTotal || task.content.pageCount == 0
            downloading = downloading || task.state == .downloading
            failed = failed || task.state == .failed
            paused = paused || task.state == .paused
            runnable = runnable || task.state == .queued || task.state == .downloading
        }
        self.completed = completed
        self.total = total
        self.unknownTotal = unknownTotal
        self.downloading = downloading
        self.failed = failed
        self.paused = paused
        self.runnable = runnable
    }

    public var value: Double? {
        guard total > 0 && !unknownTotal else { return nil }
        return min(max(Double(completed) / Double(total), 0.0), 1.0)
    }
}

public enum LogLevel: Int, CaseIterable, Sendable, Codable, Hashable, Comparable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warning: return "WARN"
        case .error: return "ERROR"
        }
    }
}

public struct LogEntry: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let time: Date
    public let level: LogLevel
    public let tag: String
    public let message: String
    public let sourceId: String?
    public let fields: [String: JSONValue]
    public let error: String?
    public let stack: String?

    public init(
        id: String,
        time: Date,
        level: LogLevel,
        tag: String,
        message: String,
        sourceId: String? = nil,
        fields: [String: JSONValue] = [:],
        error: String? = nil,
        stack: String? = nil
    ) {
        self.id = id
        self.time = time
        self.level = level
        self.tag = tag
        self.message = message
        self.sourceId = sourceId
        self.fields = fields
        self.error = error
        self.stack = stack
    }

    public var isProblem: Bool {
        level >= .warning
    }

    public var hasDetails: Bool {
        !fields.isEmpty || error != nil || stack != nil
    }

    public var levelLabel: String {
        level.label
    }

    public var scopeLabel: String {
        sourceId.map { "\(tag):\($0)" } ?? tag
    }

    public var header: String {
        "\(Self.formatTime(time)) [\(levelLabel)] [\(scopeLabel)] \(message)"
    }

    public var detailsText: String {
        var lines: [String] = []
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(key): \(Self.formatFieldValue(value))")
        }
        if let error {
            lines.append("  error: \(Self.indentMultiline(error))")
        }
        if let stack, !stack.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = stack.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            var block = "  stack:"
            for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
                block += "\n    \(line)"
            }
            lines.append(block)
        }
        return lines.joined(separator: "\n")
    }

    public var text: String {
        hasDetails ? "\(header)\n\(detailsText)" : header
    }

    private static func formatTime(_ date: Date) -> String {
        let calendar = Calendar.current
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .nanosecond],
            from: date
        )
        let ms = (components.nanosecond ?? 0) / 1_000_000
        return String(
            format: "%04d-%02d-%02d %02d:%02d:%02d.%03d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0,
            components.hour ?? 0,
            components.minute ?? 0,
            components.second ?? 0,
            ms
        )
    }

    private static func formatFieldValue(_ value: JSONValue) -> String {
        switch value {
        case .string(let text):
            return indentMultiline(text)
        case .object(let map) where map.count > 1:
            if let formatted = try? value.encodeString(prettyPrinted: true) {
                return indentMultiline(formatted)
            }
            return (try? value.encodeString()) ?? "{}"
        case .array, .object:
            return (try? value.encodeString()) ?? ""
        case .null:
            return "null"
        case .bool(let flag):
            return flag ? "true" : "false"
        case .int(let num):
            return String(num)
        case .double(let num):
            return String(num)
        }
    }

    private static func indentMultiline(_ text: String) -> String {
        guard text.contains("\n") else { return text }
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = parts.first else { return text }
        let rest = parts.dropFirst().map { "    \($0)" }
        return ([String(first)] + rest).joined(separator: "\n")
    }
}

public struct DiagnosticsHistory: Sendable, Equatable {
    public let entries: [LogEntry]
    public let storageAvailable: Bool

    public init(_ entries: [LogEntry], storageAvailable: Bool) {
        self.entries = entries
        self.storageAvailable = storageAvailable
    }
}

public struct LogFilter: Sendable, Equatable {
    public static let defaultLevels: Set<LogLevel> = Set(LogLevel.allCases)

    public let levels: Set<LogLevel>
    public let tags: Set<String>
    public let sources: Set<String>
    public let query: String

    public init(
        levels: Set<LogLevel> = LogFilter.defaultLevels,
        tags: Set<String> = [],
        sources: Set<String> = [],
        query: String = ""
    ) {
        self.levels = levels
        self.tags = tags
        self.sources = sources
        self.query = query
    }

    public func matches(_ entry: LogEntry) -> Bool {
        if !levels.isEmpty && !levels.contains(entry.level) { return false }
        if !tags.isEmpty && !tags.contains(entry.tag) { return false }
        if !sources.isEmpty && !sources.contains(entry.sourceId ?? "") { return false }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty && !entry.text.lowercased().contains(needle) { return false }
        return true
    }
}
