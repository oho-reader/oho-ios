import Foundation

/// Stable comic identity, independent of any list or reading entry point.
public struct ComicIdentity: Sendable, Codable, Equatable, Hashable {
    public let source: String
    public let id: String

    public init(_ source: String, _ id: String) {
        self.source = source
        self.id = id
    }

    public static func local(_ id: String) -> ComicIdentity {
        ComicIdentity("local", id)
    }

    public var key: String {
        let data = try? JSONEncoder().encode([source, id])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\(source)\",\"\(id)\"]"
    }
}

public struct TagTranslationIdentity: Sendable, Codable, Equatable, Hashable {
    public let namespace: String
    public let name: String

    public init(namespace: String, name: String) {
        self.namespace = namespace
        self.name = name
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> TagTranslationIdentity {
        TagTranslationIdentity(
            namespace: try SourceConstraints.sourceString(data["namespace"], label: "namespace"),
            name: try SourceConstraints.sourceString(data["name"], label: "name")
        )
    }

    public func toJSON() -> [String: JSONValue] {
        [
            "namespace": .string(namespace),
            "name": .string(name),
        ]
    }
}

/// Translation DTO for the host-managed tag dictionary.
public struct ComicTag: Sendable, Codable, Equatable, Hashable {
    public let kind: String
    public let name: String
    public let group: String?
    public let translation: TagTranslationIdentity?

    public init(
        kind: String,
        name: String,
        group: String? = nil,
        translation: TagTranslationIdentity? = nil
    ) {
        self.kind = kind
        self.name = name
        self.group = group
        self.translation = translation
    }
}

public struct ComicRating: Sendable, Codable, Equatable, Hashable {
    public let value: Double
    public let max: Double
    public let count: Int?

    public init(value: Double, max: Double, count: Int? = nil) {
        self.value = value
        self.max = max
        self.count = count
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicRating {
        try SourceConstraints.validateComicRating(data)
        let value = data["value"]?.doubleValue ?? 0
        let max = data["max"]?.doubleValue ?? 0
        let count = data["count"]?.intValue
        return ComicRating(value: value, max: max, count: count)
    }

    public func toJSON() -> [String: JSONValue] {
        var map: [String: JSONValue] = [
            "value": .double(value),
            "max": .double(max),
        ]
        if let count {
            map["count"] = .int(Int64(count))
        }
        return map
    }
}

/// List metadata shared by imported comics and source-provided comics.
public struct ComicSummary: Sendable, Codable, Equatable, Hashable {
    public let sourceId: String
    public let id: String
    public let title: String
    public let coverUrl: String?
    public let commentCount: Int?
    public let readingMode: String
    public let fields: [String: ComicField]
    public let observed: Bool

    public init(
        sourceId: String,
        id: String,
        title: String,
        coverUrl: String? = nil,
        commentCount: Int? = nil,
        readingMode: String = "chapters",
        fields: [String: ComicField] = [:],
        observed: Bool = true
    ) {
        self.sourceId = sourceId
        self.id = id
        self.title = title
        self.coverUrl = coverUrl
        self.commentCount = commentCount
        self.readingMode = readingMode
        self.fields = fields
        self.observed = observed
    }

    public var identity: ComicIdentity {
        ComicIdentity(sourceId, id)
    }

    public static func fromJSON(sourceId: String, _ data: [String: JSONValue]) throws -> ComicSummary {
        try SourceConstraints.validateComicMetadata(data)
        let id = try SourceConstraints.sourceString(data["id"], label: "id")
        let title = try SourceConstraints.sourceString(data["title"], label: "title")
        var fields: [String: ComicField] = [:]
        if let rawFields = data["fields"], !rawFields.isNull {
            let fieldMap = try SourceConstraints.sourceObject(rawFields, label: "fields")
            for (key, value) in fieldMap {
                let obj = try SourceConstraints.sourceObject(value, label: "field")
                fields[key] = try ComicField.fromJSON(obj)
            }
        }
        let observed = data["observed"]?.boolValue ?? true
        let coverUrl = data["coverUrl"]?.stringValue
        let commentCount = data["commentCount"]?.intValue
        let readingMode = data["readingMode"]?.stringValue ?? "chapters"
        return ComicSummary(
            sourceId: sourceId,
            id: id,
            title: title,
            coverUrl: coverUrl,
            commentCount: commentCount,
            readingMode: readingMode,
            fields: fields,
            observed: observed
        )
    }

