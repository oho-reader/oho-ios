import Foundation

// MARK: - Shared File Helpers

func atomicWriteFile(_ data: Data, to destination: URL) throws {
    let directory = destination.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let temp = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
    do {
        try data.write(to: temp, options: .atomic)
        if FileManager.default.fileExists(atPath: destination.path) {
            #if os(Windows)
                try FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temp, to: destination)
            #else
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
            #endif
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
}

func randomHex32() -> String {
    var rng = SystemRandomNumberGenerator()
    let hexChars: [Character] = Array("0123456789abcdef")
    var out = String()
    out.reserveCapacity(32)
    for _ in 0..<16 {
        let byte = UInt8.random(in: 0...255, using: &rng)
        out.append(hexChars[Int(byte >> 4)])
        out.append(hexChars[Int(byte & 0x0F)])
    }
    return out
}

// MARK: - Backup Entry

public struct SourceBackupEntry: Sendable, Codable, Equatable {
    public let id: String
    public let manifestJson: String
    public let script: String
    public let enabled: Bool
    public let sortOrder: Int
    public let repositoryUrl: String?
    public let settings: [String: JSONValue]
    public let state: [String: JSONValue]
    public let secrets: [String: String]
    public let cookies: [StoredCookie]

    public init(
        id: String,
        manifestJson: String,
        script: String,
        enabled: Bool = true,
        sortOrder: Int = 0,
        repositoryUrl: String? = nil,
        settings: [String: JSONValue] = [:],
        state: [String: JSONValue] = [:],
        secrets: [String: String] = [:],
        cookies: [StoredCookie] = []
    ) {
        self.id = id
        self.manifestJson = manifestJson
        self.script = script
        self.enabled = enabled
        self.sortOrder = sortOrder
        self.repositoryUrl = repositoryUrl
        self.settings = settings
        self.state = state
        self.secrets = secrets
        self.cookies = cookies
    }
}

// MARK: - SourceStateStore Adapter

/// Bridges `SourceStateStore` (string-based) onto `SourcesStoreProtocol` (JSON-based).
public struct DatabaseSourceStateStore: SourceStateStore, Sendable {
    private let store: any SourcesStoreProtocol

    public init(store: any SourcesStoreProtocol) {
        self.store = store
    }

    public func get(sourceId: String, key: String) async throws -> String? {
        let state = try await store.loadState(sourceId: sourceId)
        guard let value = state[key] else { return nil }
        if case .string(let text) = value {
            return text
        }
        return try value.encodeString()
    }

    public func set(sourceId: String, key: String, value: String) async throws {
        let jsonValue = (try? JSONValue.parse(string: value)) ?? .string(value)
        try await store.saveState(sourceId: sourceId, key: key, value: jsonValue)
    }

    public func remove(sourceId: String, key: String) async throws {
        try await store.removeState(sourceId: sourceId, key: key)
    }

    public func removeSource(sourceId: String) async throws {
        let state = try await store.loadState(sourceId: sourceId)
        for key in state.keys {
            try await store.removeState(sourceId: sourceId, key: key)
        }
    }
}

// MARK: - SourceRegistry

/// Manages installed source records, retained displays, secrets, shared filters, and validated settings.
public actor SourceRegistry {
    public static let sharedFiltersKey = "__oho.sharedFilters"

    public let sourcesStore: any SourcesStoreProtocol
    public let snapshotsStore: any ComicSnapshotsStoreProtocol
    public let secretsStore: any SourceSecretsStore

    public init(
        sourcesStore: any SourcesStoreProtocol,
        snapshotsStore: any ComicSnapshotsStoreProtocol,
        secretsStore: any SourceSecretsStore = InMemorySourceSecretsStore()
    ) {
        self.sourcesStore = sourcesStore
        self.snapshotsStore = snapshotsStore
        self.secretsStore = secretsStore
    }

    public func listSources() async throws -> [StoredSourceRecord] {
        let records = try await sourcesStore.listSources()
        return records.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder {
                return lhs.sortOrder < rhs.sortOrder
            }
            return lhs.id < rhs.id
        }
    }

    public func findSource(id: String) async throws -> StoredSourceRecord? {
        try await sourcesStore.listSources().first { $0.id == id }
    }

    public func upsertSource(_ source: StoredSourceRecord) async throws {
        try await sourcesStore.upsertSource(source)
    }

    public func setEnabled(id: String, enabled: Bool) async throws {
        try await sourcesStore.setEnabled(id: id, enabled: enabled)
    }

    public func reorderSources(ids: [String]) async throws {
        try await sourcesStore.reorderSources(ids: ids)
    }

    public func removeSource(id: String) async throws {
        try await sourcesStore.removeSource(id: id)
        try await secretsStore.removeSource(sourceId: id)
    }

    // MARK: - Displays

    public func saveDisplay(sourceId: String, display: SourceDisplay) async throws {
        try await snapshotsStore.saveDisplay(sourceId: sourceId, display: display)
    }

    public func loadDisplay(sourceId: String) async throws -> SourceDisplay? {
        try await snapshotsStore.loadDisplay(sourceId: sourceId)
    }

    public func loadAllDisplays() async throws -> [String: SourceDisplay] {
        try await snapshotsStore.loadAllDisplays()
    }

    // MARK: - State & Shared Filters

    public func loadState(sourceId: String) async throws -> [String: JSONValue] {
        try await sourcesStore.loadState(sourceId: sourceId)
    }

    public func saveState(sourceId: String, key: String, value: JSONValue) async throws {
        try await sourcesStore.saveState(sourceId: sourceId, key: key, value: value)
    }

    public func removeState(sourceId: String, key: String) async throws {
        try await sourcesStore.removeState(sourceId: sourceId, key: key)
    }

    public func loadSharedFilters(sourceId: String) async throws -> [String: JSONValue] {
        let state = try await sourcesStore.loadState(sourceId: sourceId)
        return state[Self.sharedFiltersKey]?.objectValue ?? [:]
    }

    public func saveSharedFilters(sourceId: String, filters: [String: JSONValue]) async throws {
        try await sourcesStore.saveState(sourceId: sourceId, key: Self.sharedFiltersKey, value: .object(filters))
    }

    // MARK: - Validated Settings

    public func loadSettings(sourceId: String) async throws -> [String: JSONValue] {
        let stored = try await sourcesStore.loadSettings(sourceId: sourceId)
        let secrets = try await secretsStore.exportSource(sourceId: sourceId)
        var result: [String: JSONValue] = [:]
        for item in stored {
            if item.secret {
                if let rawSecret = secrets[item.key] {
                    result[item.key] = (try? JSONValue.parse(string: rawSecret)) ?? .string(rawSecret)
                }
            } else if let raw = item.valueJson {
                result[item.key] = (try? JSONValue.parse(string: raw)) ?? .string(raw)
            }
        }
        return result
    }

    public func saveSetting(
        sourceId: String,
        key: String,
        value: JSONValue?,
        declaration: [String: JSONValue]? = nil
    ) async throws {
        let normalizedValue: JSONValue?
        let isSecret: Bool
        if let declaration {
            try Self.validateSettingValue(declaration: declaration, value: value)
            normalizedValue = try SourceConstraints.normalizeSourceSetting(declaration, value: value)
            isSecret = declaration["secret"]?.boolValue == true
        } else {
            normalizedValue = value
            let existing = try await sourcesStore.loadSettings(sourceId: sourceId).first { $0.key == key }
            isSecret = existing?.secret ?? false
        }

        if isSecret {
            if let normalizedValue, !normalizedValue.isNull {
                let encoded: String
                if case .string(let text) = normalizedValue {
                    encoded = text
                } else {
                    encoded = try normalizedValue.encodeString()
                }
                try await secretsStore.set(sourceId: sourceId, key: key, value: encoded)
                try await sourcesStore.saveSetting(sourceId: sourceId, key: key, value: nil, secret: true)
            } else {
                try await secretsStore.remove(sourceId: sourceId, key: key)
                try await sourcesStore.saveSetting(sourceId: sourceId, key: key, value: nil, secret: true)
            }
        } else {
            let storedValue = (normalizedValue?.isNull == true) ? nil : normalizedValue
            try await sourcesStore.saveSetting(sourceId: sourceId, key: key, value: storedValue, secret: false)
        }
    }

    public func applySettings(
        sourceId: String,
        values: [String: JSONValue],
        declarations: [JSONValue] = []
    ) async throws {
        var declByKey: [String: [String: JSONValue]] = [:]
        for item in declarations {
            if let obj = item.objectValue, let key = obj["key"]?.stringValue {
                declByKey[key] = obj
            }
        }
        // Validate all entries before persisting any.
        var normalized: [(key: String, value: JSONValue?, decl: [String: JSONValue]?)] = []
        for (key, value) in values {
            let decl = declByKey[key]
            if let decl {
                try Self.validateSettingValue(declaration: decl, value: value)
                let norm = try SourceConstraints.normalizeSourceSetting(decl, value: value)
                normalized.append((key, norm, decl))
            } else {
                normalized.append((key, value, nil))
            }
        }
        for entry in normalized {
            try await saveSetting(sourceId: sourceId, key: entry.key, value: entry.value, declaration: entry.decl)
        }
    }

    private static func validateSettingValue(declaration: [String: JSONValue], value: JSONValue?) throws {
        guard let value, !value.isNull else { return }
        guard let type = declaration["type"]?.stringValue else { return }
        switch type {
        case "textfield":
            guard case .string = value else {
                throw SourceException(code: "invalidData", message: "Expected string for textfield setting")
            }
        case "switch":
            guard case .bool = value else {
                throw SourceException(code: "invalidData", message: "Expected boolean for switch setting")
            }
        case "dropdown":
            guard let str = value.stringValue,
                let options = declaration["options"]?.arrayValue,
                options.contains(where: { $0.objectValue?["value"]?.stringValue == str })
            else {
                throw SourceException(code: "invalidData", message: "Invalid dropdown option value")
            }
        case "multiselect":
            guard let list = value.arrayValue else {
                throw SourceException(code: "invalidData", message: "Expected array for multiselect setting")
            }
            let allowed = Set(
                (declaration["options"]?.arrayValue ?? []).compactMap { $0.objectValue?["value"]?.stringValue }
            )
            let strings = list.compactMap(\.stringValue)
            guard strings.count == list.count,
                Set(strings).count == strings.count,
                strings.allSatisfy({ allowed.contains($0) })
            else {
                throw SourceException(code: "invalidData", message: "Invalid multiselect option values")
            }
        default:
            break
        }
    }
}

