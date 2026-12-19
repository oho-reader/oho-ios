import Foundation

/// A source-provided comic list page with an explicit addressing mode.
public struct ComicPage: Sendable, Equatable, Hashable {
    public let items: [ComicSummary]
    public let totalPages: Int?
    public let nextCursor: String?
    public let prevCursor: String?
    public let position: String?
    public let seek: ComicSeekCapabilities?
    public let pagination: String
    public let singlePage: Bool

    public init(
        items: [ComicSummary],
        totalPages: Int? = nil,
        nextCursor: String? = nil,
        prevCursor: String? = nil,
        position: String? = nil,
        seek: ComicSeekCapabilities? = nil,
        pagination: String = "page",
        singlePage: Bool = false
    ) {
        self.items = items
        self.totalPages = totalPages
        self.nextCursor = nextCursor
        self.prevCursor = prevCursor
        self.position = position
        self.seek = seek
        self.pagination = pagination
        self.singlePage = singlePage
    }

    public static func fromJSON(
        sourceId: String,
        _ data: [String: JSONValue],
        pagination: String = "page",
        allowSinglePage: Bool = true
    ) throws -> ComicPage {
        let rawItems = try SourceConstraints.sourceList(data["items"], label: "items")
        let items = try rawItems.map { item -> ComicSummary in
            try ComicSummary.fromJSON(sourceId: sourceId, try SourceConstraints.sourceObject(item, label: "comic"))
        }
        let seek: ComicSeekCapabilities?
        if pagination == "cursor", let rawSeek = data["seek"], !rawSeek.isNull {
            seek = try ComicSeekCapabilities.fromJSON(try SourceConstraints.sourceObject(rawSeek, label: "seek"))
        } else {
            seek = nil
        }
        return ComicPage(
            items: items,
            totalPages: pagination == "page" ? data["totalPages"]?.intValue : nil,
            nextCursor: pagination == "cursor" ? data["nextCursor"]?.stringValue : nil,
            prevCursor: pagination == "cursor" ? data["prevCursor"]?.stringValue : nil,
            position: pagination == "cursor" ? data["position"]?.stringValue : nil,
            seek: seek,
            pagination: pagination,
            singlePage: allowSinglePage && data["singlePage"]?.boolValue == true
        )
    }
}

/// Source-declared list positioning. Tokens and direction IDs are opaque to UI.
public struct ComicSeekType: Sendable, Codable, Equatable, Hashable {
    public let kind: String
    public let label: String?
    public let format: String?
    public let units: [String]
    public let directions: [String]

    public init(
        kind: String,
        label: String? = nil,
        format: String? = nil,
        units: [String] = [],
        directions: [String]
    ) {
        self.kind = kind
        self.label = label
        self.format = format
        self.units = units
        self.directions = directions
    }
}

public struct ComicSeekError: Error, Sendable, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

public struct ComicSeekCapabilities: Sendable, Codable, Equatable, Hashable {
    public let types: [ComicSeekType]
    public let directions: [String: String]

