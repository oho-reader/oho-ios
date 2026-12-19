import Foundation

/// A gallery is exposed as one readable chapter throughout the host.
public let galleryChapterId = "__gallery__"

public struct ChapterInfo: Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let order: Double
    public let group: String?
    public let groupId: String?

    public init(
        id: String,
        title: String,
        order: Double,
        group: String? = nil,
        groupId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.order = order
        self.group = group
        self.groupId = groupId
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ChapterInfo {
        let id = try SourceConstraints.sourceString(data["id"], label: "chapter.id")
        let title = try SourceConstraints.sourceString(data["title"], label: "chapter.title")
        guard let order = data["order"]?.doubleValue else {
            throw SourceException(code: "invalidData", message: "chapter.order must be a number")
        }
        let groupObj = data["group"]?.objectValue
        let group = groupObj?["title"]?.stringValue
        let groupId = groupObj?["id"]?.stringValue
        return ChapterInfo(id: id, title: title, order: order, group: group, groupId: groupId)
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(title),
            "order": .double(order),
        ]
        if let groupId {
            result["group"] = .object([
                "id": .string(groupId),
                "title": .string(group ?? ""),
            ])
        }
        return result
    }
}

/// One chapter in logical reading order, independent of its storage or source.
public protocol ChapterContent: Sendable {
    var title: String { get }
    var pageCount: Int { get }
    func readPage(_ index: Int) async throws -> Data
}

public struct ChapterDirectoryPage: Sendable, Equatable {
    public let items: [ChapterInfo]
    public let nextCursor: String?

    public init(items: [ChapterInfo], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

public struct ChapterGroupInfo: Sendable, Equatable, Hashable {
    public let id: String?
    public let title: String

    public init(id: String?, title: String) {
        self.id = id
        self.title = title
    }
}

public struct ChapterPosition: Sendable, Equatable, Hashable {
    public let number: Int
    public let hasMultipleChapters: Bool

    public init(number: Int, hasMultipleChapters: Bool) {
        self.number = number
        self.hasMultipleChapters = hasMultipleChapters
    }
}

/// A transient, ascending directory. Concurrent consumers share each in-flight page request.
/// Invalid cursor/order/identity data fails without corrupting already loaded pages.
public actor ChapterDirectory {
    public typealias PageFetcher = @Sendable (_ cursor: String?) async throws -> ChapterDirectoryPage

    private let fetch: PageFetcher
    private var pendingTask: Task<Void, Error>?
    private var storedItems: [ChapterInfo] = []
    private var seenCursors: Set<String> = []
    private var currentCursor: String?
    private var isComplete = false

    public init(fetch: @escaping PageFetcher) {
        self.fetch = fetch
    }

    public init(items: [ChapterInfo]) throws {
        self.fetch = { _ in
            throw SourceException(code: "invalidState", message: "Directory is complete")
        }
        try Self.validateAppend(
            existing: [],
            page: ChapterDirectoryPage(items: items, nextCursor: nil),
            currentCursor: nil,
            seenCursors: []
        )
        self.storedItems = items
        self.currentCursor = nil
        self.isComplete = true
    }

    public var items: [ChapterInfo] {
        storedItems
    }

    public var complete: Bool {
        isComplete
    }

    public var groups: [ChapterGroupInfo] {
        var seen: [String?: Int] = [:]
        var result: [ChapterGroupInfo] = []
        for chapter in storedItems {
            let title = chapter.group ?? "默认"
            if let existingIndex = seen[chapter.groupId] {
                result[existingIndex] = ChapterGroupInfo(id: chapter.groupId, title: title)
            } else {
                seen[chapter.groupId] = result.count
                result.append(ChapterGroupInfo(id: chapter.groupId, title: title))
            }
        }
        return result
    }

    public var hasGroups: Bool {
        storedItems.contains { $0.groupId != nil }
    }

    public func groupItems(id: String?) -> [ChapterInfo] {
        storedItems.filter { $0.groupId == id }
    }

    public func loadNext() async throws {
        if isComplete { return }
        if let pendingTask {
            try await pendingTask.value
            return
        }
        let cursor = currentCursor
        let task = Task { [fetch] in
            let page = try await fetch(cursor)
            try self.append(page)
        }
        pendingTask = task
        defer { pendingTask = nil }
        try await task.value
    }

    public func loadAll() async throws {
        while !isComplete {
            try await loadNext()
        }
    }

    public func first() async throws -> String {
        if storedItems.isEmpty && !isComplete {
            try await loadNext()
        }
        guard let first = storedItems.first else {
            throw SourceException(code: "notFound", message: "暂无章节")
        }
        return first.id
    }

    public func requireChapter(id: String) async throws {
        _ = try await findIndex(id: id)
    }

    /// Loads only enough of the ascending directory to locate the chapter and
    /// distinguish a single chapter from a multi-chapter comic.
    public func chapterPosition(id: String) async throws -> ChapterPosition {
        let index = try await findIndex(id: id)
        while storedItems.count < 2 && !isComplete {
            try await loadNext()
        }
        return ChapterPosition(number: index + 1, hasMultipleChapters: storedItems.count > 1)
    }

    public func adjacent(id: String, direction: Int) async throws -> String? {
        let index = try await findIndex(id: id)
        let target = index + direction
        if target < 0 { return nil }
        while target >= storedItems.count && !isComplete {
            try await loadNext()
        }
        return target < storedItems.count ? storedItems[target].id : nil
    }

    private func findIndex(id: String) async throws -> Int {
        while true {
            if let index = storedItems.firstIndex(where: { $0.id == id }) {
                return index
            }
            if isComplete {
                throw SourceException(code: "notFound", message: "历史章节已失效，请重新选择章节")
            }
            try await loadNext()
        }
    }

    private func append(_ page: ChapterDirectoryPage) throws {
        try Self.validateAppend(
            existing: storedItems,
            page: page,
            currentCursor: currentCursor,
            seenCursors: seenCursors
        )
        if let currentCursor {
            seenCursors.insert(currentCursor)
        }
        storedItems.append(contentsOf: page.items)
        currentCursor = page.nextCursor
        isComplete = page.nextCursor == nil
    }

    private static func validateAppend(
        existing: [ChapterInfo],
        page: ChapterDirectoryPage,
        currentCursor: String?,
        seenCursors: Set<String>
    ) throws {
        var ids = Set(existing.map(\.id))
        var lastOrder = existing.last?.order
        for chapter in page.items {
            if !ids.insert(chapter.id).inserted ||
                !chapter.order.isFinite ||
                (lastOrder.map { chapter.order < $0 } ?? false)
            {
                throw SourceException(code: "invalidData", message: "章节必须按 order 升序且 ID 唯一")
            }
            lastOrder = chapter.order
        }
        if let next = page.nextCursor {
            if next == currentCursor || seenCursors.contains(next) || page.items.isEmpty {
                throw SourceException(code: "invalidData", message: "章节分页游标未前进")
            }
        }
    }
}