// MARK: - SourceRepository

/// Manages source script files, isolated per-source cookie jars, live `SourceInstance`s,
/// installation validation, actions, registration WebViews, and source backup/restore.
public actor SourceRepository {
    public static let maxScriptBytes = SourceManifest.maxScriptBytes
    private static let scriptNamePattern = #"^[a-f0-9]{32}\.js$"#

    public let rootDirectory: URL
    public let scriptsDirectory: URL
    public let cookiesDirectory: URL
    public let registry: SourceRegistry
    public let runtimeFactory: any JSRuntimeFactory
    public let httpTransport: any HTTPTransport
    public let htmlEngine: any HTMLQueryEngine
    public let imageService: (any ImageHostService)?
    public let webViewService: (any SourceWebViewService)?
    public let log: AppLog?

    private var instances: [String: SourceInstance] = [:]
    private var loadingTasks: [String: Task<SourceInstance, Error>] = [:]
    private var cookieJars: [String: CookieJar] = [:]
    private var initialized = false

    public init(
        rootDirectory: URL,
        registry: SourceRegistry,
        runtimeFactory: any JSRuntimeFactory,
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        htmlEngine: any HTMLQueryEngine = BasicHTMLQueryEngine(),
        imageService: (any ImageHostService)? = nil,
        webViewService: (any SourceWebViewService)? = nil,
        log: AppLog? = nil
    ) {
        self.rootDirectory = rootDirectory
        self.scriptsDirectory = rootDirectory.appendingPathComponent("scripts", isDirectory: true)
        self.cookiesDirectory = rootDirectory.appendingPathComponent("cookies", isDirectory: true)
        self.registry = registry
        self.runtimeFactory = runtimeFactory
        self.httpTransport = httpTransport
        self.htmlEngine = htmlEngine
        self.imageService = imageService
        self.webViewService = webViewService
        self.log = log
    }

    public func initialize() async throws {
        guard !initialized else { return }
        try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cookiesDirectory, withIntermediateDirectories: true)
        initialized = true
    }

    public func listInstalled() async throws -> [InstalledSource] {
        try await initialize()
        let records = try await registry.listSources()
        var result: [InstalledSource] = []
        result.reserveCapacity(records.count)
        for record in records {
            let manifest: SourceManifest
            if let parsed = try? JSONValue.parse(string: record.manifestJson),
                let obj = parsed.objectValue
            {
                manifest = SourceManifest(obj)
            } else {
                result.append(
                    InstalledSource(
                        SourceManifest(["id": .string(record.id), "name": .string(record.id), "version": .string("")]),
                        enabled: record.enabled,
                        error: "Corrupted manifest"
                    )
                )
                continue
            }
            let scriptURL = scriptsDirectory.appendingPathComponent(record.scriptName)
            let error: String? =
                FileManager.default.fileExists(atPath: scriptURL.path)
                ? nil
                : "Script file missing"
            result.append(
                InstalledSource(
                    manifest,
                    enabled: record.enabled,
                    error: error,
                    repositoryUrl: record.repositoryUrl
                )
            )
        }
        return result
    }

    public func load(sourceId: String) async throws -> SourceInstance {
        try await initialize()
        if let existing = instances[sourceId] {
            if await !existing.isClosed {
                return existing
            }
            instances.removeValue(forKey: sourceId)
        }
        if let inFlight = loadingTasks[sourceId] {
            return try await inFlight.value
        }

        let task = Task<SourceInstance, Error> {
            guard let record = try await registry.findSource(id: sourceId) else {
                throw SourceException(code: "notFound", message: "Source not installed: \(sourceId)")
            }
            guard record.enabled else {
                throw SourceException(code: "disabled", message: "Source is disabled: \(sourceId)")
            }
            guard let manifestObj = (try? JSONValue.parse(string: record.manifestJson))?.objectValue else {
                throw SourceException(code: "invalidManifest", message: "Corrupted manifest for \(sourceId)")
            }
            let manifest = SourceManifest(manifestObj)
            let scriptURL = try validatedScriptURL(name: record.scriptName)
            guard let scriptData = try? Data(contentsOf: scriptURL),
                let script = String(data: scriptData, encoding: .utf8)
            else {
                throw SourceException(code: "notFound", message: "Script missing for \(sourceId)")
            }

            let jar = cookieJar(for: sourceId)
            let host = makeHost(sourceId: sourceId, cookieJar: jar)
            let instance = try await SourceInstance.load(
                manifest: manifest,
                script: script,
                runtimeFactory: runtimeFactory,
                host: host,
                budget: host.budget
            )
            try await registry.saveDisplay(sourceId: sourceId, display: instance.descriptor.display)
            return instance
        }
        loadingTasks[sourceId] = task
        defer { loadingTasks.removeValue(forKey: sourceId) }
        let instance = try await task.value
        instances[sourceId] = instance
        return instance
    }

    // MARK: - Shared Filters (`filterScope == "source"`)

    /// Whether `sourceId` declares `filterScope: "source"` (sharing filter values across Search, Explore, and Category).
    public func sharesFilters(sourceId: String) async -> Bool {
        guard let instance = try? await load(sourceId: sourceId) else { return false }
        return instance.descriptor.filterScope == "source"
    }

    /// Returns shared filter values normalized against `groups` when `filterScope == "source"`, or `nil` for page-scoped sources.
    public func sharedFilters(sourceId: String, groups: [SearchFilter]) async -> [String: JSONValue]? {
        guard await sharesFilters(sourceId: sourceId) else { return nil }
        let stored = (try? await registry.loadSharedFilters(sourceId: sourceId)) ?? [:]
        return normalizeFilterValues(stored, for: groups)
    }

    /// Merges and persists shared filter values when `filterScope == "source"`.
    /// Returns `true` if persisted as shared filters, `false` if the caller should use page-scoped preferences.
    @discardableResult
    public func saveSharedFilters(
        sourceId: String,
        groups: [SearchFilter],
        values: [String: JSONValue]
    ) async -> Bool {
        guard await sharesFilters(sourceId: sourceId) else { return false }
        var next = (try? await registry.loadSharedFilters(sourceId: sourceId)) ?? [:]
        if groups.isEmpty {
            for (key, value) in values {
                next[key] = value
            }
        } else {
            for group in groups where group.enabled {
                if let value = values[group.key], !value.isNull {
                    next[group.key] = value
                } else if let def = group.defaultValue, !def.isNull {
                    next[group.key] = def
                } else {
                    next.removeValue(forKey: group.key)
                }
            }
        }
        try? await registry.saveSharedFilters(sourceId: sourceId, filters: next)
        return true
    }

    @discardableResult
    public func install(
        scriptData: Data,
        replaceExisting: Bool = true,
        repositoryUrl: String? = nil
    ) async throws -> SourceManifest {
        try await initialize()
        guard scriptData.count <= Self.maxScriptBytes else {
            throw SourceException(code: "invalidManifest", message: "Script exceeds 2 MiB limit")
        }
        guard let script = String(data: scriptData, encoding: .utf8) else {
            throw SourceException(code: "invalidManifest", message: "Script must be valid UTF-8")
        }
        let manifest = try SourceManifest.parse(script)
        let existingRecords = try await registry.listSources()
        let existing = existingRecords.first { $0.id == manifest.id }
        if existing != nil && !replaceExisting {
            throw SourceException(code: "alreadyInstalled", message: "Source already installed: \(manifest.id)")
        }

        // Validate via a disposable runtime before persisting script or metadata.
        let tempHost = makeHost(sourceId: manifest.id, cookieJar: CookieJar())
        let probe = try await SourceInstance.load(
            manifest: manifest,
            script: script,
            runtimeFactory: runtimeFactory,
            host: tempHost
        )
        let descriptor = probe.descriptor
        await probe.close()

        let scriptName = "\(randomHex32()).js"
        let scriptURL = scriptsDirectory.appendingPathComponent(scriptName)
        try atomicWriteFile(scriptData, to: scriptURL)

        let manifestJson = try JSONValue.object(manifest.json).encodeString()
        let sortOrder = existing?.sortOrder ?? ((existingRecords.map(\.sortOrder).max() ?? -1) + 1)
        let enabled = existing?.enabled ?? true
        let record = StoredSourceRecord(
            id: manifest.id,
            manifestJson: manifestJson,
            scriptName: scriptName,
            enabled: enabled,
            sortOrder: sortOrder,
            repositoryUrl: repositoryUrl
        )

        do {
            try await registry.upsertSource(record)
            try await registry.saveDisplay(sourceId: manifest.id, display: descriptor.display)
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            throw error
        }

        if let oldInstance = instances.removeValue(forKey: manifest.id) {
            await oldInstance.close()
        }
        if let oldScriptName = existing?.scriptName,
            oldScriptName != scriptName,
            let oldURL = try? validatedScriptURL(name: oldScriptName)
        {
            try? FileManager.default.removeItem(at: oldURL)
        }

        await log?.info(
            tag: "Source", message: "Installed source \(manifest.id) v\(manifest.version)", sourceId: manifest.id)
        return manifest
    }

    public func setEnabled(sourceId: String, enabled: Bool) async throws {
        try await initialize()
        try await registry.setEnabled(id: sourceId, enabled: enabled)
        if !enabled, let instance = instances.removeValue(forKey: sourceId) {
            await instance.close()
        }
    }

    public func remove(sourceId: String) async throws {
        try await initialize()
        let existing = try await registry.findSource(id: sourceId)
        if let instance = instances.removeValue(forKey: sourceId) {
            await instance.close()
        }
        if let jar = cookieJars.removeValue(forKey: sourceId) {
            await jar.clear()
        }
        let cookieFile = cookieFileURL(for: sourceId)
        try? FileManager.default.removeItem(at: cookieFile)
        if let scriptName = existing?.scriptName,
            let scriptURL = try? validatedScriptURL(name: scriptName)
        {
            try? FileManager.default.removeItem(at: scriptURL)
        }
        try await registry.removeSource(id: sourceId)
        await log?.info(tag: "Source", message: "Removed source \(sourceId)", sourceId: sourceId)
    }

    public func reorder(ids: [String]) async throws {
        try await initialize()
        try await registry.reorderSources(ids: ids)
    }

    public func settings(sourceId: String) async throws -> [String: JSONValue] {
        try await initialize()
        var values = try await registry.loadSettings(sourceId: sourceId)
        let declarations = (try? await settingDeclarations(sourceId: sourceId)) ?? []
        for decl in declarations {
            guard let key = decl["key"]?.stringValue,
                values[key] == nil || values[key]?.isNull == true,
                let defaultValue = decl["default"],
                !defaultValue.isNull
            else {
                continue
            }
            values[key] = defaultValue
        }
        return values
    }

    public func settingDeclarations(sourceId: String) async throws -> [[String: JSONValue]] {
        try await initialize()
        let instance: SourceInstance
        if let existing = instances[sourceId], await !existing.isClosed {
            instance = existing
        } else {
            instances.removeValue(forKey: sourceId)
            guard let record = try await registry.findSource(id: sourceId), record.enabled else {
                return []
            }
            instance = try await load(sourceId: sourceId)
        }
        if await instance.supports(.getSettings) {
            let live = try await instance.getSettings().compactMap(\.objectValue)
            if !live.isEmpty {
                return live
            }
        }
        return instance.descriptor.settings.compactMap(\.objectValue)
    }

    private func defaultSettingValue(sourceId: String, key: String) -> JSONValue? {
        guard let declarations = instances[sourceId]?.descriptor.settings else { return nil }
        for raw in declarations {
            guard let obj = raw.objectValue, obj["key"]?.stringValue == key else { continue }
            if let def = obj["default"], !def.isNull {
                return def
            }
            return nil
        }
        return nil
    }

    public func setSetting(sourceId: String, key: String, value: JSONValue?) async throws {
        try await initialize()
        let declarations = (try? await settingDeclarations(sourceId: sourceId)) ?? []
        let decl = declarations.first { $0["key"]?.stringValue == key }
        try await registry.saveSetting(sourceId: sourceId, key: key, value: value, declaration: decl)
        if let instance = instances[sourceId], await instance.supports(.onSettingChanged) {
            _ = try await instance.onSettingChanged(key: key, value: value ?? .null)
        }
    }

    public func applySettings(sourceId: String, values: [String: JSONValue]) async throws {
        try await initialize()
        let declarations = ((try? await settingDeclarations(sourceId: sourceId)) ?? []).map { JSONValue.object($0) }
        try await registry.applySettings(sourceId: sourceId, values: values, declarations: declarations)
        if let instance = instances[sourceId], await instance.supports(.onSettingChanged) {
            for (key, value) in values {
                _ = try await instance.onSettingChanged(key: key, value: value)
            }
        }
    }

    public func runAction(sourceId: String, key: String, values: [String: JSONValue] = [:]) async throws -> JSONValue {
        let instance = try await load(sourceId: sourceId)
        return try await instance.onAction(key: key, values: values)
    }

    public func openRegistration(sourceId: String, url: String) async throws -> WebViewOpenResult {
        guard let webViewService else {
            throw SourceException(code: "unsupported", message: "WebView service is not available")
        }
        try SourceConstraints.validateSourceUrl(.string(url))
        let result = try await webViewService.open(
            sourceId: sourceId,
            options: WebViewOpenOptions(url: url)
        )
        if !result.cookies.isEmpty {
            let jar = cookieJar(for: sourceId)
            await jar.importCookies(result.cookies)
        }
        return result
    }

    public func exportBackups() async throws -> [SourceBackupEntry] {
        try await initialize()
        let records = try await registry.listSources()
        var entries: [SourceBackupEntry] = []
        entries.reserveCapacity(records.count)
        for record in records {
            let scriptURL = try validatedScriptURL(name: record.scriptName)
            let scriptData = (try? Data(contentsOf: scriptURL)) ?? Data()
            let script = String(data: scriptData, encoding: .utf8) ?? ""
            let settings = try await registry.loadSettings(sourceId: record.id)
            let state = try await registry.loadState(sourceId: record.id)
            let secrets = try await registry.secretsStore.exportSource(sourceId: record.id)
            let cookies = await cookieJar(for: record.id).exportCookies()
            entries.append(
                SourceBackupEntry(
                    id: record.id,
                    manifestJson: record.manifestJson,
                    script: script,
                    enabled: record.enabled,
                    sortOrder: record.sortOrder,
                    repositoryUrl: record.repositoryUrl,
                    settings: settings,
                    state: state,
                    secrets: secrets,
                    cookies: cookies
                )
            )
        }
        return entries
    }

    public func restoreBackups(_ entries: [SourceBackupEntry], mode: BackupRestoreMode) async throws {
        try await initialize()
        if mode == .overwrite {
            let current = try await registry.listSources()
            for record in current {
                try await remove(sourceId: record.id)
            }
        }
        for entry in entries {
            guard let scriptData = entry.script.data(using: .utf8),
                scriptData.count <= Self.maxScriptBytes
            else {
                throw SourceException(code: "invalidManifest", message: "Invalid backup script for \(entry.id)")
            }
            let manifest = try SourceManifest.parse(entry.script)
            let existing = try await registry.findSource(id: entry.id)
            let scriptName = "\(randomHex32()).js"
            let scriptURL = scriptsDirectory.appendingPathComponent(scriptName)
            try atomicWriteFile(scriptData, to: scriptURL)

            let manifestJson = (try? JSONValue.object(manifest.json).encodeString()) ?? entry.manifestJson
            let record = StoredSourceRecord(
                id: entry.id,
                manifestJson: manifestJson,
                scriptName: scriptName,
                enabled: entry.enabled,
                sortOrder: entry.sortOrder,
                repositoryUrl: entry.repositoryUrl
            )
            try await registry.upsertSource(record)
            if let oldName = existing?.scriptName,
                oldName != scriptName,
                let oldURL = try? validatedScriptURL(name: oldName)
            {
                try? FileManager.default.removeItem(at: oldURL)
            }
            if let instance = instances.removeValue(forKey: entry.id) {
                await instance.close()
            }
            for (key, value) in entry.settings {
                let isSecret = entry.secrets[key] != nil
                if !isSecret {
                    try await registry.sourcesStore.saveSetting(
                        sourceId: entry.id,
                        key: key,
                        value: value,
                        secret: false
                    )
                }
            }
            for (key, value) in entry.secrets {
                try await registry.secretsStore.set(sourceId: entry.id, key: key, value: value)
                try await registry.sourcesStore.saveSetting(sourceId: entry.id, key: key, value: nil, secret: true)
            }
            for (key, value) in entry.state {
                try await registry.saveState(sourceId: entry.id, key: key, value: value)
            }
            if !entry.cookies.isEmpty {
                let jar = cookieJar(for: entry.id)
                await jar.importCookies(entry.cookies)
            }
        }
    }

    public func close() async {
        let active = Array(instances.values)
        instances.removeAll()
        for instance in active {
            await instance.close()
        }
    }

    // MARK: - Internal Helpers

    private func validatedScriptURL(name: String) throws -> URL {
        guard SourceConstraints.matchesRegex(name, pattern: Self.scriptNamePattern) else {
            throw SourceException(code: "invalidManifest", message: "Invalid script filename: \(name)")
        }
        return scriptsDirectory.appendingPathComponent(name)
    }

    private func cookieFileURL(for sourceId: String) -> URL {
        let digest = SHA256.hash(Data(sourceId.utf8))
        let safeName = (try? CryptoEncoding.decode(digest, encoding: .hex)) ?? sourceId
        return cookiesDirectory.appendingPathComponent("\(safeName).json")
    }

    private func cookieJar(for sourceId: String) -> CookieJar {
        if let existing = cookieJars[sourceId] {
            return existing
        }
        let jar = CookieJar(fileURL: cookieFileURL(for: sourceId))
        cookieJars[sourceId] = jar
        return jar
    }

    private func makeHost(sourceId: String, cookieJar: CookieJar) -> SourceHost {
        let httpClient = SourceHTTPClient(transport: httpTransport, cookieJar: cookieJar)
        let htmlService = CachedHTMLQueryService(engine: htmlEngine)
        let stateStore = DatabaseSourceStateStore(store: registry.sourcesStore)
        let registryRef = registry
        let logRef = log
        return SourceHost(
            sourceId: sourceId,
            httpClient: httpClient,
            htmlService: htmlService,
            cookieJar: cookieJar,
            secretsStore: registry.secretsStore,
            stateStore: stateStore,
            imageService: imageService,
            webViewService: webViewService,
            log: logRef,
            settingsReader: { [weak self] key in
                let all = try await registryRef.loadSettings(sourceId: sourceId)
                if let saved = all[key], !saved.isNull {
                    return saved
                }
                return await self?.defaultSettingValue(sourceId: sourceId, key: key)
            },
            logHandler: { message, fields in
                let stringFields = fields.mapValues { value -> String in
                    if case .string(let text) = value { return text }
                    return (try? value.encodeString()) ?? ""
                }
                await logRef?.info(tag: "SourceJS", message: message, sourceId: sourceId, fields: stringFields)
            }
        )
    }
}
