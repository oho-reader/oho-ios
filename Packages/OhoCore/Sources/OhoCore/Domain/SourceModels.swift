import Foundation

public struct SourceException: Error, Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    public let code: String
    public let message: String
    public let stack: String?
    public let httpStatus: Int?

    public init(code: String, message: String, stack: String? = nil, httpStatus: Int? = nil) {
        self.code = code
        self.message = message
        self.stack = stack
        self.httpStatus = httpStatus
    }

    public static func imageHttp(_ status: Int) -> SourceException {
        SourceException(
            code: (500...599).contains(status) ? "imageServerError" : "requestFailed",
            message: "Image HTTP \(status)",
            httpStatus: status
        )
    }

    public var description: String {
        "\(code): \(message)"
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "code": .string(code),
            "message": .string(message),
        ]
        if let stack {
            result["stack"] = .string(stack)
        }
        if let httpStatus {
            result["httpStatus"] = .int(Int64(httpStatus))
        }
        return result
    }

    public static func fromJSON(_ value: [String: JSONValue]) -> SourceException {
        SourceException(
            code: value["code"]?.stringValue ?? "scriptError",
            message: value["message"]?.stringValue ?? "Plugin failed",
            stack: value["stack"]?.stringValue,
            httpStatus: value["httpStatus"]?.intValue
        )
    }
}

public struct SourceManifest: Sendable, Codable, Equatable, Hashable {
    public static let apiVersion = 1
    public static let maxScriptBytes = 2 * 1024 * 1024

    public let json: [String: JSONValue]

    public init(_ json: [String: JSONValue]) {
        self.json = json
    }

    public var id: String { json["id"]?.stringValue ?? "" }
    public var name: String { json["name"]?.stringValue ?? "" }
    public var version: String { json["version"]?.stringValue ?? "" }
    public var apiVersionValue: Int { json["apiVersion"]?.intValue ?? 0 }
    public var description: String? { json["description"]?.stringValue }
    public var author: String? { json["author"]?.stringValue }

    /// Parses the `/* @oho-source ... */` JSON header without executing any JavaScript.
    public static func parse(_ script: String) throws -> SourceManifest {
        if script.utf8.count > maxScriptBytes || script.contains("\u{0000}") {
            throw SourceException(code: "invalidManifest", message: "Invalid or oversized script")
        }
        guard
            let groups = SourceConstraints.firstRegexGroups(
                script,
                pattern: #"^\s*/\*\s*@oho-source\s*\n([\s\S]*?)\*/"#
            )
        else {
            throw SourceException(code: "invalidManifest", message: "Missing @oho-source JSON header")
        }
        do {
            let parsed = try JSONValue.parse(string: groups[1])
            let json = try SourceConstraints.sourceObject(parsed, label: "manifest")
            let id = try SourceConstraints.sourceString(json["id"], label: "id")
            if id == "local" || id.count > 128
                || !SourceConstraints.matchesRegex(id, pattern: #"^[a-z][a-z0-9]*(?:[._-][a-z0-9]+)*$"#)
            {
                throw SourceException(code: "invalidManifest", message: "Invalid or reserved source id")
            }
            _ = try SourceConstraints.sourceString(json["name"], label: "name")
            _ = try SourceConstraints.sourceString(json["version"], label: "version")
            guard case .int(let apiVersionValue) = json["apiVersion"],
                apiVersionValue == Int64(Self.apiVersion)
            else {
                throw SourceException(code: "incompatibleApi", message: "Only apiVersion 1 is supported")
            }
            return SourceManifest(json)
        } catch let error as SourceException {
            throw error
        } catch {
            throw SourceException(code: "invalidManifest", message: "\(error)")
        }
    }
}

public struct InstalledSource: Sendable, Codable, Equatable, Hashable {
    public let manifest: SourceManifest
    public let enabled: Bool
    public let error: String?
    public let repositoryUrl: String?

