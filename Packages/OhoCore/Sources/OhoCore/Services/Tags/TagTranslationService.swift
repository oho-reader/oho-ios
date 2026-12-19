import Foundation

public struct TagTranslationRecord: Sendable, Codable, Hashable {
    public let namespace: String
    public let name: String
    public let translated: String
    public let intro: String?

    public init(namespace: String, name: String, translated: String, intro: String? = nil) {
        self.namespace = namespace
        self.name = name
        self.translated = translated
        self.intro = intro
    }
}

public enum TagDictionaryError: Error, Sendable, Equatable, CustomStringConvertible {
    case unsupportedFormat(String)
    case invalidEntry(String)
    case checksumMismatch

    public var description: String {
        switch self {
        case .unsupportedFormat(let message):
            return "Unsupported tag dictionary format: \(message)"
        case .invalidEntry(let message):
            return "Invalid tag dictionary entry: \(message)"
        case .checksumMismatch:
            return "Tag dictionary SHA-256 verification failed"
        }
    }
}

/// Pre-indexed tag entry avoiding per-keystroke sorting and lowercasing.
public struct IndexedTagRecord: Sendable {
    public let name: String
    public let lowerName: String
    public let lowerLastWord: String?
    public let translated: String
    public let lowerTranslated: String

    public init(name: String, translated: String) {
        self.name = name
        let lowerName = name.lowercased()
        self.lowerName = lowerName
        if let space = lowerName.lastIndex(of: " ") {
            self.lowerLastWord = String(lowerName[lowerName.index(after: space)...])
        } else {
            self.lowerLastWord = nil
        }
        self.translated = translated
        self.lowerTranslated = translated.lowercased()
    }
}

/// Parses EhTagTranslation `db.text.json` v7 format and provides fast lookup.
public struct TagDictionary: Sendable {
    public static let sourceURL = "https://github.com/EhTagTranslation/Database"
    public static let supportedVersion = 7

    public let headSHA: String?
    public let groupNames: [String: String]
    public let entries: [String: [String: TagTranslationRecord]]
    public let searchIndex: [String: [IndexedTagRecord]]

    public var totalEntryCount: Int {
        entries.values.reduce(0) { $0 + $1.count }
    }

    public init(
        headSHA: String? = nil,
        groupNames: [String: String] = [:],
        entries: [String: [String: TagTranslationRecord]] = [:]
    ) {
        self.headSHA = headSHA
        self.groupNames = groupNames
        self.entries = entries
        var index: [String: [IndexedTagRecord]] = [:]
        index.reserveCapacity(entries.count)
        for (namespace, records) in entries {
            let sortedKeys = records.keys.sorted()
            var bucket: [IndexedTagRecord] = []
            bucket.reserveCapacity(sortedKeys.count)
            for key in sortedKeys {
                if let record = records[key] {
                    bucket.append(IndexedTagRecord(name: record.name, translated: record.translated))
                }
            }
            index[namespace] = bucket
        }
        self.searchIndex = index
    }

    public static func verifySHA256(_ data: Data, expectedHex: String) -> Bool {
        let normalized =
            expectedHex
            .lowercased()
            .replacingOccurrences(of: "sha256:", with: "")
        guard normalized.count == 64 else { return false }
        let actual = (try? CryptoEncoding.decode(SHA256.hash(data), encoding: .hex)) ?? ""
        return actual == normalized
    }