    public func toJSON() -> [String: JSONValue] {
        var fieldJSON: [String: JSONValue] = [:]
        for (key, field) in fields {
            fieldJSON[key] = .object(field.toJSON())
        }
        return [
            "id": .string(id),
            "title": .string(title),
            "fields": .object(fieldJSON),
            "observed": .bool(observed),
            "coverUrl": coverUrl.map { .string($0) } ?? .null,
            "commentCount": commentCount.map { .int(Int64($0)) } ?? .null,
            "readingMode": .string(readingMode),
        ]
    }
}

/// Confirmed result of a source-owned like operation.
public struct ComicLike: Sendable, Codable, Equatable, Hashable {
    public let isLiked: Bool
    public let likesCount: Int?

    public init(isLiked: Bool, likesCount: Int? = nil) {
        self.isLiked = isLiked
        self.likesCount = likesCount
    }
}

/// Detail responses merge omitted fields, while explicit null clears them.
public struct ComicDetails: Sendable, Codable, Equatable, Hashable {
    public let summary: ComicSummary
    public let detailSubtitle: String?
    public let description: String?
    public let status: String?
    public let likesCount: Int?
    public let isLiked: Bool
    public let canUnlike: Bool
    public let chapters: [ChapterInfo]

    public var readingMode: String { summary.readingMode }

    public init(
        _ summary: ComicSummary,
        detailSubtitle: String? = nil,
        description: String? = nil,
        status: String? = nil,
        likesCount: Int? = nil,
        isLiked: Bool = false,
        canUnlike: Bool = true,
        chapters: [ChapterInfo] = []
    ) {
        self.summary = summary
        self.detailSubtitle = detailSubtitle
        self.description = description
        self.status = status
        self.likesCount = likesCount
        self.isLiked = isLiked
        self.canUnlike = canUnlike
        self.chapters = chapters
    }

    public func withLike(_ like: ComicLike) -> ComicDetails {
        ComicDetails(
            summary,
            detailSubtitle: detailSubtitle,
            description: description,
            status: status,
            likesCount: like.likesCount,
            isLiked: like.isLiked,
            canUnlike: canUnlike,
            chapters: chapters
        )
    }

    public static func merge(
        previous: ComicSummary,
        data: [String: JSONValue],
        previousDetails: ComicDetails? = nil
    ) throws -> ComicDetails {
        guard data["id"]?.stringValue == previous.id else {
            throw SourceException(code: "invalidData", message: "漫画详情 ID 不匹配")
        }
        var merged = (previousDetails?.summary ?? previous).toJSON()
        for (key, value) in data {
            merged[key] = value
        }
        let summary = try ComicSummary.fromJSON(sourceId: previous.sourceId, merged)
        let detailSubtitle: String? =
            data.keys.contains("detailSubtitle")
            ? data["detailSubtitle"]?.stringValue
            : previousDetails?.detailSubtitle
        let description: String? =
            data.keys.contains("description")
            ? data["description"]?.stringValue
            : previousDetails?.description
        let status: String? =
            data.keys.contains("status")
            ? data["status"]?.stringValue
            : previousDetails?.status
        let likesCount = data["likesCount"]?.intValue
        let isLiked = data["isLiked"]?.boolValue ?? false
        let canUnlike = data["canUnlike"]?.boolValue ?? true
        var chapters: [ChapterInfo] = []
        if let rawChapters = data["chapters"]?.arrayValue {
            for item in rawChapters {
                let obj = try SourceConstraints.sourceObject(item, label: "chapter")
                chapters.append(try ChapterInfo.fromJSON(obj))
            }
        }
        return ComicDetails(
            summary,
            detailSubtitle: detailSubtitle,
            description: description,
            status: status,
            likesCount: likesCount,
            isLiked: isLiked,
            canUnlike: canUnlike,
            chapters: chapters
        )
    }
}

/// Plain text only; the host never renders source HTML or submits comments.
public struct ComicComment: Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let author: String
    public let content: String
    public let avatarUrl: String?
    public let timeText: String?
    public let replyCount: Int
    public let createdAt: Date?