    public init(
        _ manifest: SourceManifest,
        enabled: Bool,
        error: String? = nil,
        repositoryUrl: String? = nil
    ) {
        self.manifest = manifest
        self.enabled = enabled
        self.error = error
        self.repositoryUrl = repositoryUrl
    }
}

public struct SearchFilterOption: Sendable, Codable, Equatable, Hashable {
    public let value: String
    public let label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

/// One source-defined dropdown or multi-select filter group.
public struct SearchFilter: Sendable, Codable, Equatable, Hashable {
    public let key: String
    public let label: String
    public let defaultValue: JSONValue?
    public let multiple: Bool
    public let enabled: Bool
    public let options: [SearchFilterOption]

    public init(
        key: String,
        label: String,
        defaultValue: JSONValue? = nil,
        multiple: Bool = false,
        enabled: Bool = true,
        options: [SearchFilterOption]
    ) {
        self.key = key
        self.label = label
        self.defaultValue = defaultValue
        self.multiple = multiple
        self.enabled = enabled
        self.options = options
    }

    public static func fromJSON(_ declaration: [String: JSONValue]) throws -> SearchFilter {
        try SourceConstraints.validateSourceFilters(.array([.object(declaration)]))
        let key = try SourceConstraints.sourceString(declaration["key"], label: "filter.key")
        let label = try SourceConstraints.sourceString(declaration["label"], label: "filter.label")
        let multiple = declaration["type"]?.stringValue == "multiselect"
        let enabled = declaration["enabled"]?.boolValue ?? true
        let defaultValue = declaration["default"]
        let rawOptions = try SourceConstraints.sourceList(declaration["options"], label: "options")
        let options = try rawOptions.map { raw -> SearchFilterOption in
            let obj = try SourceConstraints.sourceObject(raw, label: "option")
            return SearchFilterOption(
                value: try SourceConstraints.sourceString(obj["value"], label: "option.value"),
                label: try SourceConstraints.sourceString(obj["label"], label: "option.label")
            )
        }
        return SearchFilter(
            key: key,
            label: label,
            defaultValue: defaultValue,
            multiple: multiple,
            enabled: enabled,
            options: options
        )
    }

    public func accepts(_ value: JSONValue?) -> Bool {
        let validValues = Set(options.map(\.value))
        guard let value else { return false }
        if multiple {
            guard let items = value.arrayValue else { return false }
            let strings = items.compactMap(\.stringValue)
            return strings.count == items.count && Set(strings).count == strings.count
                && strings.allSatisfy { validValues.contains($0) }
        } else {
            guard let str = value.stringValue else { return false }
            return validValues.contains(str)
        }
    }

    public func choice(_ value: JSONValue?) -> JSONValue? {
        if accepts(value) {
            return value
        }
        if let defaultValue {
            return defaultValue
        }
        return multiple ? .array([]) : nil
    }
}

/// Normalizes a raw filter-value map against declared `SearchFilter` groups,
/// filling in each group's default value when absent or no longer accepted.
public func normalizeFilterValues(
    _ values: [String: JSONValue],
    for groups: [SearchFilter]
) -> [String: JSONValue] {
    guard !groups.isEmpty else { return values }
    var resolved: [String: JSONValue] = [:]
    for group in groups {
        if let chosen = group.choice(values[group.key]), !chosen.isNull {
            resolved[group.key] = chosen
        }
    }
    return resolved
}

/// A searchable source and its installation identity.
public struct SearchSource: Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let revision: String
    public let filters: [SearchFilter]
    public let pagination: String
    public let tagSystem: String?
    public let dynamicFilters: Bool

    public init(
        id: String,
        name: String,
        revision: String,
        filters: [SearchFilter] = [],
        pagination: String = "page",
        tagSystem: String? = nil,
        dynamicFilters: Bool = false
    ) {
        self.id = id
        self.name = name
        self.revision = revision
        self.filters = filters
        self.pagination = pagination
        self.tagSystem = tagSystem
        self.dynamicFilters = dynamicFilters
    }
}

/// An enabled source shown in Category, including sources without categories.
public struct CategorySource: Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let revision: String
    public let filters: [SearchFilter]
    public let pagination: String

