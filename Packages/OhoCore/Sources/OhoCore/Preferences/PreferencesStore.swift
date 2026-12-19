import Foundation

public enum PreferenceValueType: String, Sendable, Hashable {
    case string
    case jsonMap
    case boolean
    case stringList
}

public enum PreferencesError: Error, Sendable, Equatable, CustomStringConvertible {
    case typeMismatch(key: PrefKey, expected: PreferenceValueType)
    case listTooLong(key: PrefKey, count: Int, limit: Int)
    case invalidValue(key: PrefKey, message: String)
    case disallowedBackupKey(String)
    case ioFailure(String)

    public var description: String {
        switch self {
        case .typeMismatch(let key, let expected):
            return "Preference '\(key.rawValue)' expects \(expected.rawValue)"
        case .listTooLong(let key, let count, let limit):
            return "Preference '\(key.rawValue)' has \(count) items (max \(limit))"
        case .invalidValue(let key, let message):
            return "Invalid value for '\(key.rawValue)': \(message)"
        case .disallowedBackupKey(let name):
            return "Backup contains disallowed preference key: \(name)"
        case .ioFailure(let message):
            return "Preferences IO failed: \(message)"
        }
    }
}

/// All 23 persisted preference keys matching `oho`'s storage schema.
public enum PrefKey: String, CaseIterable, Sendable, Hashable {
    public static let maxListLength = 10_000

    case themeSettings = "theme.settings"
    case homeSettings = "home.settings"
    case comicCardSettings = "comic_cards.settings"
    case favoritesOpenAction = "favorites.open_action"
    case commentKeywords = "comments.keywords"
    case readerSettings = "reader.settings"
    case searchSettings = "search.settings"
    case searchPreferences = "search.preferences"
    case exploreOrder = "explore.order"
    case exploreDisabled = "explore.disabled"
    case exploreFilters = "explore.filters"
    case categorySource = "category.source"
    case categoryOrder = "category.order"
    case categoryDisabled = "category.disabled"
    case categoryFilters = "category.filters"
    case downloadsWifiOnly = "downloads.wifiOnly"
    case downloadsConcurrency = "downloads.concurrency"
    case tagTranslationEnabled = "tagTranslation.enabled"
    case tagTranslationLastAttempt = "tagTranslation.lastAttempt"
    case tagTranslationLastWifiProbe = "tagTranslation.lastWifiProbe"
    case followingAutoCheck = "following.autoCheck"
    case followingLastAutomaticDay = "following.lastAutomaticDay"
    case imageFavoritesMasonry = "image_favorites.masonry"

    public var isBackedUp: Bool {
        switch self {
        case .tagTranslationLastAttempt, .tagTranslationLastWifiProbe:
            return false
        default:
            return true
        }
    }

    public var valueType: PreferenceValueType {
        switch self {
        case .themeSettings, .homeSettings, .comicCardSettings,
             .readerSettings, .searchSettings, .searchPreferences,
             .exploreFilters, .categoryFilters:
            return .jsonMap
        case .commentKeywords, .exploreOrder, .exploreDisabled,
             .categoryOrder, .categoryDisabled:
            return .stringList
        case .downloadsWifiOnly, .tagTranslationEnabled,
             .followingAutoCheck, .imageFavoritesMasonry:
            return .boolean
        case .favoritesOpenAction, .categorySource, .downloadsConcurrency,
             .tagTranslationLastAttempt, .tagTranslationLastWifiProbe,
             .followingLastAutomaticDay:
            return .string
        }
    }

    public static var backupKeys: [PrefKey] {
        allCases.filter(\.isBackedUp)
    }

    public func validateString(_ value: String) throws {
        switch self {
        case .favoritesOpenAction:
            guard FavoriteOpenAction(rawValue: value) != nil else {
                throw PreferencesError.invalidValue(key: self, message: "无效的收藏打开方式")
            }
        case .downloadsConcurrency:
            guard let count = Int(value), (1...6).contains(count) else {
                throw PreferencesError.invalidValue(key: self, message: "无效的下载并发设置")
            }
        case .followingLastAutomaticDay:
            guard Self.isValidISODateDay(value) else {
                throw PreferencesError.invalidValue(key: self, message: "无效的自动检查日期")
            }
        default:
            break
        }
    }

