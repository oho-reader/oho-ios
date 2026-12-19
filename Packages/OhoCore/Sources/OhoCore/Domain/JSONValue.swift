import Foundation

public enum JSONValueError: Error, Sendable, Equatable, CustomStringConvertible {
    case nonFiniteNumber
    case maxDepthExceeded(Int)
    case invalidJSON(String)

    public var description: String {
        switch self {
        case .nonFiniteNumber:
            return "JSON number must be finite"
        case .maxDepthExceeded(let limit):
            return "JSON nesting depth exceeded maximum of \(limit)"
        case .invalidJSON(let message):
            return message
        }
    }
}

public enum JSONValue: Sendable, Codable, Hashable {
    public static let maxDepth = 64

    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            guard value.isFinite else {
                throw JSONValueError.nonFiniteNumber
            }
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            guard value.isFinite else {
                throw JSONValueError.nonFiniteNumber
            }
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public static func parse(data: Data, maxDepth: Int = JSONValue.maxDepth) throws -> JSONValue {
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        try value.validate(maxDepth: maxDepth)
        return value
    }

    public static func parse(string: String, maxDepth: Int = JSONValue.maxDepth) throws -> JSONValue {
        guard let data = string.data(using: .utf8) else {
            throw JSONValueError.invalidJSON("Invalid UTF-8 string")
        }
        return try parse(data: data, maxDepth: maxDepth)
    }

    public func validate(maxDepth: Int = JSONValue.maxDepth) throws {
        try validate(depth: 0, maxDepth: maxDepth)
    }

    private func validate(depth: Int, maxDepth: Int) throws {
        if depth > maxDepth {
            throw JSONValueError.maxDepthExceeded(maxDepth)
        }
        switch self {
        case .null, .bool, .int, .string:
            return
        case .double(let value):
            guard value.isFinite else {
                throw JSONValueError.nonFiniteNumber
            }
        case .array(let items):
            if depth + 1 > maxDepth {
                throw JSONValueError.maxDepthExceeded(maxDepth)
            }
            for item in items {
                try item.validate(depth: depth + 1, maxDepth: maxDepth)
            }
        case .object(let map):
            if depth + 1 > maxDepth {
                throw JSONValueError.maxDepthExceeded(maxDepth)
            }
            for value in map.values {
                try value.validate(depth: depth + 1, maxDepth: maxDepth)
            }
        }
    }

    public func encodeData(prettyPrinted: Bool = false) throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        return try encoder.encode(self)
    }

    public func encodeString(prettyPrinted: Bool = false) throws -> String {
        let data = try encodeData(prettyPrinted: prettyPrinted)
        guard let text = String(data: data, encoding: .utf8) else {
            throw JSONValueError.invalidJSON("Failed to encode JSON as UTF-8")
        }
        return text
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var int64Value: Int64? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        if case .int(let value) = self { return Int(exactly: value) }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        guard case .object(let map) = self else { return nil }
        return map[key]
    }

    public subscript(index: Int) -> JSONValue? {
        guard case .array(let items) = self, items.indices.contains(index) else { return nil }
        return items[index]
    }

    public func isEqualNumber(to other: JSONValue) -> Bool {
        switch (self, other) {
        case (.int(let lhs), .int(let rhs)):
            return lhs == rhs
        case (.double(let lhs), .double(let rhs)):
            return lhs == rhs
        case (.int(let lhs), .double(let rhs)):
            return Double(lhs) == rhs
        case (.double(let lhs), .int(let rhs)):
            return lhs == Double(rhs)
        default:
            return false
        }
    }
}

extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) {
        self = .null
    }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int64) {
        self = .int(value)
    }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) {
        self = .double(value)
    }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) {
        self = .array(elements)
    }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}
