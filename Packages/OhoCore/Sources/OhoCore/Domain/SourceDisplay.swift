import Foundation

public let comicReturningMethods: Set<String> = [
    "getComic",
    "getRecommendations",
    "getHome",
    "search",
    "getList",
    "getFavoriteComics",
]

private func checkAllowedKeys(_ data: [String: JSONValue], allowed: Set<String>) throws {
    if data.keys.contains(where: { !allowed.contains($0) }) {
        throw SourceException(code: "invalidData", message: "Unknown display property")
    }
}

public struct SourceDisplayField: Sendable, Codable, Equatable, Hashable {
    public let label: String
    public let type: String
    public let action: String
    public let role: String?

    public init(label: String, type: String, action: String, role: String? = nil) {
        self.label = label
        self.type = type
        self.action = action
        self.role = role
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> SourceDisplayField {
        try checkAllowedKeys(data, allowed: ["label", "type", "action", "role"])
        let label = try SourceConstraints.sourceString(data["label"], label: "field.label")
        let type = try SourceConstraints.sourceString(data["type"], label: "field.type")
        let action = try SourceConstraints.sourceString(data["action"], label: "field.action")
        let role: String? =
            data.keys.contains("role")
            ? try SourceConstraints.sourceString(data["role"], label: "field.role")
            : nil
        let validType = type == "text" || type == "rating"
        let validAction = action == "none" || action == "search" || action == "list"
        let validRole = role == nil || role == "author"
        let invalidRating = type == "rating" && (action != "none" || role != nil)
        guard validType, validAction, validRole, !invalidRating else {
            throw SourceException(code: "invalidData", message: "Invalid display field declaration")
        }
        return SourceDisplayField(label: label, type: type, action: action, role: role)
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "label": .string(label),
            "type": .string(type),
            "action": .string(action),
        ]
        if let role {
            result["role"] = .string(role)
        }
        return result
    }
}

public struct SourceListDisplay: Sendable, Codable, Equatable, Hashable {
    public let slots: [String: [String]]

    public init(_ slots: [String: [String]] = [:]) {
        self.slots = [
            "subtitle": slots["subtitle"] ?? [],
            "tags": slots["tags"] ?? [],
            "stats": slots["stats"] ?? [],
            "badge": slots["badge"] ?? [],
            "rating": slots["rating"] ?? [],
        ]
    }

    public var subtitle: [String] { slots["subtitle"] ?? [] }
    public var tags: [String] { slots["tags"] ?? [] }
    public var stats: [String] { slots["stats"] ?? [] }
    public var badge: [String] { slots["badge"] ?? [] }
    public var rating: [String] { slots["rating"] ?? [] }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for (key, value) in slots {
            result[key] = .array(value.map { .string($0) })
        }
        return result
    }
}

public struct SourceDisplay: Sendable, Codable, Equatable, Hashable {
    public static let empty = SourceDisplay(
        fields: [:],
        list: SourceListDisplay(),
        detail: [],
        capabilities: [:]
    )

    public let fields: [String: SourceDisplayField]
    public let list: SourceListDisplay
    public let detail: [String]
    public let capabilities: [String: [String]]

