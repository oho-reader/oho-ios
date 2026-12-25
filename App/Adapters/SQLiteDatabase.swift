import Foundation
import OhoCore
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Built-in `SQLite3` database actor implementing `OhoSQLiteSchema` (schemaVersion 19,
/// all 17 tables + 6 indexes, WAL mode) and vending `Sendable` handles for all 10
/// `OhoCore` store protocols.
public actor SQLiteDatabase {
    private var db: OpaquePointer?
    private let log: AppLog?
    private var lastTimestampMicros: Int64 = 0

    private var favoritesWatchers: [UUID: AsyncStream<FavoritesSnapshot>.Continuation] = [:]
    private var historyWatchers: [UUID: AsyncStream<[HistoryEntry]>.Continuation] = [:]
    private var readLaterWatchers: [UUID: AsyncStream<[ReadLaterEntry]>.Continuation] = [:]
    private var followingWatchers: [UUID: AsyncStream<[FollowingEntry]>.Continuation] = [:]
    private var imageFavoritesWatchers: [UUID: AsyncStream<[ImageFavorite]>.Continuation] = [:]
    private var importedComicsWatchers: [UUID: AsyncStream<[ImportedComic]>.Continuation] = [:]

    public init(fileURL: URL, log: AppLog? = nil) throws {
        self.log = log
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(fileURL.path, &handle, flags, nil)
        guard status == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            if let handle { sqlite3_close(handle) }
            Self.logError(log, message: "Failed to open SQLite database", detail: message)
            throw PersistenceError("Failed to open SQLite database: \(message)")
        }
        self.db = opened

        do {
            try Self.configure(opened)
            try Self.migrate(opened)
        } catch {
            Self.logError(log, message: "SQLite initialization failed", detail: "\(error)")
            throw error
        }
    }

    public init(inMemory: Bool = true, log: AppLog? = nil) throws {
        _ = inMemory
        self.log = log
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(
            ":memory:",
            &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard status == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            if let handle { sqlite3_close(handle) }
            Self.logError(log, message: "Failed to open in-memory SQLite database", detail: message)
            throw PersistenceError("Failed to open in-memory SQLite database: \(message)")
        }
        self.db = opened
        do {
            try Self.configure(opened)
            try Self.migrate(opened)
        } catch {
            Self.logError(log, message: "SQLite initialization failed", detail: "\(error)")
            throw error
        }
    }

    private static func logError(_ log: AppLog?, message: String, detail: String) {
        guard let log else { return }
        Task {
            await log.error(
                tag: "sqlite",
                message: message,
                error: detail,
                deduplicate: false
            )
        }
    }

    private static func configure(_ db: OpaquePointer) throws {
        try execStatic("PRAGMA journal_mode = WAL;", on: db)
        try execStatic("PRAGMA synchronous = NORMAL;", on: db)
        try execStatic("PRAGMA foreign_keys = ON;", on: db)
        try execStatic("PRAGMA busy_timeout = 5000;", on: db)
    }

    private static func migrate(_ db: OpaquePointer) throws {
        for statement in OhoSQLiteSchema.createTableStatements {
            try execStatic(statement, on: db)
        }
        try ensureColumnExists(
            table: "sources",
            column: "repository_url",
            definition: "TEXT",
            on: db
        )
        for statement in OhoSQLiteSchema.createIndexStatements {
            try execStatic(statement, on: db)
        }
        try execStatic("PRAGMA user_version = \(OhoSQLiteSchema.schemaVersion);", on: db)
    }

    private static func ensureColumnExists(
        table: String,
        column: String,
        definition: String,
        on db: OpaquePointer
    ) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK,
            let stmt
        else {
            throw PersistenceError("Failed to inspect table \(table)")
        }
        defer { sqlite3_finalize(stmt) }
        var found = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 1), String(cString: cStr) == column {
                found = true
                break
            }
        }
        if !found {
            try execStatic("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);", on: db)
        }
    }

    public func close() {
        for c in favoritesWatchers.values { c.finish() }
        for c in historyWatchers.values { c.finish() }
        for c in readLaterWatchers.values { c.finish() }
        for c in followingWatchers.values { c.finish() }
        for c in imageFavoritesWatchers.values { c.finish() }
        for c in importedComicsWatchers.values { c.finish() }
        favoritesWatchers.removeAll()
        historyWatchers.removeAll()
        readLaterWatchers.removeAll()
        followingWatchers.removeAll()
        imageFavoritesWatchers.removeAll()
        importedComicsWatchers.removeAll()

        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    // MARK: - Store Handles

    public nonisolated var snapshots: SQLiteComicSnapshotsStore {
        SQLiteComicSnapshotsStore(database: self)
    }

    public nonisolated var favorites: SQLiteFavoritesStore {
        SQLiteFavoritesStore(database: self)
    }

    public nonisolated var history: SQLiteHistoryStore {
        SQLiteHistoryStore(database: self)
    }

    public nonisolated var readLater: SQLiteReadLaterStore {
        SQLiteReadLaterStore(database: self)
    }

    public nonisolated var following: SQLiteFollowingStore {
        SQLiteFollowingStore(database: self)
    }

    public nonisolated var imageFavorites: SQLiteImageFavoritesStore {
        SQLiteImageFavoritesStore(database: self)
    }

    public nonisolated var importedComics: SQLiteImportedComicsStore {
        SQLiteImportedComicsStore(database: self)
    }

    public nonisolated var downloads: SQLiteDownloadsStore {
        SQLiteDownloadsStore(database: self)
    }

    public nonisolated var sources: SQLiteSourcesStore {
        SQLiteSourcesStore(database: self)
    }

    public nonisolated var sourceRepositories: SQLiteSourceRepositoriesStore {
        SQLiteSourceRepositoriesStore(database: self)
    }

    public nonisolated var backup: SQLiteBackupStore {
        SQLiteBackupStore(database: self)
    }

    // MARK: - Low-level SQLite Helpers

    private func requireDB() throws -> OpaquePointer {
        guard let db else {
            throw PersistenceError("SQLite database is closed")
        }
        return db
    }

    private static func execStatic(_ sql: String, on db: OpaquePointer) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if status != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw PersistenceError("SQLite exec failed: \(msg)")
        }
    }

    private var transactionDepth: Int = 0

    private func exec(_ sql: String) throws {
        do {
            try Self.execStatic(sql, on: try requireDB())
        } catch {
            Self.logError(log, message: "SQLite exec failed", detail: "\(error)")
            throw error
        }
    }

    private func inTransaction<T>(_ body: () throws -> T) throws -> T {
        let isNested = transactionDepth > 0
        let savepoint = "sp_\(transactionDepth)"
        if isNested {
            try exec("SAVEPOINT \(savepoint);")
        } else {
            try exec("BEGIN IMMEDIATE TRANSACTION;")
        }
        transactionDepth += 1
        do {
            let result = try body()
            transactionDepth -= 1
            if isNested {
                try exec("RELEASE SAVEPOINT \(savepoint);")
            } else {
                try exec("COMMIT;")
            }
            return result
        } catch {
            transactionDepth -= 1
            if isNested {
                try? exec("ROLLBACK TO SAVEPOINT \(savepoint);")
                try? exec("RELEASE SAVEPOINT \(savepoint);")
            } else {
                try? exec("ROLLBACK;")
            }
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        let db = try requireDB()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            let detail = String(cString: sqlite3_errmsg(db))
            Self.logError(log, message: "SQLite prepare failed", detail: detail)
            throw PersistenceError("SQLite prepare failed: \(detail)")
        }
        guard let stmt else {
            Self.logError(log, message: "SQLite prepare returned nil statement", detail: sql)
            throw PersistenceError("SQLite prepare returned nil statement")
        }
        return stmt
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindInt(_ stmt: OpaquePointer, index: Int32, value: Int64?) {
        if let value {
            sqlite3_bind_int64(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        let status = sqlite3_step(stmt)
        guard status == SQLITE_DONE else {
            let db = try requireDB()
            let detail = "(\(status)): \(String(cString: sqlite3_errmsg(db)))"
            Self.logError(log, message: "SQLite step failed", detail: detail)
            throw PersistenceError("SQLite step failed \(detail)")
        }
    }

    private func nextTimestampMicros() -> Int64 {
        let now = Int64(Date().timeIntervalSince1970 * 1_000_000)
        let next = now > lastTimestampMicros ? now : lastTimestampMicros + 1
        lastTimestampMicros = next
        return next
    }

    private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(type, from: Data(text.utf8))
    }

    // MARK: - Comic Snapshots & Displays

    fileprivate func saveSnapshot(_ summary: ComicSummary) throws {
        let sql = """
            INSERT INTO comic_snapshots (source, comic_id, content_json, sequences_json)
            VALUES (?, ?, ?, '{}')
            ON CONFLICT(source, comic_id) DO UPDATE SET content_json = excluded.content_json;
            """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: summary.sourceId)
        bindText(stmt, index: 2, value: summary.id)
        bindText(stmt, index: 3, value: try JSONValue.object(summary.toJSON()).encodeString())
        try stepDone(stmt)
        notifyFavorites()
        notifyHistory()
        notifyReadLater()
    }

    fileprivate func loadSnapshot(identity: ComicIdentity) throws -> ComicSummary? {
        let sql = "SELECT content_json FROM comic_snapshots WHERE source = ? AND comic_id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: identity.source)
        bindText(stmt, index: 2, value: identity.id)
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = columnText(stmt, index: 0) else {
            return nil
        }
        let obj = try JSONValue.parse(string: text).objectValue ?? [:]
        return try ComicSummary.fromJSON(sourceId: identity.source, obj)
    }

    fileprivate func loadSnapshots(identities: [ComicIdentity]) throws -> [String: ComicSummary] {
        var result: [String: ComicSummary] = [:]
        for identity in identities {
            if let summary = try loadSnapshot(identity: identity) {
                result[identity.key] = summary
            }
        }
        return result
    }

    fileprivate func loadAllSnapshots() throws -> [String: ComicSummary] {
        let sql = "SELECT source, content_json FROM comic_snapshots;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [String: ComicSummary] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let source = columnText(stmt, index: 0),
                let text = columnText(stmt, index: 1),
                let obj = try? JSONValue.parse(string: text).objectValue,
                let summary = try? ComicSummary.fromJSON(sourceId: source, obj)
            else { continue }
            result[summary.identity.key] = summary
        }
        return result
    }

    fileprivate func saveDisplay(sourceId: String, display: SourceDisplay) throws {
        let sql = """
            INSERT INTO source_displays (source, declaration_json)
            VALUES (?, ?)
            ON CONFLICT(source) DO UPDATE SET declaration_json = excluded.declaration_json;
            """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourceId)
        bindText(stmt, index: 2, value: try JSONValue.object(display.toJSON()).encodeString())
        try stepDone(stmt)
    }

    fileprivate func loadDisplay(sourceId: String) throws -> SourceDisplay? {
        let sql = "SELECT declaration_json FROM source_displays WHERE source = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourceId)
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = columnText(stmt, index: 0) else {
            return nil
        }
        let obj = try JSONValue.parse(string: text).objectValue ?? [:]
        return try SourceDisplay.fromJSON(obj)
    }

    fileprivate func loadAllDisplays() throws -> [String: SourceDisplay] {
        let sql = "SELECT source, declaration_json FROM source_displays;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [String: SourceDisplay] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let source = columnText(stmt, index: 0),
                let text = columnText(stmt, index: 1),
                let obj = try? JSONValue.parse(string: text).objectValue,
                let display = try? SourceDisplay.fromJSON(obj)
            else { continue }
            result[source] = display
        }
        return result
    }

    // MARK: - Favorites

    fileprivate func loadFavoritesSnapshot() throws -> FavoritesSnapshot {
        var lists: [FavoriteList] = []
        do {
            let stmt = try prepare("SELECT id, name FROM favorite_lists ORDER BY sort_order ASC, id ASC;")
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = Int(sqlite3_column_int64(stmt, 0))
                let name = columnText(stmt, index: 1) ?? ""
                lists.append(FavoriteList(id: id, name: name))
            }
        }

        var comics: [FavoriteComic] = []
        var summaries: [String: ComicSummary] = [:]
        do {
            let stmt = try prepare(
                """
                SELECT fc.source, fc.comic_id, fc.title, fc.metadata, fc.added_at, cs.content_json
                FROM favorite_comics fc
                LEFT JOIN comic_snapshots cs
                    ON cs.source = fc.source AND cs.comic_id = fc.comic_id
                ORDER BY fc.added_at DESC;
                """
            )
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let source = columnText(stmt, index: 0) ?? ""
                let comicId = columnText(stmt, index: 1) ?? ""
                let rawTitle = columnText(stmt, index: 2) ?? ""
                let metadata = columnText(stmt, index: 3)
                let addedAt = sqlite3_column_int64(stmt, 4)
                let snapshotJson = columnText(stmt, index: 5)
                let resolvedSummary: ComicSummary? =
                    [snapshotJson, metadata].compactMap { $0 }.lazy.compactMap { raw in
                        guard let obj = try? JSONValue.parse(string: raw).objectValue else { return nil }
                        return try? ComicSummary.fromJSON(sourceId: source, obj)
                    }.first
                let title = resolvedSummary?.title ?? rawTitle
                let comic = FavoriteComic(source: source, comicId: comicId, title: title, addedAt: addedAt)
                comics.append(comic)
                if let resolvedSummary {
                    summaries[comic.identity.key] = resolvedSummary
                }
            }
        }

        var memberships: [FavoriteMembership] = []
        var customOrders: [Int: [String]] = [:]
        do {
            let stmt = try prepare(
                """
                SELECT list_id, source, comic_id, added_at
                FROM favorite_memberships
                ORDER BY list_id ASC, sort_order ASC, added_at DESC;
                """
            )
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let listId = Int(sqlite3_column_int64(stmt, 0))
                let source = columnText(stmt, index: 1) ?? ""
                let comicId = columnText(stmt, index: 2) ?? ""
                let addedAt = sqlite3_column_int64(stmt, 3)
                let m = FavoriteMembership(listId: listId, source: source, comicId: comicId, addedAt: addedAt)
                memberships.append(m)
                customOrders[listId, default: []].append(m.identity.key)
            }
        }

        var lastVisitedListId: Int?
        do {
            let stmt = try prepare("SELECT last_visited_list_id FROM favorite_settings WHERE id IN (0, 1) ORDER BY id ASC LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                lastVisitedListId = Int(sqlite3_column_int64(stmt, 0))
            }
        }

        return FavoritesSnapshot(
            lists: lists,
            comics: comics,
            memberships: memberships,
            lastVisitedListId: lastVisitedListId,
            summaries: summaries,
            customOrders: customOrders
        )
    }

    private func notifyFavorites() {
        guard !favoritesWatchers.isEmpty, let snap = try? loadFavoritesSnapshot() else { return }
        for c in favoritesWatchers.values { c.yield(snap) }
    }

    fileprivate func watchFavorites() -> AsyncStream<FavoritesSnapshot> {
        let id = UUID()
        return AsyncStream { continuation in
            favoritesWatchers[id] = continuation
            if let snap = try? loadFavoritesSnapshot() {
                continuation.yield(snap)
            }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeFavoritesWatcher(id) }
            }
        }
    }

    private func removeFavoritesWatcher(_ id: UUID) {
        favoritesWatchers.removeValue(forKey: id)
    }

    fileprivate func createFavoriteList(name: String) throws -> Int {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LibraryValidationError("收藏夹名称不能为空")
        }
        let sortStmt = try prepare("SELECT COALESCE(MAX(sort_order), -1) + 1 FROM favorite_lists;")
        var nextOrder: Int64 = 0
        if sqlite3_step(sortStmt) == SQLITE_ROW {
            nextOrder = sqlite3_column_int64(sortStmt, 0)
        }
        sqlite3_finalize(sortStmt)

        let stmt = try prepare("INSERT INTO favorite_lists (name, sort_order) VALUES (?, ?);")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: trimmed)
        bindInt(stmt, index: 2, value: nextOrder)
        try stepDone(stmt)
        let id = Int(sqlite3_last_insert_rowid(try requireDB()))
        notifyFavorites()
        return id
    }

    fileprivate func renameFavoriteList(id: Int, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LibraryValidationError("收藏夹名称不能为空")
        }
        let stmt = try prepare("UPDATE favorite_lists SET name = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: trimmed)
        bindInt(stmt, index: 2, value: Int64(id))
        try stepDone(stmt)
        notifyFavorites()
    }

    fileprivate func deleteFavoriteList(id: Int) throws {
        try inTransaction {
            let delMembers = try prepare("DELETE FROM favorite_memberships WHERE list_id = ?;")
            defer { sqlite3_finalize(delMembers) }
            bindInt(delMembers, index: 1, value: Int64(id))
            try stepDone(delMembers)

            let delList = try prepare("DELETE FROM favorite_lists WHERE id = ?;")
            defer { sqlite3_finalize(delList) }
            bindInt(delList, index: 1, value: Int64(id))
            try stepDone(delList)

            let clearLast = try prepare(
                "UPDATE favorite_settings SET last_visited_list_id = NULL WHERE id IN (0, 1) AND last_visited_list_id = ?;"
            )
            defer { sqlite3_finalize(clearLast) }
            bindInt(clearLast, index: 1, value: Int64(id))
            try stepDone(clearLast)

            try exec(
                """
                DELETE FROM favorite_comics
                WHERE NOT EXISTS (
                    SELECT 1 FROM favorite_memberships fm
                    WHERE fm.source = favorite_comics.source AND fm.comic_id = favorite_comics.comic_id
                );
                """
            )
        }
        notifyFavorites()
    }

    fileprivate func reorderFavoriteLists(ids: [Int]) throws {
        try inTransaction {
            let stmt = try prepare("UPDATE favorite_lists SET sort_order = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for (index, id) in ids.enumerated() {
                sqlite3_reset(stmt)
                bindInt(stmt, index: 1, value: Int64(index))
                bindInt(stmt, index: 2, value: Int64(id))
                try stepDone(stmt)
            }
        }
        notifyFavorites()
    }

    fileprivate func rememberFavoriteList(id: Int?) throws {
        try inTransaction {
            try exec("DELETE FROM favorite_settings WHERE id = 1;")
            let stmt = try prepare(
                """
                INSERT INTO favorite_settings (id, last_visited_list_id)
                VALUES (0, ?)
                ON CONFLICT(id) DO UPDATE SET last_visited_list_id = excluded.last_visited_list_id;
                """
            )
            defer { sqlite3_finalize(stmt) }
            bindInt(stmt, index: 1, value: id.map(Int64.init))
            try stepDone(stmt)
        }
        notifyFavorites()
    }

    private func nextMembershipSortOrder(listId: Int) throws -> Int64 {
        let stmt = try prepare("SELECT COALESCE(MAX(sort_order), -1) + 1 FROM favorite_memberships WHERE list_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindInt(stmt, index: 1, value: Int64(listId))
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return 0
    }

    private func cleanupOrphanFavoriteComics() throws {
        try exec(
            """
            DELETE FROM favorite_comics
            WHERE NOT EXISTS (
                SELECT 1 FROM favorite_memberships fm
                WHERE fm.source = favorite_comics.source AND fm.comic_id = favorite_comics.comic_id
            );
            """
        )
    }

    fileprivate func addFavoriteComic(_ item: FavoriteItem, to listIds: Set<Int>) throws {
        guard !listIds.isEmpty else { return }
        let now = nextTimestampMicros()
        let meta = try item.summary.map { try JSONValue.object($0.toJSON()).encodeString() }
        try inTransaction {
            if let summary = item.summary {
                try saveSnapshot(summary)
            }
            let upsert = try prepare(
                """
                INSERT INTO favorite_comics (source, comic_id, title, metadata, added_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(source, comic_id) DO UPDATE SET
                    title = excluded.title,
                    metadata = COALESCE(excluded.metadata, favorite_comics.metadata);
                """
            )
            defer { sqlite3_finalize(upsert) }
            bindText(upsert, index: 1, value: item.identity.source)
            bindText(upsert, index: 2, value: item.identity.id)
            bindText(upsert, index: 3, value: item.title)
            bindText(upsert, index: 4, value: meta)
            bindInt(upsert, index: 5, value: now)
            try stepDone(upsert)

            let member = try prepare(
                """
                INSERT OR IGNORE INTO favorite_memberships (sort_order, list_id, source, comic_id, added_at)
                VALUES (?, ?, ?, ?, ?);
                """
            )
            defer { sqlite3_finalize(member) }
            for listId in listIds {
                let order = try nextMembershipSortOrder(listId: listId)
                sqlite3_reset(member)
                bindInt(member, index: 1, value: order)
                bindInt(member, index: 2, value: Int64(listId))
                bindText(member, index: 3, value: item.identity.source)
                bindText(member, index: 4, value: item.identity.id)
                bindInt(member, index: 5, value: now)
                try stepDone(member)
            }
        }
        notifyFavorites()
    }

    fileprivate func setFavoriteComicLists(_ item: FavoriteItem, listIds: Set<Int>) throws {
        try inTransaction {
            let del = try prepare("DELETE FROM favorite_memberships WHERE source = ? AND comic_id = ?;")
            defer { sqlite3_finalize(del) }
            bindText(del, index: 1, value: item.identity.source)
            bindText(del, index: 2, value: item.identity.id)
            try stepDone(del)

            if listIds.isEmpty {
                try cleanupOrphanFavoriteComics()
                return
            }

            if let summary = item.summary {
                try saveSnapshot(summary)
            }
            let now = nextTimestampMicros()
            let meta = try item.summary.map { try JSONValue.object($0.toJSON()).encodeString() }
            let upsert = try prepare(
                """
                INSERT INTO favorite_comics (source, comic_id, title, metadata, added_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(source, comic_id) DO UPDATE SET
                    title = excluded.title,
                    metadata = COALESCE(excluded.metadata, favorite_comics.metadata);
                """
            )
            defer { sqlite3_finalize(upsert) }
            bindText(upsert, index: 1, value: item.identity.source)
            bindText(upsert, index: 2, value: item.identity.id)
            bindText(upsert, index: 3, value: item.title)
            bindText(upsert, index: 4, value: meta)
            bindInt(upsert, index: 5, value: now)
            try stepDone(upsert)

            let member = try prepare(
                """
                INSERT OR IGNORE INTO favorite_memberships (sort_order, list_id, source, comic_id, added_at)
                VALUES (?, ?, ?, ?, ?);
                """
            )
            defer { sqlite3_finalize(member) }
            for listId in listIds {
                let order = try nextMembershipSortOrder(listId: listId)
                sqlite3_reset(member)
                bindInt(member, index: 1, value: order)
                bindInt(member, index: 2, value: Int64(listId))
                bindText(member, index: 3, value: item.identity.source)
                bindText(member, index: 4, value: item.identity.id)
                bindInt(member, index: 5, value: now)
                try stepDone(member)
            }
        }
        notifyFavorites()
    }

    fileprivate func removeFavoriteComic(identity: ComicIdentity, from listId: Int?) throws {
        try inTransaction {
            if let listId {
                let del = try prepare(
                    "DELETE FROM favorite_memberships WHERE list_id = ? AND source = ? AND comic_id = ?;"
                )
                defer { sqlite3_finalize(del) }
                bindInt(del, index: 1, value: Int64(listId))
                bindText(del, index: 2, value: identity.source)
                bindText(del, index: 3, value: identity.id)
                try stepDone(del)
                try cleanupOrphanFavoriteComics()
            } else {
                let delMembers = try prepare(
                    "DELETE FROM favorite_memberships WHERE source = ? AND comic_id = ?;"
                )
                defer { sqlite3_finalize(delMembers) }
                bindText(delMembers, index: 1, value: identity.source)
                bindText(delMembers, index: 2, value: identity.id)
                try stepDone(delMembers)

                let delComic = try prepare("DELETE FROM favorite_comics WHERE source = ? AND comic_id = ?;")
                defer { sqlite3_finalize(delComic) }
                bindText(delComic, index: 1, value: identity.source)
                bindText(delComic, index: 2, value: identity.id)
                try stepDone(delComic)
            }
        }
        notifyFavorites()
    }

    fileprivate func reorderFavoriteComics(listId: Int, keys: [String]) throws {
        try inTransaction {
            let stmt = try prepare(
                "UPDATE favorite_memberships SET sort_order = ? WHERE list_id = ? AND source = ? AND comic_id = ?;"
            )
            defer { sqlite3_finalize(stmt) }
            for (index, key) in keys.enumerated() {
                guard let pair = try? JSONValue.parse(string: key).arrayValue,
                    pair.count == 2,
                    let source = pair[0].stringValue,
                    let comicId = pair[1].stringValue
                else { continue }
                sqlite3_reset(stmt)
                bindInt(stmt, index: 1, value: Int64(index))
                bindInt(stmt, index: 2, value: Int64(listId))
                bindText(stmt, index: 3, value: source)
                bindText(stmt, index: 4, value: comicId)
                try stepDone(stmt)
            }
        }
        notifyFavorites()
    }

    fileprivate func loadFavoriteView(key: String) throws -> FavoriteViewSettings {
        let stmt = try prepare(#"SELECT data FROM favorite_views WHERE "key" = ?;"#)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return FavoriteViewSettings()
        }
        return FavoriteViewSettings.decode(columnText(stmt, index: 0))
    }

    fileprivate func saveFavoriteView(key: String, settings: FavoriteViewSettings) throws {
        let stmt = try prepare(
            """
            INSERT INTO favorite_views ("key", data)
            VALUES (?, ?)
            ON CONFLICT("key") DO UPDATE SET data = excluded.data;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        bindText(stmt, index: 2, value: settings.encodeString())
        try stepDone(stmt)
    }

    private func loadAllFavoriteViews() throws -> [String: FavoriteViewSettings] {
        let stmt = try prepare(#"SELECT "key", data FROM favorite_views;"#)
        defer { sqlite3_finalize(stmt) }
        var result: [String: FavoriteViewSettings] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let key = columnText(stmt, index: 0) {
                result[key] = FavoriteViewSettings.decode(columnText(stmt, index: 1))
            }
        }
        return result
    }

    // MARK: - History

    fileprivate func listHistory() throws -> [HistoryEntry] {
        let sql = """
            SELECT rh.source, rh.comic_id, rh.chapter_id, rh.chapter_number, rh.has_multiple_chapters,
                   rh.title, rh.comic_title, COALESCE(cs.content_json, rh.summary_json), rh.cover_url,
                   rh.page_count, rh.page_index, rh.page_offset, rh.completed, rh.last_read_at_micros
            FROM reading_history rh
            LEFT JOIN comic_snapshots cs
                ON cs.source = rh.source AND cs.comic_id = rh.comic_id
            ORDER BY rh.last_read_at_micros DESC;
            """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [HistoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(readHistoryRow(stmt))
        }
        return result
    }

    private func readHistoryRow(_ stmt: OpaquePointer) -> HistoryEntry {
        let source = columnText(stmt, index: 0) ?? ""
        let comicId = columnText(stmt, index: 1) ?? ""
        let chapterId = columnText(stmt, index: 2) ?? ""
        let chapterNumber = Int(sqlite3_column_int64(stmt, 3))
        let hasMultiple = sqlite3_column_int64(stmt, 4) != 0
        let title = columnText(stmt, index: 5) ?? ""
        let comicTitle = columnText(stmt, index: 6)
        let summaryJson = columnText(stmt, index: 7)
        let coverUrl = columnText(stmt, index: 8)
        let pageCount = Int(sqlite3_column_int64(stmt, 9))
        let pageIndex = Int(sqlite3_column_int64(stmt, 10))
        let pageOffset = sqlite3_column_double(stmt, 11)
        let completed = sqlite3_column_int64(stmt, 12) != 0
        let micros = sqlite3_column_int64(stmt, 13)
        let snapshot = PersistenceHydration.decodeSnapshot(sourceId: source, json: summaryJson)
        let raw = HistoryEntry(
            identity: ComicIdentity(source, comicId),
            chapterId: chapterId,
            chapterNumber: chapterNumber,
            hasMultipleChapters: hasMultiple,
            title: title,
            comicTitle: comicTitle,
            coverUrl: coverUrl,
            snapshot: nil,
            pageCount: pageCount,
            position: ReadingPosition(pageIndex: pageIndex, pageOffset: pageOffset, completed: completed),
            lastReadAt: Date(timeIntervalSince1970: Double(micros) / 1_000_000.0)
        )
        return PersistenceHydration.hydrateHistory(raw, snapshot: snapshot)
    }

    private func notifyHistory() {
        guard !historyWatchers.isEmpty, let list = try? listHistory() else { return }
        for c in historyWatchers.values { c.yield(list) }
    }

    fileprivate func watchHistory() -> AsyncStream<[HistoryEntry]> {
        let id = UUID()
        return AsyncStream { continuation in
            historyWatchers[id] = continuation
            if let list = try? listHistory() { continuation.yield(list) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeHistoryWatcher(id) }
            }
        }
    }

    private func removeHistoryWatcher(_ id: UUID) {
        historyWatchers.removeValue(forKey: id)
    }

    fileprivate func findHistory(identity: ComicIdentity) throws -> HistoryEntry? {
        let sql = """
            SELECT rh.source, rh.comic_id, rh.chapter_id, rh.chapter_number, rh.has_multiple_chapters,
                   rh.title, rh.comic_title, COALESCE(cs.content_json, rh.summary_json), rh.cover_url,
                   rh.page_count, rh.page_index, rh.page_offset, rh.completed, rh.last_read_at_micros
            FROM reading_history rh
            LEFT JOIN comic_snapshots cs
                ON cs.source = rh.source AND cs.comic_id = rh.comic_id
            WHERE rh.source = ? AND rh.comic_id = ?;
            """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: identity.source)
        bindText(stmt, index: 2, value: identity.id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readHistoryRow(stmt)
    }

    fileprivate func saveHistory(_ entry: HistoryEntry) throws {
        let sql = """
            INSERT INTO reading_history (
                source, comic_id, chapter_id, chapter_number, has_multiple_chapters,
                title, comic_title, summary_json, cover_url, page_count, page_index,
                page_offset, completed, last_read_at_micros
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(source, comic_id) DO UPDATE SET
                chapter_id = excluded.chapter_id,
                chapter_number = excluded.chapter_number,
                has_multiple_chapters = excluded.has_multiple_chapters,
                title = excluded.title,
                comic_title = excluded.comic_title,
                summary_json = excluded.summary_json,
                cover_url = excluded.cover_url,
                page_count = excluded.page_count,
                page_index = excluded.page_index,
                page_offset = excluded.page_offset,
                completed = excluded.completed,
                last_read_at_micros = excluded.last_read_at_micros;
            """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        let summaryJson = try entry.snapshot.map { try JSONValue.object($0.toJSON()).encodeString() }
        bindText(stmt, index: 1, value: entry.identity.source)
        bindText(stmt, index: 2, value: entry.identity.id)
        bindText(stmt, index: 3, value: entry.chapterId)
        bindInt(stmt, index: 4, value: Int64(entry.chapterNumber))
        bindInt(stmt, index: 5, value: entry.hasMultipleChapters ? 1 : 0)
        bindText(stmt, index: 6, value: entry.title)
        bindText(stmt, index: 7, value: entry.comicTitle)
        bindText(stmt, index: 8, value: summaryJson)
        bindText(stmt, index: 9, value: entry.coverUrl)
        bindInt(stmt, index: 10, value: Int64(entry.pageCount))
        bindInt(stmt, index: 11, value: Int64(entry.pageIndex))
        sqlite3_bind_double(stmt, 12, entry.pageOffset)
        bindInt(stmt, index: 13, value: entry.completed ? 1 : 0)
        bindInt(stmt, index: 14, value: Int64(entry.lastReadAt.timeIntervalSince1970 * 1_000_000.0))
        try stepDone(stmt)
        notifyHistory()
    }

    fileprivate func deleteHistory(identities: [ComicIdentity]) throws {
        try inTransaction {
            let stmt = try prepare("DELETE FROM reading_history WHERE source = ? AND comic_id = ?;")
            defer { sqlite3_finalize(stmt) }
            for identity in identities {
                sqlite3_reset(stmt)
                bindText(stmt, index: 1, value: identity.source)
                bindText(stmt, index: 2, value: identity.id)
                try stepDone(stmt)
            }
        }
        notifyHistory()
    }

    // MARK: - Read Later

    fileprivate func listReadLater() throws -> [ReadLaterEntry] {
        let sql = """
            SELECT rl.source, rl.comic_id, rl.title, COALESCE(cs.content_json, rl.summary_json),
                   rl.cover_url, rl.added_at_micros
            FROM read_later_comics rl
            LEFT JOIN comic_snapshots cs
                ON cs.source = rl.source AND cs.comic_id = rl.comic_id
            ORDER BY rl.added_at_micros DESC;
            """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var result: [ReadLaterEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let source = columnText(stmt, index: 0) ?? ""
            let comicId = columnText(stmt, index: 1) ?? ""
            let title = columnText(stmt, index: 2) ?? ""
            let summaryJson = columnText(stmt, index: 3)
            let coverUrl = columnText(stmt, index: 4)
            let micros = sqlite3_column_int64(stmt, 5)
            let snapshot = PersistenceHydration.decodeSnapshot(sourceId: source, json: summaryJson)
            let raw = ReadLaterEntry(
                identity: ComicIdentity(source, comicId),
                title: title,
                coverUrl: coverUrl,
                snapshot: nil,
                addedAt: Date(timeIntervalSince1970: Double(micros) / 1_000_000.0)
            )
            result.append(PersistenceHydration.hydrateReadLater(raw, snapshot: snapshot))
        }
        return result
    }

    private func notifyReadLater() {
        guard !readLaterWatchers.isEmpty, let list = try? listReadLater() else { return }
        for c in readLaterWatchers.values { c.yield(list) }
    }

    fileprivate func watchReadLater() -> AsyncStream<[ReadLaterEntry]> {
        let id = UUID()
        return AsyncStream { continuation in
            readLaterWatchers[id] = continuation
            if let list = try? listReadLater() { continuation.yield(list) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeReadLaterWatcher(id) }
            }
        }
    }

    private func removeReadLaterWatcher(_ id: UUID) {
        readLaterWatchers.removeValue(forKey: id)
    }

    fileprivate func addReadLater(_ entry: ReadLaterEntry) throws {
        let sql = """
            INSERT INTO read_later_comics (source, comic_id, title, summary_json, cover_url, added_at_micros)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(source, comic_id) DO UPDATE SET
                title = excluded.title,
                summary_json = excluded.summary_json,
                cover_url = excluded.cover_url,
                added_at_micros = excluded.added_at_micros;
            """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        let summaryJson = try entry.snapshot.map { try JSONValue.object($0.toJSON()).encodeString() }
        bindText(stmt, index: 1, value: entry.identity.source)
        bindText(stmt, index: 2, value: entry.identity.id)
        bindText(stmt, index: 3, value: entry.title)
        bindText(stmt, index: 4, value: summaryJson)
        bindText(stmt, index: 5, value: entry.coverUrl)
        bindInt(stmt, index: 6, value: Int64(entry.addedAt.timeIntervalSince1970 * 1_000_000.0))
        try stepDone(stmt)
        notifyReadLater()
    }

    fileprivate func deleteReadLater(identities: [ComicIdentity]) throws {
        try inTransaction {
            let stmt = try prepare("DELETE FROM read_later_comics WHERE source = ? AND comic_id = ?;")
            defer { sqlite3_finalize(stmt) }
            for identity in identities {
                sqlite3_reset(stmt)
                bindText(stmt, index: 1, value: identity.source)
                bindText(stmt, index: 2, value: identity.id)
                try stepDone(stmt)
            }
        }
        notifyReadLater()
    }

    // MARK: - Following

    fileprivate func listFollowing() throws -> [FollowingEntry] {
        let stmt = try prepare("SELECT metadata FROM following_comics;")
        defer { sqlite3_finalize(stmt) }
        var result: [FollowingEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = columnText(stmt, index: 0),
                let obj = try? JSONValue.parse(string: text).objectValue,
                let entry = try? FollowingEntry.fromJSON(obj)
            {
                result.append(entry)
            }
        }
        return result.sorted { $0.addedAt > $1.addedAt }
    }

    private func notifyFollowing() {
        guard !followingWatchers.isEmpty, let list = try? listFollowing() else { return }
        for c in followingWatchers.values { c.yield(list) }
    }

    fileprivate func watchFollowing() -> AsyncStream<[FollowingEntry]> {
        let id = UUID()
        return AsyncStream { continuation in
            followingWatchers[id] = continuation
            if let list = try? listFollowing() { continuation.yield(list) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeFollowingWatcher(id) }
            }
        }
    }

    private func removeFollowingWatcher(_ id: UUID) {
        followingWatchers.removeValue(forKey: id)
    }

    fileprivate func upsertFollowing(_ entry: FollowingEntry) throws {
        let stmt = try prepare(
            """
            INSERT INTO following_comics (source, comic_id, metadata)
            VALUES (?, ?, ?)
            ON CONFLICT(source, comic_id) DO UPDATE SET metadata = excluded.metadata;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: entry.comic.sourceId)
        bindText(stmt, index: 2, value: entry.comic.id)
        bindText(stmt, index: 3, value: try JSONValue.object(entry.toJSON()).encodeString())
        try stepDone(stmt)
        notifyFollowing()
    }

    fileprivate func deleteFollowing(identities: [ComicIdentity]) throws {
        try inTransaction {
            let stmt = try prepare("DELETE FROM following_comics WHERE source = ? AND comic_id = ?;")
            defer { sqlite3_finalize(stmt) }
            for identity in identities {
                sqlite3_reset(stmt)
                bindText(stmt, index: 1, value: identity.source)
                bindText(stmt, index: 2, value: identity.id)
                try stepDone(stmt)
            }
        }
        notifyFollowing()
    }

    // MARK: - Image Favorites

    fileprivate func listImageFavorites() throws -> [ImageFavorite] {
        let stmt = try prepare("SELECT metadata FROM image_favorites ORDER BY added_at DESC;")
        defer { sqlite3_finalize(stmt) }
        var result: [ImageFavorite] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = columnText(stmt, index: 0),
                let obj = try? JSONValue.parse(string: text).objectValue,
                let item = try? ImageFavorite.fromJSON(obj)
            {
                result.append(item)
            }
        }
        return result
    }

    private func notifyImageFavorites() {
        guard !imageFavoritesWatchers.isEmpty, let list = try? listImageFavorites() else { return }
        for c in imageFavoritesWatchers.values { c.yield(list) }
    }

    fileprivate func watchImageFavorites() -> AsyncStream<[ImageFavorite]> {
        let id = UUID()
        return AsyncStream { continuation in
            imageFavoritesWatchers[id] = continuation
            if let list = try? listImageFavorites() { continuation.yield(list) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeImageFavoritesWatcher(id) }
            }
        }
    }

    private func removeImageFavoritesWatcher(_ id: UUID) {
        imageFavoritesWatchers.removeValue(forKey: id)
    }

    fileprivate func containsImageFavorite(key: String) throws -> Bool {
        let stmt = try prepare(#"SELECT 1 FROM image_favorites WHERE "key" = ? LIMIT 1;"#)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    fileprivate func addImageFavorite(_ item: ImageFavorite) throws {
        let stmt = try prepare(
            """
            INSERT INTO image_favorites ("key", metadata, added_at)
            VALUES (?, ?, ?)
            ON CONFLICT("key") DO UPDATE SET
                metadata = excluded.metadata,
                added_at = excluded.added_at;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: item.key)
        bindText(stmt, index: 2, value: try JSONValue.object(item.toJSON()).encodeString())
        bindInt(stmt, index: 3, value: Int64(item.addedAt.timeIntervalSince1970 * 1_000_000.0))
        try stepDone(stmt)
        notifyImageFavorites()
    }

    fileprivate func removeImageFavorites(keys: [String]) throws {
        try inTransaction {
            let stmt = try prepare(#"DELETE FROM image_favorites WHERE "key" = ?;"#)
            defer { sqlite3_finalize(stmt) }
            for key in keys {
                sqlite3_reset(stmt)
                bindText(stmt, index: 1, value: key)
                try stepDone(stmt)
            }
        }
        notifyImageFavorites()
    }

    // MARK: - Imported Comics

    fileprivate func listImportedComics() throws -> [ImportedComic] {
        let stmt = try prepare(
            "SELECT id, title, page_count, imported_at, chapters FROM local_comics ORDER BY imported_at DESC;"
        )
        defer { sqlite3_finalize(stmt) }
        var result: [ImportedComic] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let comic = readImportedComicRow(stmt) {
                result.append(comic)
            }
        }
        return result
    }

    private func readImportedComicRow(_ stmt: OpaquePointer) -> ImportedComic? {
        guard let id = columnText(stmt, index: 0),
            let title = columnText(stmt, index: 1),
            let payload = columnText(stmt, index: 4)
        else { return nil }
        let pageCount = Int(sqlite3_column_int64(stmt, 2))
        let rawImportedAt = sqlite3_column_int64(stmt, 3)
        // Flutter stores Drift DateTimeColumn as Unix seconds; gracefully read legacy iOS microsecond rows.
        let importedSeconds: Double =
            rawImportedAt > 10_000_000_000 ? Double(rawImportedAt) / 1_000_000.0 : Double(rawImportedAt)
        let importedAt = Date(timeIntervalSince1970: importedSeconds)
        var chapters: [ImportedChapterInfo] = []
        var metadata = ComicMetadata()
        if let parsed = try? JSONValue.parse(string: payload) {
            if let arr = parsed.arrayValue {
                chapters = arr.compactMap { $0.objectValue }.compactMap { try? ImportedChapterInfo.fromJSON($0) }
            } else if let obj = parsed.objectValue {
                if let arr = obj["chapters"]?.arrayValue {
                    chapters = arr.compactMap { $0.objectValue }.compactMap { try? ImportedChapterInfo.fromJSON($0) }
                }
                if let metaObj = obj["metadata"]?.objectValue {
                    metadata = (try? ComicMetadata.fromJSON(metaObj)) ?? ComicMetadata()
                }
            }
        }
        return ImportedComic(
            id: id,
            title: title,
            pageCount: pageCount,
            importedAt: importedAt,
            chapters: chapters,
            metadata: metadata
        )
    }

    private func notifyImportedComics() {
        guard !importedComicsWatchers.isEmpty, let list = try? listImportedComics() else { return }
        for c in importedComicsWatchers.values { c.yield(list) }
    }

    fileprivate func watchImportedComics() -> AsyncStream<[ImportedComic]> {
        let id = UUID()
        return AsyncStream { continuation in
            importedComicsWatchers[id] = continuation
            if let list = try? listImportedComics() { continuation.yield(list) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeImportedComicsWatcher(id) }
            }
        }
    }

    private func removeImportedComicsWatcher(_ id: UUID) {
        importedComicsWatchers.removeValue(forKey: id)
    }

    fileprivate func findImportedComic(id: String) throws -> ImportedComic? {
        let stmt = try prepare(
            "SELECT id, title, page_count, imported_at, chapters FROM local_comics WHERE id = ?;"
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readImportedComicRow(stmt)
    }

    fileprivate func saveImportedComic(_ comic: ImportedComic) throws {
        let payload = JSONValue.object([
            "chapters": .array(comic.chapters.map { .object($0.toJSON()) }),
            "metadata": .object(comic.metadata.toJSON()),
        ])
        let stmt = try prepare(
            """
            INSERT INTO local_comics (id, title, page_count, imported_at, chapters)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                page_count = excluded.page_count,
                imported_at = excluded.imported_at,
                chapters = excluded.chapters;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: comic.id)
        bindText(stmt, index: 2, value: comic.title)
        bindInt(stmt, index: 3, value: Int64(comic.pageCount))
        bindInt(stmt, index: 4, value: Int64(comic.importedAt.timeIntervalSince1970))
        bindText(stmt, index: 5, value: try payload.encodeString())
        try stepDone(stmt)
        notifyImportedComics()
    }

    fileprivate func deleteImportedComic(id: String) throws {
        try inTransaction {
            let stmt = try prepare("DELETE FROM local_comics WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id)
            try stepDone(stmt)

            let delHistory = try prepare("DELETE FROM reading_history WHERE source = 'local' AND comic_id = ?;")
            defer { sqlite3_finalize(delHistory) }
            bindText(delHistory, index: 1, value: id)
            try stepDone(delHistory)
        }
        notifyImportedComics()
        notifyHistory()
    }

    // MARK: - Downloads

    fileprivate func listDownloadTasks() throws -> [DownloadTask] {
        let stmt = try prepare("SELECT id, metadata, state, page_count, error FROM download_tasks;")
        defer { sqlite3_finalize(stmt) }
        var tasks: [DownloadTask] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = columnText(stmt, index: 0),
                let metadata = columnText(stmt, index: 1),
                let stateRaw = columnText(stmt, index: 2)
            else { continue }
            let pageCount = Int(sqlite3_column_int64(stmt, 3))
            let error = columnText(stmt, index: 4)
            if let info = try? ChapterDownloadInfo.decode(id: id, metadata: metadata, count: pageCount),
                let state = DownloadState(rawValue: stateRaw)
            {
                tasks.append(DownloadTask(content: info, state: state, error: error))
            } else if let decoded = try? decodeJSON(DownloadTask.self, from: metadata) {
                tasks.append(decoded)
            }
        }
        return tasks
    }

    fileprivate func listDownloadedChapters() throws -> [ChapterDownloadInfo] {
        let stmt = try prepare("SELECT id, metadata, page_count FROM downloaded_chapters;")
        defer { sqlite3_finalize(stmt) }
        var items: [ChapterDownloadInfo] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = columnText(stmt, index: 0),
                let metadata = columnText(stmt, index: 1)
            else { continue }
            let pageCount = Int(sqlite3_column_int64(stmt, 2))
            if let info = try? ChapterDownloadInfo.decode(id: id, metadata: metadata, count: pageCount) {
                items.append(info)
            }
        }
        return items
    }

    fileprivate func upsertDownloadTask(_ task: DownloadTask) throws {
        let stmt = try prepare(
            """
            INSERT INTO download_tasks (id, metadata, state, page_count, error)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                metadata = excluded.metadata,
                state = excluded.state,
                page_count = excluded.page_count,
                error = excluded.error;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: task.id)
        bindText(stmt, index: 2, value: task.content.metadata)
        bindText(stmt, index: 3, value: task.state.rawValue)
        bindInt(stmt, index: 4, value: Int64(task.content.pageCount))
        bindText(stmt, index: 5, value: task.error)
        try stepDone(stmt)
    }

    fileprivate func removeDownloadTask(id: String) throws {
        let stmt = try prepare("DELETE FROM download_tasks WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        try stepDone(stmt)
    }

    fileprivate func reorderDownloadTasks(ids: [String]) throws {
        let existing = try listDownloadTasks()
        var byId: [String: DownloadTask] = [:]
        for task in existing { byId[task.id] = task }
        var ordered: [DownloadTask] = []
        for id in ids {
            if let task = byId.removeValue(forKey: id) {
                ordered.append(task)
            }
        }
        ordered.append(contentsOf: existing.filter { byId[$0.id] != nil })
        try inTransaction {
            try exec("DELETE FROM download_tasks;")
            for task in ordered {
                try upsertDownloadTask(task)
            }
        }
    }

    fileprivate func publishDownload(taskId: String, info: ChapterDownloadInfo) throws {
        try inTransaction {
            let del = try prepare("DELETE FROM download_tasks WHERE id = ?;")
            defer { sqlite3_finalize(del) }
            bindText(del, index: 1, value: taskId)
            try stepDone(del)

            let insert = try prepare(
                """
                INSERT INTO downloaded_chapters (id, metadata, page_count)
                VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    metadata = excluded.metadata,
                    page_count = excluded.page_count;
                """
            )
            defer { sqlite3_finalize(insert) }
            bindText(insert, index: 1, value: info.id)
            bindText(insert, index: 2, value: info.metadata)
            bindInt(insert, index: 3, value: Int64(info.pageCount))
            try stepDone(insert)
        }
    }

    fileprivate func deleteDownloaded(ids: [String]) throws {
        try inTransaction {
            let stmt = try prepare("DELETE FROM downloaded_chapters WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for id in ids {
                sqlite3_reset(stmt)
                bindText(stmt, index: 1, value: id)
                try stepDone(stmt)
            }
        }
    }

    // MARK: - Sources

    fileprivate func listSources() throws -> [StoredSourceRecord] {
        let stmt = try prepare(
            "SELECT id, manifest_json, script_name, enabled, sort_order, repository_url FROM sources ORDER BY sort_order ASC, id ASC;"
        )
        defer { sqlite3_finalize(stmt) }
        var result: [StoredSourceRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(
                StoredSourceRecord(
                    id: columnText(stmt, index: 0) ?? "",
                    manifestJson: columnText(stmt, index: 1) ?? "{}",
                    scriptName: columnText(stmt, index: 2) ?? "",
                    enabled: sqlite3_column_int64(stmt, 3) != 0,
                    sortOrder: Int(sqlite3_column_int64(stmt, 4)),
                    repositoryUrl: columnText(stmt, index: 5)
                ))
        }
        return result
    }

    fileprivate func upsertSource(_ source: StoredSourceRecord) throws {
        let stmt = try prepare(
            """
            INSERT INTO sources (id, manifest_json, script_name, enabled, sort_order, repository_url)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                manifest_json = excluded.manifest_json,
                script_name = excluded.script_name,
                enabled = excluded.enabled,
                sort_order = excluded.sort_order,
                repository_url = excluded.repository_url;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: source.id)
        bindText(stmt, index: 2, value: source.manifestJson)
        bindText(stmt, index: 3, value: source.scriptName)
        bindInt(stmt, index: 4, value: source.enabled ? 1 : 0)
        bindInt(stmt, index: 5, value: Int64(source.sortOrder))
        bindText(stmt, index: 6, value: source.repositoryUrl)
        try stepDone(stmt)
    }

    fileprivate func setSourceEnabled(id: String, enabled: Bool) throws {
        let stmt = try prepare("UPDATE sources SET enabled = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindInt(stmt, index: 1, value: enabled ? 1 : 0)
        bindText(stmt, index: 2, value: id)
        try stepDone(stmt)
    }

    fileprivate func reorderSources(ids: [String]) throws {
        try inTransaction {
            let stmt = try prepare("UPDATE sources SET sort_order = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for (index, id) in ids.enumerated() {
                sqlite3_reset(stmt)
                bindInt(stmt, index: 1, value: Int64(index))
                bindText(stmt, index: 2, value: id)
                try stepDone(stmt)
            }
        }
    }

    fileprivate func removeSource(id: String) throws {
        try inTransaction {
            for table in ["source_settings", "source_state"] {
                let stmt = try prepare("DELETE FROM \(table) WHERE source_id = ?;")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: id)
                try stepDone(stmt)
            }
            let stmt = try prepare("DELETE FROM sources WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id)
            try stepDone(stmt)
        }
    }

    fileprivate func loadSourceSettings(sourceId: String) throws -> [StoredSourceSetting] {
        let stmt = try prepare(
            #"SELECT source_id, "key", value_json, secret FROM source_settings WHERE source_id = ?;"#
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourceId)
        var result: [StoredSourceSetting] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(
                StoredSourceSetting(
                    sourceId: columnText(stmt, index: 0) ?? "",
                    key: columnText(stmt, index: 1) ?? "",
                    valueJson: columnText(stmt, index: 2),
                    secret: sqlite3_column_int64(stmt, 3) != 0
                ))
        }
        return result
    }

    private func loadAllSourceSettings() throws -> [StoredSourceSetting] {
        let stmt = try prepare(#"SELECT source_id, "key", value_json, secret FROM source_settings;"#)
        defer { sqlite3_finalize(stmt) }
        var result: [StoredSourceSetting] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(
                StoredSourceSetting(
                    sourceId: columnText(stmt, index: 0) ?? "",
                    key: columnText(stmt, index: 1) ?? "",
                    valueJson: columnText(stmt, index: 2),
                    secret: sqlite3_column_int64(stmt, 3) != 0
                ))
        }
        return result
    }

    fileprivate func saveSourceSetting(sourceId: String, key: String, value: JSONValue?, secret: Bool) throws {
        let stmt = try prepare(
            """
            INSERT INTO source_settings (source_id, "key", value_json, secret)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(source_id, "key") DO UPDATE SET
                value_json = excluded.value_json,
                secret = excluded.secret;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourceId)
        bindText(stmt, index: 2, value: key)
        bindText(stmt, index: 3, value: try value.map { try $0.encodeString() })
        bindInt(stmt, index: 4, value: secret ? 1 : 0)
        try stepDone(stmt)
    }

    fileprivate func loadSourceState(sourceId: String) throws -> [String: JSONValue] {
        let stmt = try prepare(#"SELECT "key", value_json FROM source_state WHERE source_id = ?;"#)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourceId)
        var result: [String: JSONValue] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let key = columnText(stmt, index: 0),
                let text = columnText(stmt, index: 1),
                let parsed = try? JSONValue.parse(string: text)
            else { continue }
            result[key] = parsed
        }
        return result
    }

    private func loadAllSourceState() throws -> [String: [String: JSONValue]] {
        let stmt = try prepare(#"SELECT source_id, "key", value_json FROM source_state;"#)
        defer { sqlite3_finalize(stmt) }
        var result: [String: [String: JSONValue]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let sourceId = columnText(stmt, index: 0),
                let key = columnText(stmt, index: 1),
                let text = columnText(stmt, index: 2),
                let parsed = try? JSONValue.parse(string: text)
            else { continue }
            result[sourceId, default: [:]][key] = parsed
        }
        return result
    }

    fileprivate func saveSourceState(sourceId: String, key: String, value: JSONValue) throws {
        let stmt = try prepare(
            """
            INSERT INTO source_state (source_id, "key", value_json)
            VALUES (?, ?, ?)
            ON CONFLICT(source_id, "key") DO UPDATE SET value_json = excluded.value_json;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourceId)
        bindText(stmt, index: 2, value: key)
        bindText(stmt, index: 3, value: try value.encodeString())
        try stepDone(stmt)
    }

    fileprivate func removeSourceState(sourceId: String, key: String) throws {
        let stmt = try prepare(#"DELETE FROM source_state WHERE source_id = ? AND "key" = ?;"#)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourceId)
        bindText(stmt, index: 2, value: key)
        try stepDone(stmt)
    }

    // MARK: - Source Repositories

    fileprivate func listSourceRepositories() throws -> [SourceRepositoryConfig] {
        let stmt = try prepare(
            "SELECT url, name, description, homepage, added_at FROM source_repositories ORDER BY added_at ASC, url ASC;"
        )
        defer { sqlite3_finalize(stmt) }
        var result: [SourceRepositoryConfig] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(
                SourceRepositoryConfig(
                    url: columnText(stmt, index: 0) ?? "",
                    name: columnText(stmt, index: 1) ?? "",
                    description: columnText(stmt, index: 2),
                    homepage: columnText(stmt, index: 3),
                    addedAt: sqlite3_column_int64(stmt, 4)
                )
            )
        }
        return result
    }

    fileprivate func saveSourceRepository(_ config: SourceRepositoryConfig) throws {
        let stmt = try prepare(
            """
            INSERT INTO source_repositories (url, name, description, homepage, added_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(url) DO UPDATE SET
                name = excluded.name,
                description = excluded.description,
                homepage = excluded.homepage,
                added_at = excluded.added_at;
            """
        )
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: config.url)
        bindText(stmt, index: 2, value: config.name)
        bindText(stmt, index: 3, value: config.description)
        bindText(stmt, index: 4, value: config.homepage)
        bindInt(stmt, index: 5, value: config.addedAt)
        try stepDone(stmt)
    }

    fileprivate func removeSourceRepository(url: String) throws {
        let stmt = try prepare("DELETE FROM source_repositories WHERE url = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: url)
        try stepDone(stmt)
    }

    fileprivate func replaceAllSourceRepositories(_ configs: [SourceRepositoryConfig]) throws {
        try inTransaction {
            try exec("DELETE FROM source_repositories;")
            for config in configs {
                try saveSourceRepository(config)
            }
        }
    }

    // MARK: - Backup Export / Restore

    fileprivate func exportAll() throws -> DatabaseBackupPayload {
        let favSnap = try loadFavoritesSnapshot()
        return DatabaseBackupPayload(
            schemaVersion: OhoSQLiteSchema.schemaVersion,
            snapshots: try loadAllSnapshots(),
            displays: try loadAllDisplays(),
            following: try listFollowing(),
            imageFavorites: try listImageFavorites(),
            favoriteLists: favSnap.lists,
            favoriteComics: favSnap.comics,
            favoriteMemberships: favSnap.memberships,
            favoriteCustomOrders: favSnap.customOrders,
            favoriteViews: try loadAllFavoriteViews(),
            lastVisitedListId: favSnap.lastVisitedListId,
            history: try listHistory(),
            readLater: try listReadLater(),
            localComics: try listImportedComics(),
            sources: try listSources(),
            sourceRepositories: try listSourceRepositories(),
            sourceSettings: try loadAllSourceSettings(),
            sourceState: try loadAllSourceState(),
            downloadTasks: try listDownloadTasks(),
            downloadedChapters: try listDownloadedChapters()
        )
    }

    fileprivate func restoreAll(_ payload: DatabaseBackupPayload, mode: BackupRestoreMode) throws {
        let backupTables = [
            "comic_snapshots",
            "source_displays",
            "following_comics",
            "image_favorites",
            "favorite_memberships",
            "favorite_comics",
            "favorite_lists",
            "favorite_views",
            "favorite_settings",
            "reading_history",
            "read_later_comics",
        ]
        try inTransaction {
            if mode == .overwrite {
                for table in backupTables {
                    try exec("DELETE FROM \(table);")
                }
            }
            for (_, summary) in payload.snapshots {
                try saveSnapshot(summary)
            }
            for (sourceId, display) in payload.displays {
                try saveDisplay(sourceId: sourceId, display: display)
            }
            for entry in payload.following {
                try upsertFollowing(entry)
            }
            for item in payload.imageFavorites {
                try addImageFavorite(item)
            }

            // Map backup favorite list IDs to local list IDs (name-based merge in `.merge` mode).
            var listIdMap: [Int: Int] = [:]
            if mode == .merge {
                let existingSnap = try loadFavoritesSnapshot()
                var existingByName: [String: Int] = [:]
                for existing in existingSnap.lists {
                    existingByName[existing.name] = existing.id
                }
                for list in payload.favoriteLists {
                    if let existingId = existingByName[list.name] {
                        listIdMap[list.id] = existingId
                    } else {
                        let newId = try createFavoriteList(name: list.name)
                        listIdMap[list.id] = newId
                        existingByName[list.name] = newId
                    }
                }
            } else {
                for (idx, list) in payload.favoriteLists.enumerated() {
                    let stmt = try prepare(
                        """
                        INSERT INTO favorite_lists (id, name, sort_order)
                        VALUES (?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET name = excluded.name, sort_order = excluded.sort_order;
                        """
                    )
                    defer { sqlite3_finalize(stmt) }
                    bindInt(stmt, index: 1, value: Int64(list.id))
                    bindText(stmt, index: 2, value: list.name)
                    bindInt(stmt, index: 3, value: Int64(idx))
                    try stepDone(stmt)
                    listIdMap[list.id] = list.id
                }
            }

            for comic in payload.favoriteComics {
                let metadataJson: String?
                if let snapshot = payload.snapshots[comic.identity.key] {
                    metadataJson = try? JSONValue.object(snapshot.toJSON()).encodeString()
                } else {
                    metadataJson = nil
                }
                let stmt = try prepare(
                    """
                    INSERT INTO favorite_comics (source, comic_id, title, metadata, added_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(source, comic_id) DO UPDATE SET
                        title = excluded.title,
                        metadata = COALESCE(excluded.metadata, favorite_comics.metadata),
                        added_at = MIN(favorite_comics.added_at, excluded.added_at);
                    """
                )
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: comic.source)
                bindText(stmt, index: 2, value: comic.comicId)
                bindText(stmt, index: 3, value: comic.title)
                bindText(stmt, index: 4, value: metadataJson)
                bindInt(stmt, index: 5, value: comic.addedAt)
                try stepDone(stmt)
            }
            for (idx, m) in payload.favoriteMemberships.enumerated() {
                let targetListId = listIdMap[m.listId] ?? m.listId
                let stmt = try prepare(
                    """
                    INSERT INTO favorite_memberships (sort_order, list_id, source, comic_id, added_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(list_id, source, comic_id) DO UPDATE SET
                        sort_order = excluded.sort_order,
                        added_at = excluded.added_at;
                    """
                )
                defer { sqlite3_finalize(stmt) }
                bindInt(stmt, index: 1, value: Int64(idx))
                bindInt(stmt, index: 2, value: Int64(targetListId))
                bindText(stmt, index: 3, value: m.source)
                bindText(stmt, index: 4, value: m.comicId)
                bindInt(stmt, index: 5, value: m.addedAt)
                try stepDone(stmt)
            }
            for (key, settings) in payload.favoriteViews {
                try saveFavoriteView(key: key, settings: settings)
            }
            if let lastId = payload.lastVisitedListId {
                try rememberFavoriteList(id: listIdMap[lastId] ?? lastId)
            }
            for entry in payload.history {
                if mode == .merge, let existing = try findHistory(identity: entry.identity),
                    existing.lastReadAt > entry.lastReadAt
                {
                    continue
                }
                try saveHistory(entry)
            }
            for entry in payload.readLater {
                try addReadLater(entry)
            }
            for comic in payload.localComics {
                try saveImportedComic(comic)
            }
            for source in payload.sources {
                try upsertSource(source)
            }
            for repo in payload.sourceRepositories {
                try saveSourceRepository(repo)
            }
            for setting in payload.sourceSettings {
                let value = setting.valueJson.flatMap { try? JSONValue.parse(string: $0) }
                try saveSourceSetting(
                    sourceId: setting.sourceId,
                    key: setting.key,
                    value: value,
                    secret: setting.secret
                )
            }
            for (sourceId, entries) in payload.sourceState {
                for (key, value) in entries {
                    try saveSourceState(sourceId: sourceId, key: key, value: value)
                }
            }
            for task in payload.downloadTasks {
                try upsertDownloadTask(task)
            }
            for info in payload.downloadedChapters {
                let stmt = try prepare(
                    """
                    INSERT INTO downloaded_chapters (id, metadata, page_count)
                    VALUES (?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        metadata = excluded.metadata,
                        page_count = excluded.page_count;
                    """
                )
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: info.id)
                bindText(stmt, index: 2, value: info.metadata)
                bindInt(stmt, index: 3, value: Int64(info.pageCount))
                try stepDone(stmt)
            }
        }
        notifyFavorites()
        notifyHistory()
        notifyReadLater()
        notifyFollowing()
        notifyImageFavorites()
        notifyImportedComics()
    }
}

