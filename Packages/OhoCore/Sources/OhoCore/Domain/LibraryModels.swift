import Foundation

public struct FavoriteItem: Sendable, Codable, Equatable, Hashable {
    public let identity: ComicIdentity
    public let title: String
    public let summary: ComicSummary?

    public init(identity: ComicIdentity, title: String, summary: ComicSummary? = nil) {
        self.identity = identity
        self.title = title
        self.summary = summary
    }
}

public struct FavoriteList: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

public struct FavoriteMembership: Sendable, Codable, Equatable, Hashable {
    public let listId: Int
    public let source: String
    public let comicId: String
    public let addedAt: Int64

    public init(listId: Int, source: String, comicId: String, addedAt: Int64) {
        self.listId = listId
        self.source = source
        self.comicId = comicId
        self.addedAt = addedAt
    }

    public var identity: ComicIdentity {
        ComicIdentity(source, comicId)
    }
}

public struct FavoriteComic: Sendable, Codable, Equatable, Hashable {
    public let source: String
    public let comicId: String
    public let title: String
    public let addedAt: Int64

    public init(source: String, comicId: String, title: String, addedAt: Int64) {
        self.source = source
        self.comicId = comicId
        self.title = title
        self.addedAt = addedAt
    }

    public var identity: ComicIdentity {
        ComicIdentity(source, comicId)
    }
}

public struct FavoritesSnapshot: Sendable, Equatable {
    public let lists: [FavoriteList]
    public let comics: [FavoriteComic]
    public let memberships: [FavoriteMembership]
    public let lastVisitedListId: Int?
    public let summaries: [String: ComicSummary]
    public let customOrders: [Int: [String]]

    public init(
        lists: [FavoriteList] = [],
        comics: [FavoriteComic] = [],
        memberships: [FavoriteMembership] = [],
        lastVisitedListId: Int? = nil,
        summaries: [String: ComicSummary] = [:],
        customOrders: [Int: [String]] = [:]
    ) {
        self.lists = lists
        self.comics = comics
        self.memberships = memberships
        self.lastVisitedListId = lastVisitedListId
        self.summaries = summaries
        self.customOrders = customOrders
    }

    public func summary(for comic: FavoriteComic) -> ComicSummary {
        summaries[comic.identity.key]
            ?? ComicSummary(
                sourceId: comic.source,
                id: comic.comicId,
                title: comic.title
            )
    }

    public func contains(_ comic: ComicIdentity) -> Bool {
        let targetKey = comic.key
        return comics.contains { $0.identity.key == targetKey }
    }

    public func inList(_ listId: Int?) -> [FavoriteComic] {
        guard let listId else { return comics }
        var order: [String: Int64] = [:]
        for member in memberships where member.listId == listId {
            order[member.identity.key] = member.addedAt
        }
        return
            comics
            .filter { order[$0.identity.key] != nil }
            .sorted { (order[$0.identity.key] ?? 0) > (order[$1.identity.key] ?? 0) }
    }

    public func customOrdered(inList listId: Int) -> [FavoriteComic] {
        let base = inList(listId)
        guard let order = customOrders[listId], !order.isEmpty else {
            return base
        }
        let ranks = Dictionary(
            order.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let membershipTime = Dictionary(
            memberships.filter { $0.listId == listId }.map { ($0.identity.key, $0.addedAt) },
            uniquingKeysWith: { _, latest in latest }
        )
        return base.sorted { lhs, rhs in
            let leftKey = lhs.identity.key
            let rightKey = rhs.identity.key
            let leftRank = ranks[leftKey] ?? Int.max
            let rightRank = ranks[rightKey] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            return (membershipTime[leftKey] ?? lhs.addedAt) > (membershipTime[rightKey] ?? rhs.addedAt)
        }
    }
}

public enum FavoriteReadState: String, CaseIterable, Sendable, Codable, Hashable {
    case completed
    case unfinished
    case unread

    public var label: String {
        switch self {
        case .completed: return "读完"
        case .unfinished: return "未读完"
        case .unread: return "没读"
        }
    }
}

public enum FavoriteSort: String, CaseIterable, Sendable, Codable, Hashable {
    case custom
    case titleAscending
    case titleDescending
    case newest
    case oldest
    case author