    public init(
        fields: [String: SourceDisplayField],
        list: SourceListDisplay,
        detail: [String],
        capabilities: [String: [String]]
    ) {
        self.fields = fields
        self.list = list
        self.detail = detail
        self.capabilities = capabilities
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> SourceDisplay {
        try checkAllowedKeys(data, allowed: ["fields", "list", "detail", "capabilities"])
        let rawFields = try SourceConstraints.sourceObject(data["fields"], label: "display.fields")
        var fields: [String: SourceDisplayField] = [:]
        for (key, value) in rawFields {
            _ = try SourceConstraints.sourceString(.string(key), label: "field id")
            fields[key] = try SourceDisplayField.fromJSON(
                try SourceConstraints.sourceObject(value, label: "field")
            )
        }

        func resolveIds(_ raw: JSONValue?, label: String) throws -> [String] {
            let list = try SourceConstraints.sourceList(raw, label: label)
            var values: [String] = []
            var seen: Set<String> = []
            for value in list {
                let id = try SourceConstraints.sourceString(value, label: label)
                if !seen.insert(id).inserted || fields[id] == nil {
                    throw SourceException(code: "invalidData", message: "Invalid field references in \(label)")
                }
                values.append(id)
            }
            return values
        }

        let plan = try SourceConstraints.sourceObject(data["list"], label: "display.list")
        let slotNames: Set<String> = ["subtitle", "tags", "stats", "badge", "rating"]
        try checkAllowedKeys(plan, allowed: slotNames)
        var listSlots: [String: [String]] = [:]
        var used: Set<String> = []
        for slot in slotNames {
            let ids = try resolveIds(plan.keys.contains(slot) ? plan[slot] : .array([]), label: "list.\(slot)")
            for id in ids {
                let expectedType = slot == "rating" ? "rating" : "text"
                if !used.insert(id).inserted || fields[id]?.type != expectedType {
                    throw SourceException(code: "invalidData", message: "Invalid list renderer or repeated field")
                }
            }
            listSlots[slot] = ids
        }
        if (listSlots["badge"]?.count ?? 0) > 1 || (listSlots["rating"]?.count ?? 0) > 1 {
            throw SourceException(code: "invalidData", message: "Only one badge and one rating field are allowed")
        }

        let rawCapabilities = try SourceConstraints.sourceObject(data["capabilities"], label: "display.capabilities")
        var capabilities: [String: [String]] = [:]
        for (method, rawIds) in rawCapabilities {
            if !comicReturningMethods.contains(method) {
                throw SourceException(code: "invalidData", message: "Unknown capability hook")
            }
            capabilities[method] = try resolveIds(rawIds, label: "capability")
        }

        let detail = try resolveIds(data["detail"], label: "display.detail")
        return SourceDisplay(
            fields: fields,
            list: SourceListDisplay(listSlots),
            detail: detail,
            capabilities: capabilities
        )
    }

    public func toJSON() -> [String: JSONValue] {
        var fieldsJSON: [String: JSONValue] = [:]
        for (key, value) in fields {
            fieldsJSON[key] = .object(value.toJSON())
        }
        var capabilitiesJSON: [String: JSONValue] = [:]
        for (key, value) in capabilities {
            capabilitiesJSON[key] = .array(value.map { .string($0) })
        }
        return [
            "fields": .object(fieldsJSON),
            "list": .object(list.toJSON()),
            "detail": .array(detail.map { .string($0) }),
            "capabilities": .object(capabilitiesJSON),
        ]
    }

    public func validateFields(_ data: [String: JSONValue], method: String? = nil) throws {
        if data.count != fields.count || data.keys.contains(where: { fields[$0] == nil }) {
            throw SourceException(
                code: "invalidData",
                message: "Comic fields must exactly match the display declaration"
            )
        }
        let supported: Set<String> = method.map { Set(capabilities[$0] ?? []) } ?? Set(fields.keys)
        for (key, declaration) in fields {
            guard let rawField = data[key] else {
                throw SourceException(code: "invalidData", message: "Missing comic field")
            }
            let field = try ComicField.fromJSON(
                try SourceConstraints.sourceObject(rawField, label: "comic field")
            )
            if !supported.contains(key) && field.state != "unavailable" {
                throw SourceException(code: "invalidData", message: "Unsupported field must be unavailable")
            }
            for item in field.items {
                if declaration.type == "rating" {
                    if item.rating == nil || field.items.count != 1 {
                        throw SourceException(code: "invalidData", message: "Rating requires exactly one rating item")
                    }
                } else {
                    let validAction: Bool
                    switch declaration.action {
                    case "search":
                        validAction = item.query != nil && item.target == nil
                    case "list":
                        validAction = item.target != nil && item.query == nil
                    default:
                        validAction = item.target == nil && item.query == nil
                    }
                    if item.text == nil || item.rating != nil || !validAction {
                        throw SourceException(
                            code: "invalidData",
                            message: "Display item does not match field type/action"
                        )
                    }
                }
            }
        }
    }

    public func authorNames(for summary: ComicSummary) -> [String] {
        var result: [String] = []
        for (key, fieldDecl) in fields where fieldDecl.role == "author" {
            guard let field = summary.fields[key], field.state == "value" else { continue }
            for item in field.items {
                if let text = item.text {
                    result.append(text)
                }
            }
        }
        return result
    }
}

public struct ComicField: Sendable, Codable, Equatable, Hashable {
    public let state: String
    public let items: [ComicDisplayItem]
    public let reason: String?

