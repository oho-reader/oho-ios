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

    public init(
        backupStore: any BackupStoreProtocol,
        preferencesStore: any PreferencesStore,
        sourceRepository: SourceRepository? = nil
    ) {
        self.backupStore = backupStore
        self.preferencesStore = preferencesStore
        self.sourceRepository = sourceRepository
    }

    public func export(
        kind: BackupKind,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations,
        codec: (any DeflateCodec)? = nil,
        now: Date = Date()
    ) async throws -> Data {
        let fullDatabase = try await backupStore.exportAll()
        let database: DatabaseBackupPayload
        let preferences: [String: JSONValue]
        let sourceEntries: [SourceBackupEntry]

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
        }

        let envelope = BackupEnvelope(
            formatVersion: BackupEnvelope.currentFormatVersion,
            kind: kind,
            exportedAt: now,
            database: database,
            preferences: preferences,
            sources: sourceEntries
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(envelope)
        let zipData = try ZIPArchive.write(entries: [(path: Self.manifestEntryPath, data: jsonData)], codec: codec)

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
        return output
    }

    public func inspect(
        data: Data,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations,
        codec: (any DeflateCodec)? = nil
    ) async throws -> BackupSummary {
        let envelope = try decodeEnvelope(data: data, password: password, iterations: iterations, codec: codec)
        return envelope.makeSummary()
    }

    @discardableResult
    public func restore(
        data: Data,
        password: String? = nil,
        mode: BackupRestoreMode,
        iterations: Int = BackupEncryption.defaultIterations,
        codec: (any DeflateCodec)? = nil
    ) async throws -> BackupSummary {
        let envelope = try decodeEnvelope(data: data, password: password, iterations: iterations, codec: codec)

        // Capture rollback snapshots before mutating any state.
        let previousDatabase = try await backupStore.exportAll()
        let previousPreferences = await preferencesStore.exportBackup()
        let previousSources: [SourceBackupEntry]?
        if let sourceRepository, envelope.kind == .app {
            previousSources = try await sourceRepository.exportBackups()
        } else {
            previousSources = nil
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
            }
        } catch {
            // Best-effort rollback on failure.
            try? await backupStore.restoreAll(previousDatabase, mode: .overwrite)
            if envelope.kind == .app {
                try? await preferencesStore.importBackup(previousPreferences)
                if let sourceRepository, let previousSources {
                    try? await sourceRepository.restoreBackups(previousSources, mode: .overwrite)
                }
            }
            throw error
        }

        return envelope.makeSummary()
    }

    // MARK: - Helpers

    private func decodeEnvelope(
        data: Data,
        password: String?,
        iterations: Int,
        codec: (any DeflateCodec)?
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
            codec: codec,
            maxTotalUncompressedBytes: Self.maxArchiveBytes,
            maxEntries: 64
        )
        guard let manifestEntry = entries.first(where: { $0.path == Self.manifestEntryPath }) else {
            throw BackupError.invalidArchive("Missing \(Self.manifestEntryPath)")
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
        codec: (any DeflateCodec)? = nil,
        now: Date = Date()
    ) async throws -> Data {
        if let onBeforeExport {
            await onBeforeExport()
        }
        return try await repository.export(
            kind: kind,
            password: password,
            iterations: iterations,
            codec: codec,
            now: now
        )
    }

    public func inspectBackup(
        data: Data,
        password: String? = nil,
        iterations: Int = BackupEncryption.defaultIterations,
        codec: (any DeflateCodec)? = nil
    ) async throws -> BackupSummary {
        try await repository.inspect(
            data: data,
            password: password,
            iterations: iterations,
            codec: codec
        )
    }

    @discardableResult
    public func restoreBackup(
        data: Data,
        password: String? = nil,
        mode: BackupRestoreMode,
        iterations: Int = BackupEncryption.defaultIterations,
        codec: (any DeflateCodec)? = nil
    ) async throws -> BackupSummary {
        if let onBeforeRestore {
            await onBeforeRestore()
        }
        let summary = try await repository.restore(
            data: data,
            password: password,
            mode: mode,
            iterations: iterations,
            codec: codec
        )
        if let onAfterRestore {
            await onAfterRestore(summary)
        }
        return summary
    }
}
