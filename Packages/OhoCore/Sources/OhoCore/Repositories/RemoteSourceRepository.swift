import Foundation

public struct RemoteSourceCatalogClient: Sendable {
    public let httpTransport: any HTTPTransport

    public init(httpTransport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.httpTransport = httpTransport
    }

    public func fetchIndex(urlString: String) async throws -> RemoteSourceIndex {
        let url = try RemoteSourceValidation.validateRepositoryIndexURL(urlString)
        let data = try await downloadBytes(url: url, maxBytes: RemoteSourceIndex.maxIndexBytes)
        return try Self.parseIndex(url: url, data: data)
    }

    public func downloadSource(entry: RemoteSourceEntry) async throws -> (scriptData: Data, manifest: SourceManifest) {
        guard entry.isCompatible else {
            throw SourceException(code: "incompatibleApi", message: "该漫画源需要更新 App 后安装")
        }
        let indexURL = try RemoteSourceValidation.validateRepositoryIndexURL(entry.repositoryUrl)
        let scriptURL = try RemoteSourceValidation.resolveRemoteScriptURL(indexURL: indexURL, relativePath: entry.path)
        let data = try await downloadBytes(url: scriptURL, maxBytes: SourceManifest.maxScriptBytes)
        guard data.count == entry.size else {
            throw SourceException(code: "integrityFailed", message: "漫画源脚本大小与索引不匹配")
        }
        let digest = try CryptoEncoding.decode(SHA256.hash(data), encoding: .hex).lowercased()
        guard digest == entry.sha256 else {
            throw SourceException(code: "integrityFailed", message: "漫画源脚本 SHA-256 校验失败")
        }
        guard let script = String(data: data, encoding: .utf8) else {
            throw SourceException(code: "invalidManifest", message: "漫画源脚本不是有效的 UTF-8 文本")
        }
        let manifest = try SourceManifest.parse(script)
        guard manifest.id == entry.id,
            manifest.name == entry.name,
            manifest.version == entry.version,
            manifest.apiVersionValue == entry.apiVersion
        else {
            throw SourceException(code: "integrityFailed", message: "漫画源脚本头部信息与仓库索引不一致")
        }
        return (data, manifest)
    }

    private func downloadBytes(url: URL, maxBytes: Int) async throws -> Data {
        var current = url
        for _ in 0..<6 {
            _ = try RemoteSourceValidation.validateRepositoryIndexURL(current.absoluteString)
            let request = HTTPRequestOptions(
                url: current,
                method: "GET",
                headers: ["User-Agent": "Oho"],
                timeoutSeconds: 25,
                maxResponseBytes: maxBytes
            )
            let response = try await httpTransport.send(request)
            if (300...399).contains(response.statusCode),
                let location = response.headerValues(for: "location").first,
                !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let nextURL = URL(string: location, relativeTo: current)?.absoluteURL
            {
                current = nextURL
                continue
            }
            guard response.statusCode == 200 else {
                throw SourceException(
                    code: "requestFailed",
                    message: "HTTP \(response.statusCode)",
                    httpStatus: response.statusCode
                )
            }
            guard response.body.count <= maxBytes else {
                throw SourceException(code: "invalidManifest", message: "远程文件超过大小限制")
            }
            return response.body
        }
        throw SourceException(code: "requestFailed", message: "重定向次数过多")
    }

