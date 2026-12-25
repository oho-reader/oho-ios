import Foundation

// MARK: - Backup Types

public enum BackupKind: String, Sendable, Codable, Equatable, Hashable {
    case app
    case favorites

    public var fileExtension: String {
        switch self {
        case .app: return "ohobackup"
        case .favorites: return "ohofavorites"
        }
    }
}

public struct BackupSummary: Sendable, Codable, Equatable, Hashable {
    public let kind: BackupKind
    public let exportedAt: Date
    public let comics: Int
    public let lists: Int
    public let imageFavorites: Int
    public let sources: Int
    public let history: Int
    public let readLater: Int
    public let following: Int
    public let settings: Int

    public init(
        kind: BackupKind,
        exportedAt: Date,
        comics: Int,
        lists: Int,
        imageFavorites: Int,
        sources: Int,
        history: Int,
        readLater: Int,
        following: Int,
        settings: Int
    ) {
        self.kind = kind
        self.exportedAt = exportedAt
        self.comics = comics
        self.lists = lists
        self.imageFavorites = imageFavorites
        self.sources = sources
        self.history = history
        self.readLater = readLater
        self.following = following
        self.settings = settings
    }
}

public enum BackupError: Error, Sendable, Equatable, CustomStringConvertible {
    case archiveTooLarge(limitBytes: Int, actualBytes: Int)
    case missingPassword
    case invalidArchive(String)
    case unsupportedVersion(Int)

    public var description: String {
        switch self {
        case .archiveTooLarge(let limit, let actual):
            return "Backup size \(actual) exceeds limit \(limit)"
        case .missingPassword:
            return "Password is required for encrypted backup"
        case .invalidArchive(let message):
            return "Invalid backup archive: \(message)"
        case .unsupportedVersion(let version):
            return "Unsupported backup format version: \(version)"
        }
    }
}

private struct BackupEnvelope: Sendable, Codable {
    static let currentFormatVersion = 1

    let formatVersion: Int
    let kind: BackupKind
    let exportedAt: Date
    let database: DatabaseBackupPayload
    let preferences: [String: JSONValue]
    let sources: [SourceBackupEntry]
    let sourceRepositories: [SourceRepositoryConfig]

    init(
        formatVersion: Int,
        kind: BackupKind,
        exportedAt: Date,
        database: DatabaseBackupPayload,
        preferences: [String: JSONValue],
        sources: [SourceBackupEntry],
        sourceRepositories: [SourceRepositoryConfig] = []
    ) {
        self.formatVersion = formatVersion
        self.kind = kind
        self.exportedAt = exportedAt
        self.database = database
        self.preferences = preferences
        self.sources = sources
        self.sourceRepositories = sourceRepositories
    }

    enum CodingKeys: String, CodingKey {
        case formatVersion, kind, exportedAt, database, preferences, sources, sourceRepositories
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decode(Int.self, forKey: .formatVersion)
        kind = try c.decode(BackupKind.self, forKey: .kind)
        exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        database = try c.decode(DatabaseBackupPayload.self, forKey: .database)
        preferences = try c.decode([String: JSONValue].self, forKey: .preferences)
        sources = try c.decode([SourceBackupEntry].self, forKey: .sources)
        sourceRepositories = try c.decodeIfPresent([SourceRepositoryConfig].self, forKey: .sourceRepositories) ?? []
    }

    func makeSummary() -> BackupSummary {
        BackupSummary(
            kind: kind,
            exportedAt: exportedAt,
            comics: database.favoriteComics.count,
            lists: database.favoriteLists.count,
            imageFavorites: database.imageFavorites.count,
            sources: sources.isEmpty ? database.sources.count : sources.count,
            history: database.history.count,
            readLater: database.readLater.count,
            following: database.following.count,
            settings: preferences.count
        )
    }
}

// MARK: - BackupRepository