    public init(state: String, items: [ComicDisplayItem] = [], reason: String? = nil) {
        self.state = state
        self.items = items
        self.reason = reason
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicField {
        let state = data["state"]?.stringValue
        if state == "unavailable" {
            try checkAllowedKeys(data, allowed: ["state", "reason"])
            let allowedReasons: Set<String> = [
                "notProvidedByEndpoint",
                "notRequested",
                "absentInResponse",
            ]
            guard let reason = data["reason"]?.stringValue, allowedReasons.contains(reason) else {
                throw SourceException(code: "invalidData", message: "Invalid unavailable reason")
            }
            return ComicField(state: "unavailable", reason: reason)
        }
        if state == "empty" {
            try checkAllowedKeys(data, allowed: ["state"])
            return ComicField(state: "empty")
        }
        guard state == "value" else {
            throw SourceException(code: "invalidData", message: "Invalid comic field state")
        }
        try checkAllowedKeys(data, allowed: ["state", "items"])
        let rawItems = try SourceConstraints.sourceList(data["items"], label: "field.items")
        let items = try rawItems.map { raw -> ComicDisplayItem in
            try ComicDisplayItem.fromJSON(try SourceConstraints.sourceObject(raw, label: "item"))
        }
        if items.isEmpty {
            throw SourceException(code: "invalidData", message: "Value field requires items")
        }
        return ComicField(state: "value", items: items)
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = ["state": .string(state)]
        if let reason {
            result["reason"] = .string(reason)
        }
        if state == "value" {
            result["items"] = .array(items.map { .object($0.toJSON()) })
        }
        return result
    }
}

public struct ComicDisplayItem: Sendable, Codable, Equatable, Hashable {
    public let text: String?
    public let query: String?
    public let target: [String: JSONValue]?
    public let translation: TagTranslationIdentity?
    public let rating: ComicRating?

    public init(
        text: String? = nil,
        query: String? = nil,
        target: [String: JSONValue]? = nil,
        translation: TagTranslationIdentity? = nil,
        rating: ComicRating? = nil
    ) {
        self.text = text
        self.query = query
        self.target = target
        self.translation = translation
        self.rating = rating
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicDisplayItem {
        if data.keys.contains("value") {
            try checkAllowedKeys(data, allowed: ["value", "max", "count"])
            return ComicDisplayItem(rating: try ComicRating.fromJSON(data))
        }
        try checkAllowedKeys(data, allowed: ["text", "query", "target", "translation"])
        let text = try SourceConstraints.sourceString(data["text"], label: "item.text")
        let query: String? =
            data.keys.contains("query")
            ? try SourceConstraints.sourceString(data["query"], label: "item.query")
            : nil
        var target: [String: JSONValue]?
        if let rawTarget = data["target"] {
            let obj = try SourceConstraints.sourceObject(rawTarget, label: "item.target")
            try SourceConstraints.validateSourceJson(.object(obj))
            target = obj
        }
        if query != nil && target != nil {
            throw SourceException(code: "invalidData", message: "Conflicting navigation")
        }
        var translation: TagTranslationIdentity?
        if let rawTranslation = data["translation"] {
            let obj = try SourceConstraints.sourceObject(rawTranslation, label: "translation")
            try checkAllowedKeys(obj, allowed: ["namespace", "name"])
            translation = try TagTranslationIdentity.fromJSON(obj)
        }
        return ComicDisplayItem(text: text, query: query, target: target, translation: translation)
    }

    public func toJSON() -> [String: JSONValue] {
        if let rating {
            return rating.toJSON()
        }
        var result: [String: JSONValue] = [
            "text": text.map { .string($0) } ?? .null
        ]
        if let query {
            result["query"] = .string(query)
        }
        if let target {
            result["target"] = .object(target)
        }
        if let translation {
            result["translation"] = .object(translation.toJSON())
        }
        return result
    }
}

public struct ResolvedComicDisplayItem: Sendable, Codable, Equatable, Hashable {
    public let fieldId: String
    public let field: SourceDisplayField
    public let item: ComicDisplayItem

    public init(fieldId: String, field: SourceDisplayField, item: ComicDisplayItem) {
        self.fieldId = fieldId
        self.field = field
        self.item = item
    }