// MARK: - Store Handle Wrappers

public struct SQLiteComicSnapshotsStore: ComicSnapshotsStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func saveSnapshot(_ summary: ComicSummary) async throws {
        try await database.saveSnapshot(summary)
    }
    public func loadSnapshot(identity: ComicIdentity) async throws -> ComicSummary? {
        try await database.loadSnapshot(identity: identity)
    }
    public func loadSnapshots(identities: [ComicIdentity]) async throws -> [String: ComicSummary] {
        try await database.loadSnapshots(identities: identities)
    }
    public func saveDisplay(sourceId: String, display: SourceDisplay) async throws {
        try await database.saveDisplay(sourceId: sourceId, display: display)
    }
    public func loadDisplay(sourceId: String) async throws -> SourceDisplay? {
        try await database.loadDisplay(sourceId: sourceId)
    }
    public func loadAllDisplays() async throws -> [String: SourceDisplay] {
        try await database.loadAllDisplays()
    }
}

public struct SQLiteFavoritesStore: FavoritesStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func loadSnapshot() async throws -> FavoritesSnapshot {
        try await database.loadFavoritesSnapshot()
    }
    public func watchSnapshot() -> AsyncStream<FavoritesSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                for await value in await database.watchFavorites() {
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func createList(name: String) async throws -> Int {
        try await database.createFavoriteList(name: name)
    }
    public func renameList(id: Int, name: String) async throws {
        try await database.renameFavoriteList(id: id, name: name)
    }
    public func deleteList(id: Int) async throws {
        try await database.deleteFavoriteList(id: id)
    }
    public func reorderLists(ids: [Int]) async throws {
        try await database.reorderFavoriteLists(ids: ids)
    }
    public func rememberList(id: Int?) async throws {
        try await database.rememberFavoriteList(id: id)
    }
    public func addComic(_ item: FavoriteItem, to listIds: Set<Int>) async throws {
        try await database.addFavoriteComic(item, to: listIds)
    }
    public func setComicLists(_ item: FavoriteItem, listIds: Set<Int>) async throws {
        try await database.setFavoriteComicLists(item, listIds: listIds)
    }
    public func removeComic(identity: ComicIdentity, from listId: Int?) async throws {
        try await database.removeFavoriteComic(identity: identity, from: listId)
    }
    public func reorderComics(listId: Int, keys: [String]) async throws {
        try await database.reorderFavoriteComics(listId: listId, keys: keys)
    }
    public func loadView(key: String) async throws -> FavoriteViewSettings {
        try await database.loadFavoriteView(key: key)
    }
    public func saveView(key: String, settings: FavoriteViewSettings) async throws {
        try await database.saveFavoriteView(key: key, settings: settings)
    }
}