    public static func parseIndex(url: URL, data: Data) throws -> RemoteSourceIndex {
        let parsed: JSONValue
        do {
            parsed = try JSONValue.parse(data: data)
        } catch {
            throw SourceException(code: "invalidIndex", message: "仓库索引不是有效的 JSON")
        }
        guard let root = parsed.objectValue else {
            throw SourceException(code: "invalidIndex", message: "仓库索引根节点必须是 JSON 对象")
        }
        guard let formatVersion = root["formatVersion"]?.intValue,
            formatVersion == RemoteSourceIndex.supportedFormatVersion
        else {
            throw SourceException(code: "incompatibleIndex", message: "不支持的仓库索引格式版本")
        }
        let name = try requireString(root["name"], field: "name", maxLen: 256)
        let description = try optionalString(root["description"], field: "description", maxLen: 2048)
        let homepage = try optionalString(root["homepage"], field: "homepage", maxLen: 2048)
        guard let rawSources = root["sources"]?.arrayValue, rawSources.count <= 1000 else {
            throw SourceException(code: "invalidIndex", message: "仓库索引中的 sources 字段无效")
        }

        var seenIds = Set<String>()
        var entries: [RemoteSourceEntry] = []
        entries.reserveCapacity(rawSources.count)
        let repoUrl = url.absoluteString

        for item in rawSources {
            guard let obj = item.objectValue else {
                throw SourceException(code: "invalidIndex", message: "仓库索引包含无效的漫画源条目")
            }
            let id = try requireString(obj["id"], field: "id", maxLen: 128)
            if id == "local"
                || !SourceConstraints.matchesRegex(id, pattern: #"^[a-z][a-z0-9]*(?:[._-][a-z0-9]+)*$"#)
            {
                throw SourceException(code: "invalidIndex", message: "无效的漫画源 ID: \(id)")
            }
            guard seenIds.insert(id).inserted else {
                throw SourceException(code: "invalidIndex", message: "仓库索引包含重复的漫画源 ID: \(id)")
            }
            let entryName = try requireString(obj["name"], field: "name", maxLen: 256)
            let version = try requireString(obj["version"], field: "version", maxLen: 128)
            guard let apiVersion = obj["apiVersion"]?.intValue, apiVersion >= 1 else {
                throw SourceException(code: "invalidIndex", message: "无效的 apiVersion")
            }
            let path = try requireString(obj["path"], field: "path", maxLen: 1024)
            _ = try RemoteSourceValidation.resolveRemoteScriptURL(indexURL: url, relativePath: path)
            guard let size = obj["size"]?.intValue, size > 0, size <= SourceManifest.maxScriptBytes else {
                throw SourceException(code: "invalidIndex", message: "无效的脚本大小")
            }
            let sha256 = try requireString(obj["sha256"], field: "sha256", maxLen: 64)
            guard SourceConstraints.matchesRegex(sha256, pattern: #"^[a-f0-9]{64}$"#) else {
                throw SourceException(code: "invalidIndex", message: "无效的 SHA-256 校验值")
            }
            entries.append(
                RemoteSourceEntry(
                    repositoryUrl: repoUrl,
                    id: id,
                    name: entryName,
                    version: version,
                    apiVersion: apiVersion,
                    description: try optionalString(obj["description"], field: "description", maxLen: 2048),
                    author: try optionalString(obj["author"], field: "author", maxLen: 256),
                    path: path,
                    size: size,
                    sha256: sha256
                )
            )
        }

        return RemoteSourceIndex(
            formatVersion: formatVersion,
            url: repoUrl,
            name: name,
            description: description,
            homepage: homepage,
            sources: entries
        )
    }

    private static func requireString(_ value: JSONValue?, field: String, maxLen: Int) throws -> String {
        guard let str = value?.stringValue else {
            throw SourceException(code: "invalidIndex", message: "索引缺少或包含无效字段: \(field)")
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLen else {
            throw SourceException(code: "invalidIndex", message: "索引缺少或包含无效字段: \(field)")
        }
        return trimmed
    }

    private static func optionalString(_ value: JSONValue?, field: String, maxLen: Int) throws -> String? {
        guard let value, !value.isNull else { return nil }
        guard let str = value.stringValue, str.count <= maxLen else {
            throw SourceException(code: "invalidIndex", message: "索引字段无效: \(field)")
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public actor RemoteSourceRepository {
    public let store: any SourceRepositoriesStoreProtocol
    public let sourceRepository: SourceRepository
    public let client: RemoteSourceCatalogClient
    public let log: AppLog?

    private var repositories: [SourceRepositoryConfig] = []
    private var indexes: [String: RemoteSourceIndex] = [:]
    private var errors: [String: String] = [:]
    private var initialized = false

    public init(
        store: any SourceRepositoriesStoreProtocol,
        sourceRepository: SourceRepository,
        client: RemoteSourceCatalogClient = RemoteSourceCatalogClient(),
        log: AppLog? = nil
    ) {
        self.store = store
        self.sourceRepository = sourceRepository
        self.client = client
        self.log = log
    }

    public func initialize() async throws {
        guard !initialized else { return }
        repositories = try await store.listRepositories()
        initialized = true
    }

    public func listRepositories() async throws -> [SourceRepositoryConfig] {
        try await initialize()
        return repositories
    }

    public func cachedIndexes() -> [String: RemoteSourceIndex] {
        indexes
    }

    public func cachedErrors() -> [String: String] {
        errors
    }

    public func previewRepository(urlString: String) async throws -> RemoteSourceIndex {
        try await client.fetchIndex(urlString: urlString)
    }

    public func addRepository(_ index: RemoteSourceIndex) async throws {
        try await initialize()
        let existing = repositories.first { $0.url == index.url }
        let config = SourceRepositoryConfig(
            url: index.url,
            name: index.name,
            description: index.description,
            homepage: index.homepage,
            addedAt: existing?.addedAt ?? Int64(Date().timeIntervalSince1970 * 1000)
        )
        try await store.saveRepository(config)
        if let idx = repositories.firstIndex(where: { $0.url == index.url }) {
            repositories[idx] = config
        } else {
            repositories.append(config)
        }
        indexes[index.url] = index
        errors.removeValue(forKey: index.url)
        await log?.info(tag: "source", message: "Added source repository \(config.name)")
    }

    public func removeRepository(url: String) async throws {
        try await initialize()
        try await store.removeRepository(url: url)
        repositories.removeAll { $0.url == url }
        indexes.removeValue(forKey: url)
        errors.removeValue(forKey: url)
        await log?.info(tag: "source", message: "Removed source repository \(url)")
    }

    public func refresh(url: String) async {
        try? await initialize()
        do {
            let index = try await client.fetchIndex(urlString: url)
            indexes[url] = index
            errors.removeValue(forKey: url)
            if let idx = repositories.firstIndex(where: { $0.url == url }) {
                let updated = SourceRepositoryConfig(
                    url: url,
                    name: index.name,
                    description: index.description,
                    homepage: index.homepage,
                    addedAt: repositories[idx].addedAt
                )
                repositories[idx] = updated
                try? await store.saveRepository(updated)
            }
        } catch {
            errors[url] = "\(error)"
            await log?.error(
                tag: "source",
                message: "Refresh source repository failed",
                fields: ["url": url],
                error: "\(error)"
            )
        }
    }

    public func refreshAll() async {
        try? await initialize()
        let urls = repositories.map(\.url)
        for url in urls {
            await refresh(url: url)
        }
    }

    /// Returns updatable entries matched strictly against each installed source's
    /// recorded origin repository URL.
    public func availableUpdates() async -> [String: RemoteSourceEntry] {
        guard let installed = try? await sourceRepository.listInstalled() else {
            return [:]
        }
        var updates: [String: RemoteSourceEntry] = [:]
        for source in installed {
            guard let origin = source.repositoryUrl, let index = indexes[origin] else {
                continue
            }
            if let entry = index.sources.first(where: {
                $0.id == source.manifest.id
                    && $0.isCompatible
                    && RemoteSourceValidation.isNewerVersion($0.version, than: source.manifest.version)
            }) {
                updates[source.manifest.id] = entry
            }
        }
        return updates
    }

    public func status(of entry: RemoteSourceEntry, installed: [InstalledSource]) -> RemoteSourceStatus {
        guard entry.isCompatible else { return .incompatible }
        guard let current = installed.first(where: { $0.manifest.id == entry.id }) else {
            return .notInstalled
        }
        if RemoteSourceValidation.isNewerVersion(entry.version, than: current.manifest.version) {
            return .updatable
        }
        return .installed
    }

    public func isSameOriginUpdate(_ entry: RemoteSourceEntry, installed: [InstalledSource]) -> Bool {
        guard entry.isCompatible,
            let current = installed.first(where: { $0.manifest.id == entry.id })
        else {
            return false
        }
        return current.repositoryUrl == entry.repositoryUrl
            && RemoteSourceValidation.isNewerVersion(entry.version, than: current.manifest.version)
    }

    @discardableResult
    public func install(entry: RemoteSourceEntry, replaceExisting: Bool) async throws -> SourceManifest {
        let downloaded = try await client.downloadSource(entry: entry)
        return try await sourceRepository.install(
            scriptData: downloaded.scriptData,
            replaceExisting: replaceExisting,
            repositoryUrl: entry.repositoryUrl
        )
    }

    public func updateSource(sourceId: String) async throws {
        let updates = await availableUpdates()
        guard let entry = updates[sourceId] else { return }
        _ = try await install(entry: entry, replaceExisting: true)
    }

    @discardableResult
    public func updateAll() async throws -> Int {
        let updates = await availableUpdates()
        var count = 0
        for entry in updates.values {
            _ = try await install(entry: entry, replaceExisting: true)
            count += 1
        }
        return count
    }

    public func exportBackups() async throws -> [SourceRepositoryConfig] {
        try await initialize()
        return repositories
    }

    public func restoreBackups(_ backups: [SourceRepositoryConfig], mode: BackupRestoreMode) async throws {
        try await initialize()
        var seen = Set<String>()
        var validated: [SourceRepositoryConfig] = []
        for item in backups {
            let normalized = try SourceRepositoryConfig.fromJSON(item.toJSON())
            guard seen.insert(normalized.url).inserted else {
                throw SourceException(code: "invalidIndex", message: "备份包含重复漫画源仓库")
            }
            validated.append(normalized)
        }
        guard validated.count <= 200 else {
            throw SourceException(code: "invalidIndex", message: "无效的漫画源仓库备份")
        }
        if mode == .overwrite {
            try await store.replaceAllRepositories(validated)
            repositories = validated
            let validUrls = Set(validated.map(\.url))
            indexes = indexes.filter { validUrls.contains($0.key) }
            errors = errors.filter { validUrls.contains($0.key) }
        } else {
            var existingUrls = Set(repositories.map(\.url))
            for item in validated where existingUrls.insert(item.url).inserted {
                try await store.saveRepository(item)
                repositories.append(item)
            }
        }
    }
}