/// Exports, inspects, and restores `.ohobackup` (encrypted ZIP) and `.ohofavorites` (plain ZIP) archives.
public actor BackupRepository {
    public static let maxArchiveBytes = 32 * 1024 * 1024
    public static let manifestEntryPath = "backup.json"

    public let backupStore: any BackupStoreProtocol
    public let preferencesStore: any PreferencesStore
    public let sourceRepository: SourceRepository?
    public let remoteSourceRepository: RemoteSourceRepository?
    public let log: AppLog?
    private let deflateCodec: (any DeflateCodec)?

    public init(
        backupStore: any BackupStoreProtocol,
        preferencesStore: any PreferencesStore,
        sourceRepository: SourceRepository? = nil,
        remoteSourceRepository: RemoteSourceRepository? = nil,
        deflateCodec: (any DeflateCodec)? = nil,
        log: AppLog? = nil
    ) {
        self.backupStore = backupStore
        self.preferencesStore = preferencesStore
        self.sourceRepository = sourceRepository
        self.remoteSourceRepository = remoteSourceRepository
        self.deflateCodec = deflateCodec
        self.log = log
    }

    public func export(
        kind: BackupKind,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations,
        now: Date = Date()
    ) async throws -> Data {
        do {
            let fullDatabase = try await backupStore.exportAll()
            let database: DatabaseBackupPayload
            let preferences: [String: JSONValue]
            let sourceEntries: [SourceBackupEntry]
            let sourceRepoEntries: [SourceRepositoryConfig]

            switch kind {
            case .app:
                guard let password, !password.isEmpty else {
                    throw BackupError.missingPassword
                }
                database = fullDatabase
                preferences = await preferencesStore.exportBackup()
                if let sourceRepository {
                    sourceEntries = try await sourceRepository.exportBackups()
                } else {
                    sourceEntries = []
                }
                if let remoteSourceRepository {
                    sourceRepoEntries = try await remoteSourceRepository.exportBackups()
                } else {
                    sourceRepoEntries = fullDatabase.sourceRepositories
                }
            case .favorites:
                let favKeys = Set(fullDatabase.favoriteComics.map { $0.identity.key })
                let favSources = Set(fullDatabase.favoriteComics.map(\.source))
                database = DatabaseBackupPayload(
                    schemaVersion: fullDatabase.schemaVersion,
                    snapshots: fullDatabase.snapshots.filter { favKeys.contains($0.key) },
                    displays: fullDatabase.displays.filter { favSources.contains($0.key) },
                    favoriteLists: fullDatabase.favoriteLists,
                    favoriteComics: fullDatabase.favoriteComics,
                    favoriteMemberships: fullDatabase.favoriteMemberships,
                    favoriteCustomOrders: fullDatabase.favoriteCustomOrders,
                    favoriteViews: fullDatabase.favoriteViews,
                    lastVisitedListId: fullDatabase.lastVisitedListId
                )
                preferences = [:]
                sourceEntries = []
                sourceRepoEntries = []
            }

            let payload = try Self.encodePortableBackup(
                kind: kind,
                createdAt: now,
                database: database,
                preferences: preferences,
                sources: sourceEntries,
                sourceRepositories: sourceRepoEntries
            )
            let jsonData = try payload.encodeData()
            let zipData = try ZIPArchive.write(
                entries: [(path: Self.manifestEntryPath, data: jsonData)],
                codec: deflateCodec
            )

            let output: Data
            if kind == .app {
                guard let password else {
                    throw BackupError.missingPassword
                }
                output = try BackupEncryption.encrypt(zipData, password: password, iterations: iterations)
            } else {
                output = zipData
            }

            if output.count > Self.maxArchiveBytes {
                throw BackupError.archiveTooLarge(limitBytes: Self.maxArchiveBytes, actualBytes: output.count)
            }
            await log?.info(
                tag: "backup",
                message: "Exported \(kind.rawValue) backup (\(output.count) bytes)",
                fields: ["kind": kind.rawValue, "bytes": "\(output.count)"]
            )
            return output
        } catch {
            await log?.error(
                tag: "backup",
                message: "Export backup failed",
                fields: ["kind": kind.rawValue],
                error: "\(error)",
                deduplicate: false
            )
            throw error
        }
    }

    public func inspect(
        data: Data,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations
    ) async throws -> BackupSummary {
        do {
            let envelope = try decodeEnvelope(data: data, password: password, iterations: iterations)
            return envelope.makeSummary()
        } catch {
            await log?.error(
                tag: "backup",
                message: "Inspect backup failed",
                error: "\(error)",
                deduplicate: false
            )
            throw error
        }
    }

    @discardableResult
    public func restore(
        data: Data,
        password: String? = nil,
        mode: BackupRestoreMode,
        iterations: Int = BackupEncryption.defaultIterations
    ) async throws -> BackupSummary {
        let modeLabel = mode == .overwrite ? "overwrite" : "merge"
        let envelope: BackupEnvelope
        do {
            envelope = try decodeEnvelope(data: data, password: password, iterations: iterations)
        } catch {
            await log?.error(
                tag: "backup",
                message: "Restore backup failed",
                fields: ["mode": modeLabel],
                error: "\(error)",
                deduplicate: false
            )
            throw error
        }

        // Capture rollback snapshots before mutating any state.
        let previousDatabase: DatabaseBackupPayload
        let previousPreferences: [String: JSONValue]
        let previousSources: [SourceBackupEntry]?
        let previousSourceRepos: [SourceRepositoryConfig]?
        do {
            previousDatabase = try await backupStore.exportAll()
            previousPreferences = await preferencesStore.exportBackup()
            if let sourceRepository, envelope.kind == .app {
                previousSources = try await sourceRepository.exportBackups()
            } else {
                previousSources = nil
            }
            if let remoteSourceRepository, envelope.kind == .app {
                previousSourceRepos = try await remoteSourceRepository.exportBackups()
            } else {
                previousSourceRepos = nil
            }
        } catch {
            await log?.error(
                tag: "backup",
                message: "Restore backup failed while capturing rollback snapshot",
                fields: ["kind": envelope.kind.rawValue, "mode": modeLabel],
                error: "\(error)",
                deduplicate: false
            )
            throw error
        }

        do {
            try await backupStore.restoreAll(envelope.database, mode: mode)

            if envelope.kind == .app {
                if !envelope.preferences.isEmpty || mode == .overwrite {
                    try await preferencesStore.importBackup(envelope.preferences)
                }
                if let sourceRepository {
                    try await sourceRepository.restoreBackups(envelope.sources, mode: mode)
                }
                if let remoteSourceRepository,
                    mode == .overwrite || !envelope.sourceRepositories.isEmpty
                {
                    try await remoteSourceRepository.restoreBackups(envelope.sourceRepositories, mode: mode)
                }
            }
        } catch {
            await log?.error(
                tag: "backup",
                message: "Restore backup failed",
                fields: ["kind": envelope.kind.rawValue, "mode": modeLabel],
                error: "\(error)",
                deduplicate: false
            )
            // Best-effort rollback on failure.
            do {
                try await backupStore.restoreAll(previousDatabase, mode: .overwrite)
            } catch let rollbackError {
                await log?.error(
                    tag: "backup",
                    message: "Rollback database failed",
                    error: "\(rollbackError)",
                    deduplicate: false
                )
            }
            if envelope.kind == .app {
                do {
                    try await preferencesStore.importBackup(previousPreferences)
                } catch let rollbackError {
                    await log?.error(
                        tag: "backup",
                        message: "Rollback preferences failed",
                        error: "\(rollbackError)",
                        deduplicate: false
                    )
                }
                if let sourceRepository, let previousSources {
                    do {
                        try await sourceRepository.restoreBackups(previousSources, mode: .overwrite)
                    } catch let rollbackError {
                        await log?.error(
                            tag: "backup",
                            message: "Rollback sources failed",
                            error: "\(rollbackError)",
                            deduplicate: false
                        )
                    }
                }
                if let remoteSourceRepository, let previousSourceRepos {
                    do {
                        try await remoteSourceRepository.restoreBackups(previousSourceRepos, mode: .overwrite)
                    } catch let rollbackError {
                        await log?.error(
                            tag: "backup",
                            message: "Rollback source repositories failed",
                            error: "\(rollbackError)",
                            deduplicate: false
                        )
                    }
                }
            }
            throw error
        }

        let summary = envelope.makeSummary()
        await log?.info(
            tag: "backup",
            message: "Restored \(envelope.kind.rawValue) backup",
            fields: [
                "kind": envelope.kind.rawValue,
                "mode": modeLabel,
                "comics": "\(summary.comics)",
                "sources": "\(summary.sources)",
            ]
        )
        return summary
    }

    // MARK: - Helpers

    private func decodeEnvelope(
        data: Data,
        password: String?,
        iterations: Int
    ) throws -> BackupEnvelope {
        if data.count > Self.maxArchiveBytes {
            throw BackupError.archiveTooLarge(limitBytes: Self.maxArchiveBytes, actualBytes: data.count)
        }
        let zipData: Data
        if BackupEncryption.isEncrypted(data) {
            guard let password, !password.isEmpty else {
                throw BackupError.missingPassword
            }
            zipData = try BackupEncryption.decrypt(data, password: password, iterations: iterations)
        } else {
            zipData = data
        }
        let entries = try ZIPArchive.read(
            zipData,
            codec: deflateCodec,
            maxTotalUncompressedBytes: Self.maxArchiveBytes,
            maxEntries: 64
        )
        guard let manifestEntry = entries.first(where: { $0.path == Self.manifestEntryPath }) else {
            throw BackupError.invalidArchive("Missing \(Self.manifestEntryPath)")
        }

        if let parsed = try? JSONValue.parse(data: manifestEntry.data),
            let root = parsed.objectValue,
            root["type"]?.stringValue != nil
        {
            return try Self.decodePortableBackup(root: root, encrypted: BackupEncryption.isEncrypted(data))
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope: BackupEnvelope
        do {
            envelope = try decoder.decode(BackupEnvelope.self, from: manifestEntry.data)
        } catch {
            throw BackupError.invalidArchive("Failed to decode backup payload: \(error)")
        }
        guard envelope.formatVersion == BackupEnvelope.currentFormatVersion else {
            throw BackupError.unsupportedVersion(envelope.formatVersion)
        }
        return envelope
    }

    // MARK: - Portable Flutter `oho` Format Codec

    private static func encodePortableBackup(
        kind: BackupKind,
        createdAt: Date,
        database: DatabaseBackupPayload,
        preferences: [String: JSONValue],
        sources: [SourceBackupEntry],
        sourceRepositories: [SourceRepositoryConfig]
    ) throws -> JSONValue {
        let listsJSON: [JSONValue] = database.favoriteLists.enumerated().map { index, list in
            .object([
                "id": .int(Int64(list.id)),
                "name": .string(list.name),
                "sortOrder": .int(Int64(index)),
            ])
        }

        let comicsJSON: [JSONValue] = try database.favoriteComics.map { comic in
            let metadata: JSONValue
            if let snap = database.snapshots[comic.identity.key] {
                metadata = .string(try JSONValue.object(snap.toJSON()).encodeString())
            } else {
                metadata = .null
            }
            return .object([
                "source": .string(comic.source),
                "comicId": .string(comic.comicId),
                "title": .string(comic.title),
                "metadata": metadata,
                "addedAt": .int(comic.addedAt),
            ])
        }

        var rankByList: [Int: [String: Int]] = [:]
        for (listId, keys) in database.favoriteCustomOrders {
            var ranks: [String: Int] = [:]
            for (idx, key) in keys.enumerated() {
                ranks[key] = idx
            }
            rankByList[listId] = ranks
        }
        let membershipsJSON: [JSONValue] = database.favoriteMemberships.map { member in
            let sortOrder = rankByList[member.listId]?[member.identity.key] ?? 0
            return .object([
                "listId": .int(Int64(member.listId)),
                "source": .string(member.source),
                "comicId": .string(member.comicId),
                "sortOrder": .int(Int64(sortOrder)),
                "addedAt": .int(member.addedAt),
            ])
        }

        let viewsJSON: [JSONValue] = database.favoriteViews.map { key, settings in
            .object([
                "key": .string(key),
                "data": .string(settings.encodeString()),
            ])
        }

        let settingsJSON: [JSONValue] = [
            .object([
                "id": .int(0),
                "lastVisitedListId": database.lastVisitedListId.map { .int(Int64($0)) } ?? .null,
            ])
        ]

        let historyJSON: [JSONValue] = try database.history.map { entry in
            let summaryStr: JSONValue
            if let snap = entry.snapshot {
                summaryStr = .string(try JSONValue.object(snap.toJSON()).encodeString())
            } else {
                summaryStr = .null
            }
            return .object([
                "source": .string(entry.identity.source),
                "comicId": .string(entry.identity.id),
                "chapterId": .string(entry.chapterId),
                "chapterNumber": .int(Int64(entry.chapterNumber)),
                "hasMultipleChapters": .bool(entry.hasMultipleChapters),
                "title": .string(entry.title),
                "comicTitle": entry.comicTitle.map { .string($0) } ?? .null,
                "summaryJson": summaryStr,
                "coverUrl": entry.coverUrl.map { .string($0) } ?? .null,
                "pageCount": .int(Int64(entry.pageCount)),
                "pageIndex": .int(Int64(entry.pageIndex)),
                "pageOffset": .double(entry.pageOffset),
                "completed": .bool(entry.completed),
                "lastReadAtMicros": .int(Int64(entry.lastReadAt.timeIntervalSince1970 * 1_000_000.0)),
            ])
        }

        let readLaterJSON: [JSONValue] = try database.readLater.map { entry in
            let summaryStr: JSONValue
            if let snap = entry.snapshot {
                summaryStr = .string(try JSONValue.object(snap.toJSON()).encodeString())
            } else {
                summaryStr = .null
            }
            return .object([
                "source": .string(entry.identity.source),
                "comicId": .string(entry.identity.id),
                "title": .string(entry.title),
                "summaryJson": summaryStr,
                "coverUrl": entry.coverUrl.map { .string($0) } ?? .null,
                "addedAtMicros": .int(Int64(entry.addedAt.timeIntervalSince1970 * 1_000_000.0)),
            ])
        }

        let followingJSON: [JSONValue] = database.following.map { .object($0.toJSON()) }
        let imagesJSON: [JSONValue] = database.imageFavorites.map { .object($0.toJSON()) }

        let snapshotsJSON: [JSONValue] = try database.snapshots.values.map { summary in
            .object([
                "source": .string(summary.sourceId),
                "comicId": .string(summary.id),
                "contentJson": .string(try JSONValue.object(summary.toJSON()).encodeString()),
                "sequencesJson": .string("{}"),
            ])
        }

        let displaysJSON: [JSONValue] = try database.displays.map { sourceId, display in
            .object([
                "source": .string(sourceId),
                "declarationJson": .string(try JSONValue.object(display.toJSON()).encodeString()),
            ])
        }

        let dataObj: [String: JSONValue] = [
            "images": .array(imagesJSON),
            "following": .array(followingJSON),
            "lists": .array(listsJSON),
            "comics": .array(comicsJSON),
            "memberships": .array(membershipsJSON),
            "views": .array(viewsJSON),
            "settings": .array(settingsJSON),
            "history": .array(historyJSON),
            "readLater": .array(readLaterJSON),
            "snapshots": .array(snapshotsJSON),
            "displays": .array(displaysJSON),
        ]

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var root: [String: JSONValue] = [
            "type": .string(kind == .app ? "oho-app-backup" : "oho-favorites-backup"),
            "createdAt": .string(isoFormatter.string(from: createdAt)),
            "data": .object(dataObj),
            "preferences": .object(preferences),
        ]

        if kind == .app {
            let sourcesJSON: [JSONValue] = sources.map { entry in
                var settingRows: [JSONValue] = entry.settings.map { key, value in
                    .object([
                        "key": .string(key),
                        "value": value,
                        "secret": .bool(false),
                    ])
                }
                for secretKey in entry.secrets.keys where entry.settings[secretKey] == nil {
                    settingRows.append(
                        .object([
                            "key": .string(secretKey),
                            "value": .null,
                            "secret": .bool(true),
                        ])
                    )
                }
                var sourceObj: [String: JSONValue] = [
                    "script": .string(entry.script),
                    "enabled": .bool(entry.enabled),
                    "order": .int(Int64(entry.sortOrder)),
                    "state": .object([
                        "settings": .array(settingRows),
                        "state": .object(entry.state),
                    ]),
                    "secrets": .object(entry.secrets.mapValues { .string($0) }),
                    "cookies": .object([:]),
                ]
                if let repositoryUrl = entry.repositoryUrl {
                    sourceObj["repositoryUrl"] = .string(repositoryUrl)
                }
                return .object(sourceObj)
            }
            root["sources"] = .array(sourcesJSON)
            if !sourceRepositories.isEmpty {
                root["sourceRepositories"] = .array(sourceRepositories.map { .object($0.toJSON()) })
            }
        }

        return .object(root)
    }

    private static func decodePortableBackup(
        root: [String: JSONValue],
        encrypted: Bool
    ) throws -> BackupEnvelope {
        let kind: BackupKind
        switch root["type"]?.stringValue {
        case "oho-app-backup":
            kind = .app
        case "oho-favorites-backup":
            kind = .favorites
        default:
            throw BackupError.invalidArchive("不是受支持的 Oho 备份")
        }

        let exportedAt: Date
        if let rawDate = root["createdAt"]?.stringValue, let parsed = SourceConstraints.parseISODate(rawDate) {
            exportedAt = parsed
        } else {
            exportedAt = Date()
        }

        guard let dataObj = root["data"]?.objectValue else {
            throw BackupError.invalidArchive("缺少备份数据字段 data")
        }

        let preferences = root["preferences"]?.objectValue ?? [:]
        let rawSources = root["sources"]?.arrayValue ?? []
        let rawSourceRepos = root["sourceRepositories"]?.arrayValue ?? []
        if !encrypted && !rawSources.isEmpty {
            throw BackupError.invalidArchive("漫画源和登录信息必须使用加密备份")
        }
        if kind == .favorites && (!preferences.isEmpty || !rawSources.isEmpty || !rawSourceRepos.isEmpty) {
            throw BackupError.invalidArchive("收藏文件不能包含应用设置或漫画源")
        }
        var sourceRepoConfigs: [SourceRepositoryConfig] = []
        var seenRepoUrls = Set<String>()
        for item in rawSourceRepos {
            guard let obj = item.objectValue else {
                throw BackupError.invalidArchive("无效的漫画源仓库备份")
            }
            let config: SourceRepositoryConfig
            do {
                config = try SourceRepositoryConfig.fromJSON(obj)
            } catch {
                throw BackupError.invalidArchive("\(error)")
            }
            guard seenRepoUrls.insert(config.url).inserted else {
                throw BackupError.invalidArchive("备份包含重复漫画源仓库")
            }
            sourceRepoConfigs.append(config)
        }

        // Snapshots & displays
        var snapshots: [String: ComicSummary] = [:]
        if let rawSnapshots = dataObj["snapshots"]?.arrayValue {
            for item in rawSnapshots {
                guard let obj = item.objectValue,
                    let source = obj["source"]?.stringValue,
                    let contentStr = obj["contentJson"]?.stringValue,
                    let contentObj = (try? JSONValue.parse(string: contentStr))?.objectValue,
                    let summary = try? ComicSummary.fromJSON(sourceId: source, contentObj)
                else { continue }
                snapshots[summary.identity.key] = summary
            }
        }

        var displays: [String: SourceDisplay] = [:]
        if let rawDisplays = dataObj["displays"]?.arrayValue {
            for item in rawDisplays {
                guard let obj = item.objectValue,
                    let source = obj["source"]?.stringValue,
                    let declStr = obj["declarationJson"]?.stringValue,
                    let declObj = (try? JSONValue.parse(string: declStr))?.objectValue,
                    let display = try? SourceDisplay.fromJSON(declObj)
                else { continue }
                displays[source] = display
            }
        }

        // Favorite lists
        var rawListRows: [(order: Int, list: FavoriteList)] = []
        if let rawLists = dataObj["lists"]?.arrayValue {
            for item in rawLists {
                guard let obj = item.objectValue,
                    let id = obj["id"]?.intValue,
                    let name = obj["name"]?.stringValue
                else { continue }
                let sortOrder = obj["sortOrder"]?.intValue ?? rawListRows.count
                rawListRows.append((order: sortOrder, list: FavoriteList(id: id, name: name)))
            }
        }
        let favoriteLists = rawListRows.sorted { $0.order < $1.order }.map(\.list)

        // Favorite comics
        var favoriteComics: [FavoriteComic] = []
        if let rawComics = dataObj["comics"]?.arrayValue {
            for item in rawComics {
                guard let obj = item.objectValue,
                    let source = obj["source"]?.stringValue,
                    let comicId = obj["comicId"]?.stringValue,
                    let title = obj["title"]?.stringValue
                else { continue }
                let addedAt = obj["addedAt"]?.int64Value ?? 0
                let fav = FavoriteComic(source: source, comicId: comicId, title: title, addedAt: addedAt)
                favoriteComics.append(fav)
                if snapshots[fav.identity.key] == nil,
                    let metaStr = obj["metadata"]?.stringValue,
                    let metaObj = (try? JSONValue.parse(string: metaStr))?.objectValue,
                    let summary = try? ComicSummary.fromJSON(sourceId: source, metaObj)
                {
                    snapshots[fav.identity.key] = summary
                }
            }
        }

        // Favorite memberships & custom order per list
        var favoriteMemberships: [FavoriteMembership] = []
        var orderBuckets: [Int: [(order: Int, key: String)]] = [:]
        if let rawMembers = dataObj["memberships"]?.arrayValue {
            for item in rawMembers {
                guard let obj = item.objectValue,
                    let listId = obj["listId"]?.intValue,
                    let source = obj["source"]?.stringValue,
                    let comicId = obj["comicId"]?.stringValue
                else { continue }
                let addedAt = obj["addedAt"]?.int64Value ?? 0
                let sortOrder = obj["sortOrder"]?.intValue ?? 0
                let member = FavoriteMembership(listId: listId, source: source, comicId: comicId, addedAt: addedAt)
                favoriteMemberships.append(member)
                orderBuckets[listId, default: []].append((order: sortOrder, key: member.identity.key))
            }
        }
        var favoriteCustomOrders: [Int: [String]] = [:]
        for (listId, rows) in orderBuckets {
            favoriteCustomOrders[listId] = rows.sorted { $0.order < $1.order }.map(\.key)
        }

        // Favorite views & lastVisitedListId
        var favoriteViews: [String: FavoriteViewSettings] = [:]
        if let rawViews = dataObj["views"]?.arrayValue {
            for item in rawViews {
                guard let obj = item.objectValue,
                    let key = obj["key"]?.stringValue
                else { continue }
                favoriteViews[key] = FavoriteViewSettings.decode(obj["data"]?.stringValue)
            }
        }
        var lastVisitedListId: Int? = nil
        if let rawSettings = dataObj["settings"]?.arrayValue,
            let first = rawSettings.first?.objectValue
        {
            lastVisitedListId = first["lastVisitedListId"]?.intValue
        }

        // History
        var history: [HistoryEntry] = []
        if let rawHistory = dataObj["history"]?.arrayValue {
            for item in rawHistory {
                guard let obj = item.objectValue,
                    let source = obj["source"]?.stringValue,
                    let comicId = obj["comicId"]?.stringValue,
                    let chapterId = obj["chapterId"]?.stringValue,
                    let title = obj["title"]?.stringValue,
                    let pageCount = obj["pageCount"]?.intValue
                else { continue }
                let chapterNumber = obj["chapterNumber"]?.intValue ?? 1
                let hasMultiple = obj["hasMultipleChapters"]?.boolValue ?? true
                let pageIndex = obj["pageIndex"]?.intValue ?? 0
                let pageOffset = obj["pageOffset"]?.doubleValue ?? 0
                let completed = obj["completed"]?.boolValue ?? false
                let micros = obj["lastReadAtMicros"]?.int64Value ?? 0
                let summary: ComicSummary?
                if let rawSummary = obj["summaryJson"]?.stringValue,
                    let summaryObj = (try? JSONValue.parse(string: rawSummary))?.objectValue
                {
                    summary = try? ComicSummary.fromJSON(sourceId: source, summaryObj)
                } else {
                    summary = nil
                }
                history.append(
                    HistoryEntry(
                        identity: ComicIdentity(source, comicId),
                        chapterId: chapterId,
                        chapterNumber: chapterNumber,
                        hasMultipleChapters: hasMultiple,
                        title: title,
                        comicTitle: obj["comicTitle"]?.stringValue,
                        coverUrl: obj["coverUrl"]?.stringValue,
                        snapshot: summary,
                        pageCount: pageCount,
                        position: ReadingPosition(pageIndex: pageIndex, pageOffset: pageOffset, completed: completed),
                        lastReadAt: Date(timeIntervalSince1970: Double(micros) / 1_000_000.0)
                    )
                )
            }
        }

        // Read later
        var readLater: [ReadLaterEntry] = []
        if let rawReadLater = dataObj["readLater"]?.arrayValue {
            for item in rawReadLater {
                guard let obj = item.objectValue,
                    let source = obj["source"]?.stringValue,
                    let comicId = obj["comicId"]?.stringValue,
                    let title = obj["title"]?.stringValue
                else { continue }
                let micros = obj["addedAtMicros"]?.int64Value ?? 0
                let summary: ComicSummary?
                if let rawSummary = obj["summaryJson"]?.stringValue,
                    let summaryObj = (try? JSONValue.parse(string: rawSummary))?.objectValue
                {
                    summary = try? ComicSummary.fromJSON(sourceId: source, summaryObj)
                } else {
                    summary = nil
                }
                readLater.append(
                    ReadLaterEntry(
                        identity: ComicIdentity(source, comicId),
                        title: title,
                        coverUrl: obj["coverUrl"]?.stringValue,
                        snapshot: summary,
                        addedAt: Date(timeIntervalSince1970: Double(micros) / 1_000_000.0)
                    )
                )
            }
        }

        // Following & image favorites
        var following: [FollowingEntry] = []
        if let rawFollowing = dataObj["following"]?.arrayValue {
            for item in rawFollowing {
                if let obj = item.objectValue, let entry = try? FollowingEntry.fromJSON(obj) {
                    following.append(entry)
                }
            }
        }

        var imageFavorites: [ImageFavorite] = []
        if let rawImages = dataObj["images"]?.arrayValue {
            for item in rawImages {
                if let obj = item.objectValue, let entry = try? ImageFavorite.fromJSON(obj) {
                    imageFavorites.append(entry)
                }
            }
        }

        // Sources
        var sourceEntries: [SourceBackupEntry] = []
        for item in rawSources {
            guard let obj = item.objectValue,
                let script = obj["script"]?.stringValue
            else {
                throw BackupError.invalidArchive("漫画源备份条目缺少 script")
            }
            let manifest = try SourceManifest.parse(script)
            let manifestData = try JSONEncoder().encode(manifest)
            let manifestJson = String(data: manifestData, encoding: .utf8) ?? "{}"
            let enabled = obj["enabled"]?.boolValue ?? true
            let order = obj["order"]?.intValue ?? sourceEntries.count

            var settingsMap: [String: JSONValue] = [:]
            var stateMap: [String: JSONValue] = [:]
            if let stateContainer = obj["state"]?.objectValue {
                if let rawSettings = stateContainer["settings"]?.arrayValue {
                    for row in rawSettings {
                        guard let rowObj = row.objectValue,
                            let key = rowObj["key"]?.stringValue,
                            rowObj["secret"]?.boolValue != true,
                            let value = rowObj["value"],
                            !value.isNull
                        else { continue }
                        settingsMap[key] = value
                    }
                }
                if let rawStateValues = stateContainer["state"]?.objectValue {
                    stateMap = rawStateValues
                }
            }

            var secretsMap: [String: String] = [:]
            if let rawSecrets = obj["secrets"]?.objectValue {
                for (k, v) in rawSecrets {
                    if let str = v.stringValue {
                        secretsMap[k] = str
                    }
                }
            }

            let repositoryUrl: String?
            if let rawRepoUrl = obj["repositoryUrl"], !rawRepoUrl.isNull {
                guard let str = rawRepoUrl.stringValue else {
                    throw BackupError.invalidArchive("无效的漫画源仓库来源")
                }
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.count <= 2048 else {
                    throw BackupError.invalidArchive("无效的漫画源仓库来源")
                }
                repositoryUrl = trimmed
            } else {
                repositoryUrl = nil
            }

            sourceEntries.append(
                SourceBackupEntry(
                    id: manifest.id,
                    manifestJson: manifestJson,
                    script: script,
                    enabled: enabled,
                    sortOrder: order,
                    repositoryUrl: repositoryUrl,
                    settings: settingsMap,
                    state: stateMap,
                    secrets: secretsMap,
                    cookies: []
                )
            )
        }

        let payload = DatabaseBackupPayload(
            snapshots: snapshots,
            displays: displays,
            following: following,
            imageFavorites: imageFavorites,
            favoriteLists: favoriteLists,
            favoriteComics: favoriteComics,
            favoriteMemberships: favoriteMemberships,
            favoriteCustomOrders: favoriteCustomOrders,
            favoriteViews: favoriteViews,
            lastVisitedListId: lastVisitedListId,
            history: history,
            readLater: readLater
        )

        return BackupEnvelope(
            formatVersion: BackupEnvelope.currentFormatVersion,
            kind: kind,
            exportedAt: exportedAt,
            database: payload,
            preferences: preferences,
            sources: sourceEntries,
            sourceRepositories: sourceRepoConfigs
        )
    }
}

// MARK: - BackupCoordinator

/// Coordinates flush/invalidation hooks around `BackupRepository` operations.
public actor BackupCoordinator {
    public let repository: BackupRepository
    private let onBeforeExport: (@Sendable () async -> Void)?
    private let onBeforeRestore: (@Sendable () async -> Void)?
    private let onAfterRestore: (@Sendable (_ summary: BackupSummary) async -> Void)?

    public init(
        repository: BackupRepository,
        onBeforeExport: (@Sendable () async -> Void)? = nil,
        onBeforeRestore: (@Sendable () async -> Void)? = nil,
        onAfterRestore: (@Sendable (_ summary: BackupSummary) async -> Void)? = nil
    ) {
        self.repository = repository
        self.onBeforeExport = onBeforeExport
        self.onBeforeRestore = onBeforeRestore
        self.onAfterRestore = onAfterRestore
    }

    public func exportBackup(
        kind: BackupKind,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations,
        now: Date = Date()
    ) async throws -> Data {
        if let onBeforeExport {
            await onBeforeExport()
        }
        return try await repository.export(
            kind: kind,
            password: password,
            iterations: iterations,
            now: now
        )
    }

    public func inspectBackup(
        data: Data,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations
    ) async throws -> BackupSummary {
        try await repository.inspect(
            data: data,
            password: password,
            iterations: iterations
        )
    }

    @discardableResult
    public func restoreBackup(
        data: Data,
        password: String? = nil,
        mode: BackupRestoreMode,
        iterations: Int = BackupEncryption.defaultIterations
    ) async throws -> BackupSummary {
        if let onBeforeRestore {
            await onBeforeRestore()
        }
        let summary = try await repository.restore(
            data: data,
            password: password,
            mode: mode,
            iterations: iterations
        )
        if let onAfterRestore {
            await onAfterRestore(summary)
        }
        return summary
    }
}