    public var label: String { field.label }
    public var type: String { field.type }
    public var action: String { field.action }
    public var role: String? { field.role }
    public var text: String? { item.text }
    public var query: String? { item.query }
    public var target: [String: JSONValue]? { item.target }
    public var translation: TagTranslationIdentity? { item.translation }
    public var rating: ComicRating? { item.rating }

    public func toComicTag() -> ComicTag {
        ComicTag(kind: role ?? "content", name: text ?? "", group: label, translation: translation)
    }
}

public struct ResolvedComicDisplayField: Sendable, Codable, Equatable, Hashable {
    public let fieldId: String
    public let field: SourceDisplayField
    public let items: [ResolvedComicDisplayItem]

    public init(fieldId: String, field: SourceDisplayField, items: [ResolvedComicDisplayItem]) {
        self.fieldId = fieldId
        self.field = field
        self.items = items
    }

    public var label: String { field.label }
    public var type: String { field.type }
    public var action: String { field.action }
}

public struct ComicProjection: Sendable {
    public let subtitleItems: [ResolvedComicDisplayItem]
    public let tags: [ResolvedComicDisplayItem]
    public let statsItems: [ResolvedComicDisplayItem]
    public let badgeItems: [ResolvedComicDisplayItem]
    public let ratingItems: [ResolvedComicDisplayItem]
    public let detail: [ResolvedComicDisplayField]
    private let labelFormatter: @Sendable (ResolvedComicDisplayItem) -> String

    public init(
        summary: ComicSummary,
        display: SourceDisplay,
        label: (@Sendable (ResolvedComicDisplayItem) -> String)? = nil
    ) {
        let formatter: @Sendable (ResolvedComicDisplayItem) -> String = label ?? { $0.text ?? "" }
        self.labelFormatter = formatter

        func compatible(_ id: String) -> Bool {
            guard let field = summary.fields[id],
                let declaration = display.fields[id],
                field.state == "value"
            else {
                return false
            }
            return field.items.allSatisfy { item in
                if declaration.type == "rating" {
                    return item.rating != nil && field.items.count == 1
                }
                guard item.text != nil, item.rating == nil else {
                    return false
                }
                switch declaration.action {
                case "search":
                    return item.query != nil && item.target == nil
                case "list":
                    return item.target != nil && item.query == nil
                default:
                    return item.query == nil && item.target == nil
                }
            }
        }

        func resolve(_ ids: [String]) -> [ResolvedComicDisplayItem] {
            var resolved: [ResolvedComicDisplayItem] = []
            for id in ids where compatible(id) {
                guard let field = summary.fields[id], let declaration = display.fields[id] else { continue }
                for item in field.items {
                    resolved.append(ResolvedComicDisplayItem(fieldId: id, field: declaration, item: item))
                }
            }
            return resolved
        }

        self.subtitleItems = resolve(display.list.subtitle)
        self.tags = resolve(display.list.tags)
        self.statsItems = resolve(display.list.stats)
        self.badgeItems = resolve(display.list.badge)
        self.ratingItems = resolve(display.list.rating)
        var detailGroups: [ResolvedComicDisplayField] = []
        for id in display.detail {
            let items = resolve([id])
            if !items.isEmpty, let declaration = display.fields[id] {
                detailGroups.append(ResolvedComicDisplayField(fieldId: id, field: declaration, items: items))
            }
        }
        self.detail = detailGroups
    }

    public var subtitle: String? {
        subtitleItems.isEmpty ? nil : subtitleItems.map(labelFormatter).joined(separator: " / ")
    }

    public var stats: String? {
        statsItems.isEmpty ? nil : statsItems.map(labelFormatter).joined(separator: " | ")
    }

    public var badge: String? {
        badgeItems.isEmpty ? nil : badgeItems.map(labelFormatter).joined(separator: " | ")
    }

    public var rating: ComicRating? {
        ratingItems.first?.rating
    }
}

/// Imported metadata is inert and cannot navigate an installed source.
public let importedComicDisplay = SourceDisplay(
    fields: [
        "authors": SourceDisplayField(label: "作者", type: "text", action: "none", role: "author"),
        "tags": SourceDisplayField(label: "标签", type: "text", action: "none"),
    ],
    list: SourceListDisplay([
        "subtitle": ["authors"],
        "tags": ["tags"],
    ]),
    detail: ["authors", "tags"],
    capabilities: [:]
)