public struct SQLiteHistoryStore: HistoryStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func list() async throws -> [HistoryEntry] {
        try await database.listHistory()
    }
    public func watch() -> AsyncStream<[HistoryEntry]> {
        AsyncStream { continuation in
            let task = Task {
                for await value in await database.watchHistory() {
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func find(identity: ComicIdentity) async throws -> HistoryEntry? {
        try await database.findHistory(identity: identity)
    }
    public func save(_ entry: HistoryEntry) async throws {
        try await database.saveHistory(entry)
    }
    public func delete(identities: [ComicIdentity]) async throws {
        try await database.deleteHistory(identities: identities)
    }
}

public struct SQLiteReadLaterStore: ReadLaterStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func list() async throws -> [ReadLaterEntry] {
        try await database.listReadLater()
    }
    public func watch() -> AsyncStream<[ReadLaterEntry]> {
        AsyncStream { continuation in
            let task = Task {
                for await value in await database.watchReadLater() {
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func add(_ entry: ReadLaterEntry) async throws {
        try await database.addReadLater(entry)
    }
    public func delete(identities: [ComicIdentity]) async throws {
        try await database.deleteReadLater(identities: identities)
    }
}

public struct SQLiteFollowingStore: FollowingStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func list() async throws -> [FollowingEntry] {
        try await database.listFollowing()
    }
    public func watch() -> AsyncStream<[FollowingEntry]> {
        AsyncStream { continuation in
            let task = Task {
                for await value in await database.watchFollowing() {
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func upsert(_ entry: FollowingEntry) async throws {
        try await database.upsertFollowing(entry)
    }
    public func delete(identities: [ComicIdentity]) async throws {
        try await database.deleteFollowing(identities: identities)
    }
}

public struct SQLiteImageFavoritesStore: ImageFavoritesStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func list() async throws -> [ImageFavorite] {
        try await database.listImageFavorites()
    }
    public func watch() -> AsyncStream<[ImageFavorite]> {
        AsyncStream { continuation in
            let task = Task {
                for await value in await database.watchImageFavorites() {
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func contains(key: String) async throws -> Bool {
        try await database.containsImageFavorite(key: key)
    }
    public func add(_ item: ImageFavorite) async throws {
        try await database.addImageFavorite(item)
    }
    public func remove(keys: [String]) async throws {
        try await database.removeImageFavorites(keys: keys)
    }
}

public struct SQLiteImportedComicsStore: ImportedComicsStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func list() async throws -> [ImportedComic] {
        try await database.listImportedComics()
    }
    public func watch() -> AsyncStream<[ImportedComic]> {
        AsyncStream { continuation in
            let task = Task {
                for await value in await database.watchImportedComics() {
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func find(id: String) async throws -> ImportedComic? {
        try await database.findImportedComic(id: id)
    }
    public func save(_ comic: ImportedComic) async throws {
        try await database.saveImportedComic(comic)
    }
    public func delete(id: String) async throws {
        try await database.deleteImportedComic(id: id)
    }
}

public struct SQLiteDownloadsStore: DownloadsStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func listTasks() async throws -> [DownloadTask] {
        try await database.listDownloadTasks()
    }
    public func listDownloaded() async throws -> [ChapterDownloadInfo] {
        try await database.listDownloadedChapters()
    }
    public func upsertTask(_ task: DownloadTask) async throws {
        try await database.upsertDownloadTask(task)
    }
    public func removeTask(id: String) async throws {
        try await database.removeDownloadTask(id: id)
    }
    public func reorderTasks(ids: [String]) async throws {
        try await database.reorderDownloadTasks(ids: ids)
    }
    public func publishDownload(taskId: String, info: ChapterDownloadInfo) async throws {
        try await database.publishDownload(taskId: taskId, info: info)
    }
    public func deleteDownloaded(ids: [String]) async throws {
        try await database.deleteDownloaded(ids: ids)
    }
}

public struct SQLiteSourcesStore: SourcesStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func listSources() async throws -> [StoredSourceRecord] {
        try await database.listSources()
    }
    public func upsertSource(_ source: StoredSourceRecord) async throws {
        try await database.upsertSource(source)
    }
    public func setEnabled(id: String, enabled: Bool) async throws {
        try await database.setSourceEnabled(id: id, enabled: enabled)
    }
    public func reorderSources(ids: [String]) async throws {
        try await database.reorderSources(ids: ids)
    }
    public func removeSource(id: String) async throws {
        try await database.removeSource(id: id)
    }
    public func loadSettings(sourceId: String) async throws -> [StoredSourceSetting] {
        try await database.loadSourceSettings(sourceId: sourceId)
    }
    public func saveSetting(sourceId: String, key: String, value: JSONValue?, secret: Bool) async throws {
        try await database.saveSourceSetting(sourceId: sourceId, key: key, value: value, secret: secret)
    }
    public func loadState(sourceId: String) async throws -> [String: JSONValue] {
        try await database.loadSourceState(sourceId: sourceId)
    }
    public func saveState(sourceId: String, key: String, value: JSONValue) async throws {
        try await database.saveSourceState(sourceId: sourceId, key: key, value: value)
    }
    public func removeState(sourceId: String, key: String) async throws {
        try await database.removeSourceState(sourceId: sourceId, key: key)
    }
}

public struct SQLiteSourceRepositoriesStore: SourceRepositoriesStoreProtocol, Sendable {
    private let database: SQLiteDatabase

    fileprivate init(database: SQLiteDatabase) {
        self.database = database
    }

    public func listRepositories() async throws -> [SourceRepositoryConfig] {
        try await database.listSourceRepositories()
    }

    public func saveRepository(_ config: SourceRepositoryConfig) async throws {
        try await database.saveSourceRepository(config)
    }

    public func removeRepository(url: String) async throws {
        try await database.removeSourceRepository(url: url)
    }

    public func replaceAllRepositories(_ configs: [SourceRepositoryConfig]) async throws {
        try await database.replaceAllSourceRepositories(configs)
    }
}

public struct SQLiteBackupStore: BackupStoreProtocol, Sendable {
    let database: SQLiteDatabase
    public func exportAll() async throws -> DatabaseBackupPayload {
        try await database.exportAll()
    }
    public func restoreAll(_ payload: DatabaseBackupPayload, mode: BackupRestoreMode) async throws {
        try await database.restoreAll(payload, mode: mode)
    }
}