    public init(types: [ComicSeekType], directions: [String: String]) {
        self.types = types
        self.directions = directions
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicSeekCapabilities {
        let invalid = ComicSeekError("Invalid list seek capabilities")
        guard let rawDirections = data["directions"]?.arrayValue, !rawDirections.isEmpty,
              let rawTypes = data["types"]?.arrayValue, !rawTypes.isEmpty
        else {
            throw invalid
        }
        var directions: [String: String] = [:]
        for raw in rawDirections {
            guard let obj = raw.objectValue,
                  let id = obj["id"]?.stringValue, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let label = obj["label"]?.stringValue, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  directions[id] == nil
            else {
                throw invalid
            }
            directions[id] = label
        }

        let allowedKinds: Set<String> = ["timeOffset", "date", "identifier"]
        let allowedUnits: Set<String> = ["day", "week", "month", "year"]
        var types: [ComicSeekType] = []
        var seenKinds: Set<String> = []
        for raw in rawTypes {
            guard let obj = raw.objectValue,
                  let kind = obj["kind"]?.stringValue, allowedKinds.contains(kind),
                  seenKinds.insert(kind).inserted
            else {
                throw invalid
            }
            guard let rawSelected = obj["directions"]?.arrayValue, !rawSelected.isEmpty else {
                throw invalid
            }
            let selected = rawSelected.compactMap(\.stringValue)
            if selected.count != rawSelected.count ||
                Set(selected).count != selected.count ||
                selected.contains(where: { directions[$0] == nil })
            {
                throw invalid
            }
            let label: String?
            if let rawLabel = obj["label"], !rawLabel.isNull {
                guard let text = rawLabel.stringValue,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    throw invalid
                }
                label = text
            } else {
                label = nil
            }
            var units: [String] = []
            if kind == "timeOffset" {
                guard let rawUnits = obj["units"]?.arrayValue, !rawUnits.isEmpty else {
                    throw invalid
                }
                let parsedUnits = rawUnits.compactMap(\.stringValue)
                if parsedUnits.count != rawUnits.count ||
                    Set(parsedUnits).count != parsedUnits.count ||
                    parsedUnits.contains(where: { !allowedUnits.contains($0) })
                {
                    throw invalid
                }
                units = parsedUnits
            } else if obj.keys.contains("units") {
                throw invalid
            }
            let format: String?
            if let rawFormat = obj["format"], !rawFormat.isNull {
                guard kind == "identifier", let text = rawFormat.stringValue, text == "digits" else {
                    throw invalid
                }
                format = text
            } else {
                format = nil
            }
            types.append(ComicSeekType(kind: kind, label: label, format: format, units: units, directions: selected))
        }
        return ComicSeekCapabilities(types: types, directions: directions)
    }

    public func allows(_ request: ComicSeekRequest) -> Bool {
        types.contains { type in
            guard type.kind == request.kind, type.directions.contains(request.direction) else {
                return false
            }
            if type.kind == "timeOffset" {
                guard let unit = request.unit, type.units.contains(unit) else { return false }
            }
            if type.format == "digits" {
                guard let str = request.value.stringValue,
                      SourceConstraints.matchesRegex(str, pattern: #"^[0-9]+$"#)
                else {
                    return false
                }
            }
            return true
        }
    }
}

public struct ComicSeekRequest: Sendable, Codable, Equatable, Hashable {
    public let anchor: String
    public let kind: String
    public let value: JSONValue
    public let direction: String
    public let unit: String?

    public init(
        anchor: String,
        kind: String,
        value: JSONValue,
        direction: String,
        unit: String? = nil
    ) throws {
        let allowedKinds: Set<String> = ["timeOffset", "date", "identifier"]
        let allowedUnits: Set<String> = ["day", "week", "month", "year"]
        if anchor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            direction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !allowedKinds.contains(kind)
        {
            throw ComicSeekError("Invalid list seek request")
        }
        if kind == "timeOffset" {
            guard case .int(let number) = value,
                  number >= 1,
                  let unit,
                  allowedUnits.contains(unit)
            else {
                throw ComicSeekError("Invalid time offset")
            }
        } else {
            guard unit == nil,
                  case .string(let text) = value,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw ComicSeekError("Invalid seek value")
            }
            if kind == "date" && !Self.isValidCalendarDate(text) {
                throw ComicSeekError("Invalid seek date")
            }
        }
        self.anchor = anchor
        self.kind = kind
        self.value = value
        self.direction = direction
        self.unit = unit
    }

    public static func isValidCalendarDate(_ value: String) -> Bool {
        guard SourceConstraints.matchesRegex(value, pattern: #"^\d{4}-\d{2}-\d{2}$"#) else {
            return false
        }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = calendar.date(from: components) else { return false }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        return check.year == parts[0] && check.month == parts[1] && check.day == parts[2]
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ComicSeekRequest {
        guard let anchor = data["anchor"]?.stringValue,
              let kind = data["kind"]?.stringValue,
              let value = data["value"],
              let direction = data["direction"]?.stringValue
        else {
            throw ComicSeekError("Invalid list seek request")
        }
        return try ComicSeekRequest(
            anchor: anchor,
            kind: kind,
            value: value,
            direction: direction,
            unit: data["unit"]?.stringValue
        )
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "anchor": .string(anchor),
            "kind": .string(kind),
            "value": value,
            "direction": .string(direction),
        ]
        if let unit {
            result["unit"] = .string(unit)
        }
        return result
    }
}