    public var label: String {
        switch self {
        case .custom: return "自定义"
        case .titleAscending: return "名称升序"
        case .titleDescending: return "名称降序"
        case .newest: return "最新优先"
        case .oldest: return "最早优先"
        case .author: return "作者"
        }
    }
}

public struct FavoriteViewSettings: Sendable, Codable, Equatable, Hashable {
    public let states: Set<FavoriteReadState>
    public let sort: FavoriteSort

    public init(
        states: Set<FavoriteReadState> = Set(FavoriteReadState.allCases),
        sort: FavoriteSort = .custom
    ) {
        self.states = states
        self.sort = sort
    }

    public func includes(_ history: HistoryEntry?) -> Bool {
        let state: FavoriteReadState
        if let history {
            state = history.completed ? .completed : .unfinished
        } else {
            state = .unread
        }
        return states.contains(state)
    }

    public func with(
        states: Set<FavoriteReadState>? = nil,
        sort: FavoriteSort? = nil
    ) -> FavoriteViewSettings {
        FavoriteViewSettings(states: states ?? self.states, sort: sort ?? self.sort)
    }

    public func encodeString() -> String {
        let payload = JSONValue.object([
            "states": .array(states.map { .string($0.rawValue) }),
            "sort": .string(sort.rawValue),
        ])
        return (try? payload.encodeString()) ?? "{}"
    }

    public static func decode(_ value: String?) -> FavoriteViewSettings {
        guard let value,
            let parsed = try? JSONValue.parse(string: value),
            let map = parsed.objectValue
        else {
            return FavoriteViewSettings()
        }
        let states: Set<FavoriteReadState>
        if let rawStates = map["states"]?.arrayValue {
            states = Set(rawStates.compactMap { $0.stringValue }.compactMap { FavoriteReadState(rawValue: $0) })
        } else {
            states = Set(FavoriteReadState.allCases)
        }
        let sort = map["sort"]?.stringValue.flatMap { FavoriteSort(rawValue: $0) } ?? .custom
        return FavoriteViewSettings(states: states, sort: sort)
    }
}

/// nil is unknown, independently for membership and folder assignment.
public struct NetworkFavoriteState: Sendable, Codable, Equatable, Hashable {
    public let comicId: String
    public let isFavorited: Bool?
    public let folderIds: [String]?

    public init(comicId: String, isFavorited: Bool?, folderIds: [String]?) {
        self.comicId = comicId
        self.isFavorited = isFavorited
        self.folderIds = folderIds
    }
}

public struct NetworkFavoriteOptions: Sendable, Codable, Equatable, Hashable {
    public let hasFolders: Bool
    public let canCreate: Bool
    public let singleMembership: Bool

    public init(
        hasFolders: Bool = false,
        canCreate: Bool = false,
        singleMembership: Bool = false
    ) {
        self.hasFolders = hasFolders
        self.canCreate = canCreate
        self.singleMembership = singleMembership
    }
}

public struct NetworkFavoriteSourceData: Sendable, Equatable, Hashable {
    public let options: NetworkFavoriteOptions
    public let folders: [NetworkFavoriteFolder]

    public init(options: NetworkFavoriteOptions, folders: [NetworkFavoriteFolder]) {
        self.options = options
        self.folders = folders
    }
}

public struct NetworkFavoriteFolder: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let count: Int?
    public let capabilities: Set<String>