    public func validateStringList(_ value: [String]) throws {
        if value.count > Self.maxListLength {
            throw PreferencesError.listTooLong(key: self, count: value.count, limit: Self.maxListLength)
        }
    }

    private static func isValidISODateDay(_ value: String) -> Bool {
        guard value.count == 10 else { return false }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day)
        else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return false }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        return roundTrip.year == year && roundTrip.month == month && roundTrip.day == day
    }
}

public protocol PreferencesStore: Sendable {
    func getString(_ key: PrefKey) async -> String?
    func setString(_ key: PrefKey, _ value: String) async throws

    func getBool(_ key: PrefKey) async -> Bool?
    func setBool(_ key: PrefKey, _ value: Bool) async throws

    func getStringList(_ key: PrefKey) async -> [String]?
    func setStringList(_ key: PrefKey, _ value: [String]) async throws

    func getJSONMap(_ key: PrefKey) async -> [String: JSONValue]?
    func setJSONMap(_ key: PrefKey, _ value: [String: JSONValue]) async throws

    func remove(_ key: PrefKey) async throws

    func exportBackup() async -> [String: JSONValue]
    func importBackup(_ values: [String: JSONValue]) async throws

    func changes(for keys: Set<PrefKey>?) async -> AsyncStream<Set<PrefKey>>
}

public extension PreferencesStore {
    func changes() async -> AsyncStream<Set<PrefKey>> {
        await changes(for: nil)
    }
}

// MARK: - Shared Validation & Backup Helpers

private enum PreferencesCodec {
    static func validateBackup(_ raw: [String: JSONValue]) throws -> [PrefKey: JSONValue] {
        var validated: [PrefKey: JSONValue] = [:]
        for (name, value) in raw {
            guard let key = PrefKey(rawValue: name), key.isBackedUp else {
                throw PreferencesError.disallowedBackupKey(name)
            }
            if value.isNull {
                continue
            }
            switch key.valueType {
            case .string:
                guard let str = value.stringValue else {
                    throw PreferencesError.typeMismatch(key: key, expected: .string)
                }
                try key.validateString(str)
                validated[key] = .string(str)
            case .jsonMap:
                guard let str = value.stringValue else {
                    throw PreferencesError.typeMismatch(key: key, expected: .jsonMap)
                }
                let parsed = try JSONValue.parse(string: str)
                guard parsed.objectValue != nil else {
                    throw PreferencesError.invalidValue(key: key, message: "JSON value must be an object")
                }
                validated[key] = .string(str)
            case .boolean:
                guard let flag = value.boolValue else {
                    throw PreferencesError.typeMismatch(key: key, expected: .boolean)
                }
                validated[key] = .bool(flag)
            case .stringList:
                guard let items = value.arrayValue else {
                    throw PreferencesError.typeMismatch(key: key, expected: .stringList)
                }
                var strings: [String] = []
                strings.reserveCapacity(items.count)
                for item in items {
                    guard let str = item.stringValue else {
                        throw PreferencesError.typeMismatch(key: key, expected: .stringList)
                    }
                    strings.append(str)
                }
                try key.validateStringList(strings)
                validated[key] = .array(strings.map { .string($0) })
            }
        }
        return validated
    }
}

private struct PreferenceObserver {
    let filter: Set<PrefKey>?
    let continuation: AsyncStream<Set<PrefKey>>.Continuation
}

// MARK: - InMemoryPreferencesStore