    public init(
        id: String,
        author: String,
        content: String,
        avatarUrl: String? = nil,
        timeText: String? = nil,
        replyCount: Int = 0,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.author = author
        self.content = content
        self.avatarUrl = avatarUrl
        self.timeText = timeText
        self.replyCount = replyCount
        self.createdAt = createdAt
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicComment {
        let id = try SourceConstraints.sourceString(data["id"], label: "comment.id")
        let author = try SourceConstraints.sourceString(data["author"], label: "comment.author")
        let content = data["content"]?.stringValue ?? ""
        let avatarUrl = data["avatarUrl"]?.stringValue
        let timeText = data["timeText"]?.stringValue
        let replyCount = data["replyCount"]?.intValue ?? 0
        var createdAt: Date?
        if let rawDate = data["createdAt"]?.stringValue {
            guard let parsed = SourceConstraints.parseISODate(rawDate) else {
                throw SourceException(code: "invalidData", message: "Invalid comment createdAt date")
            }
            createdAt = parsed
        }
        return ComicComment(
            id: id,
            author: author,
            content: content,
            avatarUrl: avatarUrl,
            timeText: timeText,
            replyCount: replyCount,
            createdAt: createdAt
        )
    }
}

public struct ComicCommentPage: Sendable, Codable, Equatable, Hashable {
    public let items: [ComicComment]
    public let totalPages: Int
    public let canReadReplies: Bool

    public init(items: [ComicComment], totalPages: Int, canReadReplies: Bool = false) {
        self.items = items
        self.totalPages = totalPages
        self.canReadReplies = canReadReplies
    }

    public static func fromJSON(
        _ data: [String: JSONValue],
        canReadReplies: Bool = false
    ) throws -> ComicCommentPage {
        let rawItems = try SourceConstraints.sourceList(data["items"], label: "items")
        let items = try rawItems.map { item -> ComicComment in
            let obj = try SourceConstraints.sourceObject(item, label: "comment")
            return try ComicComment.fromJSON(obj)
        }
        guard let totalPages = data["totalPages"]?.intValue else {
            throw SourceException(code: "invalidData", message: "totalPages must be an integer")
        }
        return ComicCommentPage(items: items, totalPages: totalPages, canReadReplies: canReadReplies)
    }
}

public struct ComicThumbnailCrop: Sendable, Codable, Equatable, Hashable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicThumbnailCrop {
        guard let x = data["x"]?.doubleValue, x.isFinite, x >= 0 else {
            throw SourceException(code: "invalidData", message: "crop.x must be a nonnegative number")
        }
        guard let y = data["y"]?.doubleValue, y.isFinite, y >= 0 else {
            throw SourceException(code: "invalidData", message: "crop.y must be a nonnegative number")
        }
        guard let width = data["width"]?.doubleValue, width.isFinite, width > 0 else {
            throw SourceException(code: "invalidData", message: "crop.width must be a positive number")
        }
        guard let height = data["height"]?.doubleValue, height.isFinite, height > 0 else {
            throw SourceException(code: "invalidData", message: "crop.height must be a positive number")
        }
        return ComicThumbnailCrop(x: x, y: y, width: width, height: height)
    }
}

public struct ComicThumbnailTarget: Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let pageIndex: Int
    public let chapterId: String?
    public let image: [String: JSONValue]
    public let crop: ComicThumbnailCrop?