    public init(
        id: String,
        name: String,
        revision: String,
        filters: [SearchFilter] = [],
        pagination: String = "page"
    ) {
        self.id = id
        self.name = name
        self.revision = revision
        self.filters = filters
        self.pagination = pagination
    }
}

public struct CategoryEntry: Sendable, Codable, Equatable, Hashable {
    public let source: CategorySource
    public let title: String
    public let target: [String: JSONValue]

    public init(source: CategorySource, title: String, target: [String: JSONValue]) {
        self.source = source
        self.title = title
        self.target = target
    }
}

public struct CategoryGroup: Sendable, Codable, Equatable, Hashable {
    public let title: String
    public let items: [CategoryEntry]

    public init(title: String, items: [CategoryEntry]) {
        self.title = title
        self.items = items
    }
}

public struct ExploreSection: Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let comics: [ComicSummary]
    public let more: [String: JSONValue]?

    public init(id: String, title: String, comics: [ComicSummary], more: [String: JSONValue]? = nil) {
        self.id = id
        self.title = title
        self.comics = comics
        self.more = more
    }

    public static func fromJSON(sourceId: String, _ data: [String: JSONValue]) throws -> ExploreSection {
        let id = try SourceConstraints.sourceString(data["id"], label: "section.id")
        let title = try SourceConstraints.sourceString(data["title"], label: "section.title")
        let rawComics = try SourceConstraints.sourceList(data["comics"], label: "section.comics")
        let comics = try rawComics.map { raw -> ComicSummary in
            let obj = try SourceConstraints.sourceObject(raw, label: "comic")
            return try ComicSummary.fromJSON(sourceId: sourceId, obj)
        }
        let more: [String: JSONValue]?
        if let rawMore = data["more"], !rawMore.isNull {
            more = try SourceConstraints.sourceObject(rawMore, label: "section.more")
        } else {
            more = nil
        }
        return ExploreSection(id: id, title: title, comics: comics, more: more)
    }
}

public struct SourceExplore: Sendable, Codable, Equatable, Hashable {
    public let manifest: SourceManifest
    public let declaration: [String: JSONValue]
    public let revision: String
    public let commonFilters: [SearchFilter]
    public let hasHome: Bool
    public let pagination: String

    public init(
        manifest: SourceManifest,
        declaration: [String: JSONValue],
        revision: String,
        filters: [SearchFilter] = [],
        hasHome: Bool = false,
        pagination: String = "page"
    ) {
        self.manifest = manifest
        self.declaration = declaration
        self.revision = revision
        self.commonFilters = filters
        self.hasHome = hasHome
        self.pagination = pagination
    }

    public var sourceId: String { manifest.id }
    public var id: String { declaration["id"]?.stringValue ?? "" }
    public var key: String {
        let data = try? JSONEncoder().encode([sourceId, id])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\(sourceId)\",\"\(id)\"]"
    }
    public var title: String { declaration["title"]?.stringValue ?? "" }
    public var label: String { "\(manifest.name) · \(title)" }
    public var target: [String: JSONValue] { declaration["target"]?.objectValue ?? [:] }

    public var filters: [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        guard let rawFilters = declaration["filters"]?.arrayValue else {
            return result
        }
        for item in rawFilters {
            guard let obj = item.objectValue,
                let key = obj["key"]?.stringValue,
                let defaultValue = obj["default"],
                !defaultValue.isNull
            else {
                continue
            }
            result[key] = defaultValue
        }
        return result
    }

    public func filterGroups() throws -> [SearchFilter] {
        if let rawFilters = declaration["filters"] {
            let list = try SourceConstraints.sourceList(rawFilters, label: "filters")
            var result: [SearchFilter] = []
            for item in list {
                let obj = try SourceConstraints.sourceObject(item, label: "filter")
                if let type = obj["type"]?.stringValue, type == "dropdown" || type == "multiselect" {
                    result.append(try SearchFilter.fromJSON(obj))
                }
            }
            return result
        }
        return commonFilters
    }
}