    public init(id: String, name: String, count: Int? = nil, capabilities: Set<String> = []) {
        self.id = id
        self.name = name
        self.count = count
        self.capabilities = capabilities
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> NetworkFavoriteFolder {
        let id = try SourceConstraints.sourceString(data["id"], label: "folder.id")
        let name = try SourceConstraints.sourceString(data["name"], label: "folder.name")
        let count = data["count"]?.intValue
        let caps = Set(data["capabilities"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        return NetworkFavoriteFolder(id: id, name: name, count: count, capabilities: caps)
    }
}

public struct NetworkFavoriteComic: Sendable, Codable, Equatable, Hashable {
    public let summary: ComicSummary
    public let favoriteId: String
    public let addedAt: Date?

    public init(summary: ComicSummary, favoriteId: String, addedAt: Date? = nil) {
        self.summary = summary
        self.favoriteId = favoriteId
        self.addedAt = addedAt
    }

    public static func fromJSON(source: String, _ data: [String: JSONValue]) throws -> NetworkFavoriteComic {
        let summary = try ComicSummary.fromJSON(sourceId: source, data)
        let favoriteId = data["favoriteId"]?.stringValue ?? summary.id
        var addedAt: Date?
        if let rawDate = data["addedAt"]?.stringValue {
            addedAt = SourceConstraints.parseISODate(rawDate)
        }
        return NetworkFavoriteComic(summary: summary, favoriteId: favoriteId, addedAt: addedAt)
    }

    public var key: String {
        let data = try? JSONEncoder().encode([summary.sourceId, favoriteId])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\(summary.sourceId)\",\"\(favoriteId)\"]"
    }

    public var item: FavoriteItem {
        FavoriteItem(identity: summary.identity, title: summary.title, summary: summary)
    }
}

public struct NetworkFavoritePage: Sendable, Equatable, Hashable {
    public let items: [NetworkFavoriteComic]
    public let totalPages: Int?
    public let nextCursor: String?
    public let prevCursor: String?
    public let position: String?
    public let seek: ComicSeekCapabilities?
    public let pagination: String

    public init(
        items: [NetworkFavoriteComic],
        totalPages: Int? = nil,
        nextCursor: String? = nil,
        prevCursor: String? = nil,
        position: String? = nil,
        seek: ComicSeekCapabilities? = nil,
        pagination: String = "page"
    ) {
        self.items = items
        self.totalPages = totalPages
        self.nextCursor = nextCursor
        self.prevCursor = prevCursor
        self.position = position
        self.seek = seek
        self.pagination = pagination
    }

    public var comicPage: ComicPage {
        ComicPage(
            items: items.map(\.summary),
            totalPages: totalPages,
            nextCursor: nextCursor,
            prevCursor: prevCursor,
            position: position,
            seek: seek,
            pagination: pagination
        )
    }
}

public struct LibraryValidationError: Error, Sendable, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// Chapter identities are source-local and remain known even after deletion.
public struct FollowingEntry: Sendable, Codable, Equatable, Hashable {
    public let comic: ComicSummary
    public let addedAt: Int64
    public let known: Set<String>
    public let opened: Set<String>
    public let unread: [ChapterInfo]

    public init(
        comic: ComicSummary,
        addedAt: Int64,
        known: Set<String>,
        opened: Set<String> = [],
        unread: [ChapterInfo] = []
    ) {
        self.comic = comic
        self.addedAt = addedAt
        self.known = known
        self.opened = opened
        self.unread = unread
    }

    public var hasUpdates: Bool {
        !unread.isEmpty
    }

    public func observe(summary: ComicSummary, chapters: [ChapterInfo]) -> FollowingEntry {
        let pending = Set(unread.map(\.id))
        let nextKnown = known.union(chapters.map(\.id))
        let nextUnread = chapters.filter { chapter in
            !opened.contains(chapter.id) && (!known.contains(chapter.id) || pending.contains(chapter.id))
        }
        return FollowingEntry(
            comic: summary,
            addedAt: addedAt,
            known: nextKnown,
            opened: opened,
            unread: nextUnread
        )
    }

    public func open(_ chapterId: String) -> FollowingEntry {
        FollowingEntry(
            comic: comic,
            addedAt: addedAt,
            known: known,
            opened: opened.union([chapterId]),
            unread: unread.filter { $0.id != chapterId }
        )
    }

    public func withComic(_ next: ComicSummary) -> FollowingEntry {
        FollowingEntry(comic: next, addedAt: addedAt, known: known, opened: opened, unread: unread)
    }

    public func toJSON() -> [String: JSONValue] {
        [
            "source": .string(comic.sourceId),
            "comic": .object(comic.toJSON()),
            "addedAt": .int(addedAt),
            "known": .array(known.sorted().map { .string($0) }),
            "opened": .array(opened.sorted().map { .string($0) }),
            "unread": .array(unread.map { .object($0.toJSON()) }),
        ]
    }

    public static func fromJSON(_ json: [String: JSONValue]) throws -> FollowingEntry {
        func readIds(_ key: String) throws -> Set<String> {
            guard let raw = json[key]?.arrayValue else {
                throw LibraryValidationError("Invalid following chapter identities")
            }
            let values = raw.compactMap(\.stringValue)
            if values.count != raw.count || values.count > 100_000 || Set(values).count != values.count
                || values.contains(where: { $0.isEmpty || $0.count > 4096 })
            {
                throw LibraryValidationError("Invalid following chapter identities")
            }
            return Set(values)
        }

        guard let source = json["source"]?.stringValue,
            let rawComic = json["comic"]?.objectValue,
            let addedAt = json["addedAt"]?.int64Value,
            let rawUnread = json["unread"]?.arrayValue
        else {
            throw LibraryValidationError("Invalid following entry")
        }
        let comic = try ComicSummary.fromJSON(sourceId: source, rawComic)
        let known = try readIds("known")
        let opened = try readIds("opened")
        if source.isEmpty || source.count > 1024 || comic.id.isEmpty || comic.id.count > 4096 || comic.title.isEmpty
            || addedAt < 0 || rawUnread.count > 100_000
        {
            throw LibraryValidationError("Invalid following entry")
        }
        let unread = try rawUnread.map { value -> ChapterInfo in
            try ChapterInfo.fromJSON(try SourceConstraints.sourceObject(value, label: "chapter"))
        }
        let pending = Set(unread.map(\.id))
        if pending.count != unread.count || !pending.isSubset(of: known)
            || pending.contains(where: { opened.contains($0) })
        {
            throw LibraryValidationError("Invalid following updates")
        }
        return FollowingEntry(comic: comic, addedAt: addedAt, known: known, opened: opened, unread: unread)
    }
}

public struct HistoryEntry: Sendable, Codable, Equatable, Hashable {
    public let identity: ComicIdentity
    public let chapterId: String
    public let chapterNumber: Int
    public let hasMultipleChapters: Bool
    public let title: String
    public let comicTitle: String?
    public let coverUrl: String?
    public let snapshot: ComicSummary?
    public let pageCount: Int
    public let position: ReadingPosition
    public let lastReadAt: Date

    public init(
        identity: ComicIdentity,
        chapterId: String,
        chapterNumber: Int,
        hasMultipleChapters: Bool,
        title: String,
        comicTitle: String? = nil,
        coverUrl: String? = nil,
        snapshot: ComicSummary? = nil,
        pageCount: Int,
        position: ReadingPosition,
        lastReadAt: Date
    ) {
        self.identity = identity
        self.chapterId = chapterId
        self.chapterNumber = chapterNumber
        self.hasMultipleChapters = hasMultipleChapters
        self.title = title
        self.comicTitle = comicTitle
        self.coverUrl = coverUrl
        self.snapshot = snapshot
        self.pageCount = pageCount
        self.position = position
        self.lastReadAt = lastReadAt
    }

    public var summary: ComicSummary {
        snapshot
            ?? ComicSummary(
                sourceId: identity.source,
                id: identity.id,
                title: comicTitle ?? title,
                coverUrl: coverUrl
            )
    }

    public var source: String { identity.source }
    public var pageIndex: Int { position.pageIndex }
    public var pageOffset: Double { position.pageOffset }
    public var completed: Bool { position.completed }

    public var progressLabel: String {
        "\(hasMultipleChapters ? "\(chapterNumber) · " : "")\(pageIndex + 1)/\(pageCount)"
    }
}

/// A page reference survives expiring source URLs and reader cache eviction.
public struct ImageFavorite: Sendable, Codable, Equatable, Hashable {
    public let comic: ComicSummary
    public let chapterId: String
    public let chapterTitle: String
    public let pageIndex: Int
    public let addedAt: Date

    public init(
        comic: ComicSummary,
        chapterId: String,
        chapterTitle: String,
        pageIndex: Int,
        addedAt: Date
    ) throws {
        if comic.sourceId.isEmpty || comic.sourceId == "local" || comic.sourceId.count > 1024 || comic.id.isEmpty
            || comic.id.count > 4096 || comic.title.isEmpty || chapterId.isEmpty || chapterId.count > 4096
            || chapterTitle.count > 4096 || pageIndex < 0 || pageIndex > 1_000_000 || addedAt.timeIntervalSince1970 < 0
        {
            throw LibraryValidationError("无效的图片收藏")
        }
        self.comic = comic
        self.chapterId = chapterId
        self.chapterTitle = chapterTitle
        self.pageIndex = pageIndex
        self.addedAt = addedAt
    }

    public var key: String {
        let array: [JSONValue] = [
            .string(comic.sourceId),
            .string(comic.id),
            .string(chapterId),
            .int(Int64(pageIndex)),
        ]
        return (try? JSONValue.array(array).encodeString()) ?? ""
    }

    public var caption: String {
        "\(chapterTitle) · 第 \(pageIndex + 1) 页"
    }

    public func toJSON() -> [String: JSONValue] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return [
            "comic": .object(comic.toJSON()),
            "source": .string(comic.sourceId),
            "chapterId": .string(chapterId),
            "chapterTitle": .string(chapterTitle),
            "pageIndex": .int(Int64(pageIndex)),
            "addedAt": .string(formatter.string(from: addedAt)),
        ]
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ImageFavorite {
        guard let source = data["source"]?.stringValue,
            let rawComic = data["comic"]?.objectValue,
            let chapter = data["chapterId"]?.stringValue,
            let title = data["chapterTitle"]?.stringValue,
            let page = data["pageIndex"]?.intValue,
            let rawDate = data["addedAt"]?.stringValue,
            let time = SourceConstraints.parseISODate(rawDate)
        else {
            throw LibraryValidationError("无效的图片收藏")
        }
        let comic = try ComicSummary.fromJSON(sourceId: source, rawComic)
        return try ImageFavorite(
            comic: comic,
            chapterId: chapter,
            chapterTitle: title,
            pageIndex: page,
            addedAt: time
        )
    }
}

public struct ImportedChapterInfo: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let pageCount: Int
    public let fileId: String?

    public init(id: String, title: String, pageCount: Int, fileId: String? = nil) {
        self.id = id
        self.title = title
        self.pageCount = pageCount
        self.fileId = fileId
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ImportedChapterInfo {
        let id = try SourceConstraints.sourceString(data["id"], label: "id")
        let title = try SourceConstraints.sourceString(data["title"], label: "title")
        guard let pageCount = data["pageCount"]?.intValue else {
            throw LibraryValidationError("pageCount must be an integer")
        }
        return ImportedChapterInfo(id: id, title: title, pageCount: pageCount, fileId: data["fileId"]?.stringValue)
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(title),
            "pageCount": .int(Int64(pageCount)),
        ]
        if let fileId {
            result["fileId"] = .string(fileId)
        }
        return result
    }
}

public struct ImportedComic: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let pageCount: Int
    public let importedAt: Date
    public let chapters: [ImportedChapterInfo]
    public let metadata: ComicMetadata

    public init(
        id: String,
        title: String,
        pageCount: Int,
        importedAt: Date,
        chapters: [ImportedChapterInfo],
        metadata: ComicMetadata = ComicMetadata()
    ) {
        self.id = id
        self.title = title
        self.pageCount = pageCount
        self.importedAt = importedAt
        self.chapters = chapters
        self.metadata = metadata
    }

    public var summary: ComicSummary {
        ComicSummary(
            sourceId: "local",
            id: id,
            title: title,
            fields: [
                "authors": Self.localField(metadata.authors),
                "tags": Self.localField(metadata.tags),
            ]
        )
    }

    private static func localField(_ values: [String]) -> ComicField {
        let items =
            values
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { ComicDisplayItem(text: $0) }
        return items.isEmpty ? ComicField(state: "empty") : ComicField(state: "value", items: items)
    }
}

public struct ReadLaterEntry: Sendable, Codable, Equatable, Hashable {
    public let identity: ComicIdentity
    public let title: String
    public let coverUrl: String?
    public let snapshot: ComicSummary?
    public let addedAt: Date

    public init(
        identity: ComicIdentity,
        title: String,
        coverUrl: String? = nil,
        snapshot: ComicSummary? = nil,
        addedAt: Date
    ) {
        self.identity = identity
        self.title = title
        self.coverUrl = coverUrl
        self.snapshot = snapshot
        self.addedAt = addedAt
    }

    public var summary: ComicSummary {
        snapshot ?? ComicSummary(sourceId: identity.source, id: identity.id, title: title, coverUrl: coverUrl)
    }
}