    public init(
        id: String,
        pageIndex: Int,
        chapterId: String? = nil,
        image: [String: JSONValue],
        crop: ComicThumbnailCrop? = nil
    ) {
        self.id = id
        self.pageIndex = pageIndex
        self.chapterId = chapterId
        self.image = image
        self.crop = crop
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicThumbnailTarget {
        let id = try SourceConstraints.sourceString(data["id"], label: "thumbnail.id")
        guard let pageIndex = data["pageIndex"]?.intValue, pageIndex >= 0 else {
            throw SourceException(code: "invalidData", message: "pageIndex must be a nonnegative integer")
        }
        let chapterId = data["chapterId"]?.stringValue
        let image = try SourceConstraints.sourceObject(data["image"], label: "thumbnail.image")
        let crop: ComicThumbnailCrop?
        if let rawCrop = image["crop"], rawCrop != .null {
            crop = try ComicThumbnailCrop.fromJSON(
                try SourceConstraints.sourceObject(rawCrop, label: "crop")
            )
        } else {
            crop = nil
        }
        return ComicThumbnailTarget(
            id: id,
            pageIndex: pageIndex,
            chapterId: chapterId,
            image: image,
            crop: crop
        )
    }
}

public struct ComicThumbnailPage: Sendable, Codable, Equatable, Hashable {
    public let items: [ComicThumbnailTarget]
    public let nextCursor: String?

    public init(items: [ComicThumbnailTarget], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

public struct ComicInputSuggestion: Sendable, Equatable, Hashable {
    public let sourceName: String
    public let comic: ComicSummary

    public init(sourceName: String, comic: ComicSummary) {
        self.sourceName = sourceName
        self.comic = comic
    }
}

/// Portable, inert metadata. Source identities never install or execute a source.
public struct ComicMetadata: Sendable, Codable, Equatable, Hashable {
    public let title: String?
    public let description: String?
    public let authors: [String]
    public let tags: [String]
    public let series: String?
    public let number: String?
    public let volume: String?
    public let originalSource: String?
    public let originalComicId: String?
    public let stableId: String?
    public let summary: ComicSummary?

    public init(
        title: String? = nil,
        description: String? = nil,
        authors: [String] = [],
        tags: [String] = [],
        series: String? = nil,
        number: String? = nil,
        volume: String? = nil,
        originalSource: String? = nil,
        originalComicId: String? = nil,
        stableId: String? = nil,
        summary: ComicSummary? = nil
    ) {
        self.title = title
        self.description = description
        self.authors = authors
        self.tags = tags
        self.series = series
        self.number = number
        self.volume = volume
        self.originalSource = originalSource
        self.originalComicId = originalComicId
        self.stableId = stableId
        self.summary = summary
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "title": title.map { .string($0) } ?? .null,
            "description": description.map { .string($0) } ?? .null,
            "authors": .array(authors.map { .string($0) }),
            "tags": .array(tags.map { .string($0) }),
            "series": series.map { .string($0) } ?? .null,
            "number": number.map { .string($0) } ?? .null,
            "volume": volume.map { .string($0) } ?? .null,
            "originalSource": originalSource.map { .string($0) } ?? .null,
            "originalComicId": originalComicId.map { .string($0) } ?? .null,
            "stableId": stableId.map { .string($0) } ?? .null,
        ]
        if let summary {
            result["summary"] = .object(summary.toJSON())
        }
        return result
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicMetadata {
        let originalSource = data["originalSource"]?.stringValue
        var summary: ComicSummary?
        if let rawSummary = data["summary"]?.objectValue {
            summary = try ComicSummary.fromJSON(sourceId: originalSource ?? "local", rawSummary)
        }
        return ComicMetadata(
            title: data["title"]?.stringValue,
            description: data["description"]?.stringValue,
            authors: data["authors"]?.arrayValue?.compactMap { $0.stringValue } ?? [],
            tags: data["tags"]?.arrayValue?.compactMap { $0.stringValue } ?? [],
            series: data["series"]?.stringValue,
            number: data["number"]?.stringValue,
            volume: data["volume"]?.stringValue,
            originalSource: originalSource,
            originalComicId: data["originalComicId"]?.stringValue,
            stableId: data["stableId"]?.stringValue,
            summary: summary
        )
    }
}