    public static func parse(data: Data, expectedSHA256: String? = nil) throws -> TagDictionary {
        if let expectedSHA256, !verifySHA256(data, expectedHex: expectedSHA256) {
            throw TagDictionaryError.checksumMismatch
        }
        let parsed = try JSONValue.parse(data: data)
        guard let root = parsed.objectValue else {
            throw TagDictionaryError.unsupportedFormat("Root JSON must be an object")
        }
        guard root["version"]?.intValue == supportedVersion,
            let groups = root["data"]?.arrayValue
        else {
            throw TagDictionaryError.unsupportedFormat("Only EhTagTranslation version 7 data is supported")
        }
        let headSHA = root["head"]?.objectValue?["sha"]?.stringValue

        var groupNames: [String: String] = [:]
        var entries: [String: [String: TagTranslationRecord]] = [:]

        for rawGroup in groups {
            guard let group = rawGroup.objectValue,
                let namespace = group["namespace"]?.stringValue,
                !namespace.isEmpty,
                let dataMap = group["data"]?.objectValue
            else {
                throw TagDictionaryError.invalidEntry("Missing namespace or data map")
            }

            if let frontName = group["frontMatters"]?.objectValue?["name"]?.stringValue,
                !frontName.isEmpty
            {
                groupNames[namespace] = frontName
            }

            var records: [String: TagTranslationRecord] = [:]
            records.reserveCapacity(dataMap.count)
            for (tagName, rawTag) in dataMap {
                guard let tagObj = rawTag.objectValue,
                    let translated = tagObj["name"]?.stringValue,
                    translated.count <= 2048
                else {
                    throw TagDictionaryError.invalidEntry("Invalid tag record '\(namespace):\(tagName)'")
                }
                guard !translated.isEmpty else { continue }
                let intro = tagObj["intro"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                records[tagName] = TagTranslationRecord(
                    namespace: namespace,
                    name: tagName,
                    translated: translated,
                    intro: intro
                )
            }
            entries[namespace] = records
        }

        if let rows = entries["rows"] {
            for (ns, record) in rows where groupNames[ns] == nil {
                groupNames[ns] = record.translated
            }
        }

        return TagDictionary(headSHA: headSHA, groupNames: groupNames, entries: entries)
    }

    public func record(namespace: String, name: String) -> TagTranslationRecord? {
        if namespace != "tag" {
            return entries[namespace]?[name]
        }
        let candidates = ["female", "male", "mixed", "other"].compactMap { entries[$0]?[name] }
        let uniqueTranslations = Set(candidates.map(\.translated))
        return uniqueTranslations.count == 1 ? candidates.first : nil
    }

    public func translate(namespace: String, name: String) -> String? {
        record(namespace: namespace, name: name)?.translated
    }

    public func translateGroup(_ namespace: String) -> String? {
        groupNames[namespace] ?? entries["rows"]?[namespace]?.translated
    }
}

/// Prefix and substring autocomplete engine over a `TagDictionary`.
public struct TagSuggestionEngine: Sendable {
    private static let namespaceAliases: [String: String] = [
        "f": "female",
        "m": "male",
        "a": "artist",
        "g": "group",
        "p": "parody",
        "c": "character",
    ]

    private static let searchOrder: [String] = [
        "female",
        "male",
        "parody",
        "character",
        "other",
        "mixed",
        "language",
        "artist",
        "group",
        "cosplayer",
    ]

    public let dictionary: TagDictionary

    public init(dictionary: TagDictionary) {
        self.dictionary = dictionary
    }

    public func suggest(input: String, caret: Int? = nil, limit: Int = 200) -> [TagSuggestion] {
        let chars = Array(input)
        let cursor = caret ?? chars.count
        guard cursor >= 0, cursor <= chars.count, limit > 0 else { return [] }
        guard cursor > 0, !Self.isWhitespace(chars[cursor - 1]) else { return [] }

        var tokenStart = cursor
        while tokenStart > 0 && !Self.isWhitespace(chars[tokenStart - 1]) {
            tokenStart -= 1
        }
        var tokenEnd = cursor
        while tokenEnd < chars.count && !Self.isWhitespace(chars[tokenEnd]) {
            tokenEnd += 1
        }

        var needle = String(chars[tokenStart..<cursor]).lowercased()
        let excluded = needle.hasPrefix("-")
        if excluded {
            needle.removeFirst()
        }

        var namespace: String?
        if let colonIndex = needle.firstIndex(of: ":") {
            let rawNS = String(needle[..<colonIndex])
            namespace = Self.namespaceAliases[rawNS] ?? rawNS
            let afterColon = needle.index(after: colonIndex)
            needle = String(needle[afterColon...])
                .replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "'", with: "")
        }
        needle = needle.replacingOccurrences(of: "_", with: " ")
        guard !needle.isEmpty else { return [] }

        var pairNeedle: String?
        var previousStart = tokenStart
        if tokenStart > 0 {
            var prevEnd = tokenStart
            while prevEnd > 0 && Self.isWhitespace(chars[prevEnd - 1]) {
                prevEnd -= 1
            }
            if prevEnd > 0 {
                var prevBegin = prevEnd
                while prevBegin > 0 && !Self.isWhitespace(chars[prevBegin - 1]) {
                    prevBegin -= 1
                }
                previousStart = prevBegin
                let prevToken = String(chars[prevBegin..<prevEnd]).lowercased()
                pairNeedle = "\(prevToken) \(needle)"
            }
        }

        var results: [TagSuggestion] = []
        results.reserveCapacity(min(limit, 64))
        for group in Self.searchOrder {
            if let namespace, namespace != group { continue }
            guard let records = dictionary.searchIndex[group] else { continue }
            for record in records {
                let lowerKey = record.lowerName
                let paired = namespace == nil && !excluded && (pairNeedle.map { lowerKey.hasPrefix($0) } ?? false)
                if !paired && !lowerKey.hasPrefix(needle) {
                    let wordMatches = record.lowerLastWord?.hasPrefix(needle) ?? false
                    if !wordMatches && !record.lowerTranslated.contains(needle) {
                        continue
                    }
                }
                results.append(
                    TagSuggestion(
                        namespace: group,
                        name: record.name,
                        translation: record.translated,
                        start: paired ? previousStart : tokenStart,
                        end: tokenEnd,
                        excluded: excluded
                    )
                )
                if results.count >= limit {
                    return results
                }
            }
        }
        return results
    }

    private static func isWhitespace(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}