public actor InMemoryPreferencesStore: PreferencesStore {
    private var values: [PrefKey: JSONValue] = [:]
    private var observers: [UUID: PreferenceObserver] = [:]

    public init(initialValues: [PrefKey: JSONValue] = [:]) {
        self.values = initialValues
    }

    public func getString(_ key: PrefKey) async -> String? {
        values[key]?.stringValue
    }

    public func setString(_ key: PrefKey, _ value: String) async throws {
        guard key.valueType == .string || key.valueType == .jsonMap else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        if key.valueType == .jsonMap {
            let parsed = try JSONValue.parse(string: value)
            guard parsed.objectValue != nil else {
                throw PreferencesError.invalidValue(key: key, message: "JSON value must be an object")
            }
        } else {
            try key.validateString(value)
        }
        values[key] = .string(value)
        notify([key])
    }

    public func getBool(_ key: PrefKey) async -> Bool? {
        values[key]?.boolValue
    }

    public func setBool(_ key: PrefKey, _ value: Bool) async throws {
        guard key.valueType == .boolean else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        values[key] = .bool(value)
        notify([key])
    }

    public func getStringList(_ key: PrefKey) async -> [String]? {
        guard let array = values[key]?.arrayValue else { return nil }
        let strings = array.compactMap(\.stringValue)
        return strings.count == array.count ? strings : nil
    }

    public func setStringList(_ key: PrefKey, _ value: [String]) async throws {
        guard key.valueType == .stringList else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        try key.validateStringList(value)
        values[key] = .array(value.map { .string($0) })
        notify([key])
    }

    public func getJSONMap(_ key: PrefKey) async -> [String: JSONValue]? {
        guard let raw = values[key]?.stringValue,
              let parsed = try? JSONValue.parse(string: raw)
        else {
            return nil
        }
        return parsed.objectValue
    }

    public func setJSONMap(_ key: PrefKey, _ value: [String: JSONValue]) async throws {
        guard key.valueType == .jsonMap else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        let encoded = try JSONValue.object(value).encodeString()
        values[key] = .string(encoded)
        notify([key])
    }

    public func remove(_ key: PrefKey) async throws {
        values.removeValue(forKey: key)
        notify([key])
    }

    public func exportBackup() async -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for key in PrefKey.backupKeys {
            if let value = values[key] {
                result[key.rawValue] = value
            }
        }
        return result
    }

    public func importBackup(_ rawValues: [String: JSONValue]) async throws {
        let validated = try PreferencesCodec.validateBackup(rawValues)
        var changed: Set<PrefKey> = []
        for key in PrefKey.backupKeys {
            if let next = validated[key] {
                values[key] = next
            } else {
                values.removeValue(forKey: key)
            }
            changed.insert(key)
        }
        notify(changed)
    }

    public func changes(for keys: Set<PrefKey>?) async -> AsyncStream<Set<PrefKey>> {
        let id = UUID()
        return AsyncStream { continuation in
            observers[id] = PreferenceObserver(filter: keys, continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func notify(_ changed: Set<PrefKey>) {
        guard !changed.isEmpty else { return }
        for observer in observers.values {
            if let filter = observer.filter {
                let matched = filter.intersection(changed)
                if !matched.isEmpty {
                    observer.continuation.yield(matched)
                }
            } else {
                observer.continuation.yield(changed)
            }
        }
    }
}

// MARK: - FilePreferencesStore

public actor FilePreferencesStore: PreferencesStore {
    private let fileURL: URL
    private var values: [PrefKey: JSONValue] = [:]
    private var observers: [UUID: PreferenceObserver] = [:]
    private var loaded = false

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let parsed = try? JSONValue.parse(data: data),
              let map = parsed.objectValue
        else {
            return
        }
        var restored: [PrefKey: JSONValue] = [:]
        for (rawKey, val) in map {
            if let key = PrefKey(rawValue: rawKey) {
                restored[key] = val
            }
        }
        values = restored
    }

    private func persist() throws {
        var map: [String: JSONValue] = [:]
        for (key, value) in values {
            map[key.rawValue] = value
        }
        let data = try JSONValue.object(map).encodeData(prettyPrinted: true)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: tempURL, options: .atomic)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                #if os(Windows)
                    try FileManager.default.removeItem(at: fileURL)
                    try FileManager.default.moveItem(at: tempURL, to: fileURL)
                #else
                    _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
                #endif
            } else {
                try FileManager.default.moveItem(at: tempURL, to: fileURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw PreferencesError.ioFailure("\(error)")
        }
    }

    public func getString(_ key: PrefKey) async -> String? {
        ensureLoaded()
        return values[key]?.stringValue
    }

    public func setString(_ key: PrefKey, _ value: String) async throws {
        ensureLoaded()
        guard key.valueType == .string || key.valueType == .jsonMap else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        if key.valueType == .jsonMap {
            let parsed = try JSONValue.parse(string: value)
            guard parsed.objectValue != nil else {
                throw PreferencesError.invalidValue(key: key, message: "JSON value must be an object")
            }
        } else {
            try key.validateString(value)
        }
        let previous = values[key]
        values[key] = .string(value)
        do {
            try persist()
        } catch {
            values[key] = previous
            throw error
        }
        notify([key])
    }

    public func getBool(_ key: PrefKey) async -> Bool? {
        ensureLoaded()
        return values[key]?.boolValue
    }

    public func setBool(_ key: PrefKey, _ value: Bool) async throws {
        ensureLoaded()
        guard key.valueType == .boolean else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        let previous = values[key]
        values[key] = .bool(value)
        do {
            try persist()
        } catch {
            values[key] = previous
            throw error
        }
        notify([key])
    }

    public func getStringList(_ key: PrefKey) async -> [String]? {
        ensureLoaded()
        guard let array = values[key]?.arrayValue else { return nil }
        let strings = array.compactMap(\.stringValue)
        return strings.count == array.count ? strings : nil
    }

    public func setStringList(_ key: PrefKey, _ value: [String]) async throws {
        ensureLoaded()
        guard key.valueType == .stringList else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        try key.validateStringList(value)
        let previous = values[key]
        values[key] = .array(value.map { .string($0) })
        do {
            try persist()
        } catch {
            values[key] = previous
            throw error
        }
        notify([key])
    }

    public func getJSONMap(_ key: PrefKey) async -> [String: JSONValue]? {
        ensureLoaded()
        guard let raw = values[key]?.stringValue,
              let parsed = try? JSONValue.parse(string: raw)
        else {
            return nil
        }
        return parsed.objectValue
    }

    public func setJSONMap(_ key: PrefKey, _ value: [String: JSONValue]) async throws {
        ensureLoaded()
        guard key.valueType == .jsonMap else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        let encoded = try JSONValue.object(value).encodeString()
        let previous = values[key]
        values[key] = .string(encoded)
        do {
            try persist()
        } catch {
            values[key] = previous
            throw error
        }
        notify([key])
    }

    public func remove(_ key: PrefKey) async throws {
        ensureLoaded()
        let previous = values.removeValue(forKey: key)
        do {
            try persist()
        } catch {
            values[key] = previous
            throw error
        }
        notify([key])
    }

    public func exportBackup() async -> [String: JSONValue] {
        ensureLoaded()
        var result: [String: JSONValue] = [:]
        for key in PrefKey.backupKeys {
            if let value = values[key] {
                result[key.rawValue] = value
            }
        }
        return result
    }

    public func importBackup(_ rawValues: [String: JSONValue]) async throws {
        ensureLoaded()
        let validated = try PreferencesCodec.validateBackup(rawValues)
        let previous = values
        var changed: Set<PrefKey> = []
        for key in PrefKey.backupKeys {
            if let next = validated[key] {
                values[key] = next
            } else {
                values.removeValue(forKey: key)
            }
            changed.insert(key)
        }
        do {
            try persist()
        } catch {
            values = previous
            throw error
        }
        notify(changed)
    }

    public func changes(for keys: Set<PrefKey>?) async -> AsyncStream<Set<PrefKey>> {
        let id = UUID()
        return AsyncStream { continuation in
            observers[id] = PreferenceObserver(filter: keys, continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func notify(_ changed: Set<PrefKey>) {
        guard !changed.isEmpty else { return }
        for observer in observers.values {
            if let filter = observer.filter {
                let matched = filter.intersection(changed)
                if !matched.isEmpty {
                    observer.continuation.yield(matched)
                }
            } else {
                observer.continuation.yield(changed)
            }
        }
    }
}
