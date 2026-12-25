import Foundation

/// Canonical SQLite schema matching `oho`'s Drift database (schemaVersion 20).
public enum OhoSQLiteSchema {
    public static let schemaVersion = 20

    public static let tableNames: [String] = [
        "following_comics",
        "image_favorites",
        "comic_snapshots",
        "source_displays",
        "download_tasks",
        "downloaded_chapters",
        "favorite_lists",
        "favorite_comics",
        "favorite_memberships",
        "favorite_views",
        "favorite_settings",
        "reading_history",
        "local_comics",
        "read_later_comics",
        "sources",
        "source_repositories",
        "source_settings",
        "source_state",
    ]

    public static let indexNames: [String] = [
        "idx_fav_memberships_comic",
        "idx_reading_history_last_read",
        "idx_favorite_comics_added_at",
        "idx_read_later_added_at",
        "idx_image_favorites_added_at",
        "idx_local_comics_imported_at",
    ]

    public static let createTableStatements: [String] = [
        """
        CREATE TABLE IF NOT EXISTS following_comics (
            source TEXT NOT NULL,
            comic_id TEXT NOT NULL,
            metadata TEXT NOT NULL,
            PRIMARY KEY (source, comic_id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS image_favorites (
            "key" TEXT NOT NULL,
            metadata TEXT NOT NULL,
            added_at INTEGER NOT NULL,
            PRIMARY KEY ("key")
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS comic_snapshots (
            source TEXT NOT NULL,
            comic_id TEXT NOT NULL,
            content_json TEXT NOT NULL,
            sequences_json TEXT NOT NULL,
            PRIMARY KEY (source, comic_id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS source_displays (
            source TEXT NOT NULL,
            declaration_json TEXT NOT NULL,
            PRIMARY KEY (source)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS download_tasks (
            id TEXT NOT NULL,
            metadata TEXT NOT NULL,
            state TEXT NOT NULL,
            page_count INTEGER NOT NULL DEFAULT 0,
            error TEXT,
            PRIMARY KEY (id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS downloaded_chapters (
            id TEXT NOT NULL,
            metadata TEXT NOT NULL,
            page_count INTEGER NOT NULL,
            PRIMARY KEY (id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS favorite_lists (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL UNIQUE,
            sort_order INTEGER NOT NULL DEFAULT 0
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS favorite_comics (
            source TEXT NOT NULL,
            comic_id TEXT NOT NULL,
            title TEXT NOT NULL,
            metadata TEXT,
            added_at INTEGER NOT NULL,
            PRIMARY KEY (source, comic_id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS favorite_memberships (
            sort_order INTEGER NOT NULL DEFAULT 0,
            list_id INTEGER NOT NULL,
            source TEXT NOT NULL,
            comic_id TEXT NOT NULL,
            added_at INTEGER NOT NULL,
            PRIMARY KEY (list_id, source, comic_id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS favorite_views (
            "key" TEXT NOT NULL,
            data TEXT NOT NULL,
            PRIMARY KEY ("key")
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS favorite_settings (
            id INTEGER NOT NULL,
            last_visited_list_id INTEGER,
            PRIMARY KEY (id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS reading_history (
            source TEXT NOT NULL,
            comic_id TEXT NOT NULL,
            chapter_id TEXT NOT NULL,
            chapter_number INTEGER NOT NULL,
            has_multiple_chapters INTEGER NOT NULL,
            title TEXT NOT NULL,
            comic_title TEXT,
            summary_json TEXT,
            cover_url TEXT,
            page_count INTEGER NOT NULL,
            page_index INTEGER NOT NULL,
            page_offset REAL NOT NULL,
            completed INTEGER NOT NULL,
            last_read_at_micros INTEGER NOT NULL,
            PRIMARY KEY (source, comic_id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS local_comics (
            id TEXT NOT NULL,
            title TEXT NOT NULL,
            page_count INTEGER NOT NULL CHECK (page_count > 0),
            imported_at INTEGER NOT NULL,
            chapters TEXT NOT NULL,
            PRIMARY KEY (id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS read_later_comics (
            source TEXT NOT NULL,
            comic_id TEXT NOT NULL,
            title TEXT NOT NULL,
            summary_json TEXT,
            cover_url TEXT,
            added_at_micros INTEGER NOT NULL,
            PRIMARY KEY (source, comic_id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS sources (
            id TEXT NOT NULL,
            manifest_json TEXT NOT NULL,
            script_name TEXT NOT NULL,
            enabled INTEGER NOT NULL DEFAULT 1,
            sort_order INTEGER NOT NULL DEFAULT 0,
            repository_url TEXT,
            PRIMARY KEY (id)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS source_repositories (
            url TEXT NOT NULL,
            name TEXT NOT NULL,
            description TEXT,
            homepage TEXT,
            added_at INTEGER NOT NULL,
            PRIMARY KEY (url)
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS source_settings (
            source_id TEXT NOT NULL,
            "key" TEXT NOT NULL,
            value_json TEXT,
            secret INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (source_id, "key")
        );
        """,
        """
        CREATE TABLE IF NOT EXISTS source_state (
            source_id TEXT NOT NULL,
            "key" TEXT NOT NULL,
            value_json TEXT NOT NULL,
            PRIMARY KEY (source_id, "key")
        );
        """,
    ]

    public static let createIndexStatements: [String] = [
        """
        CREATE INDEX IF NOT EXISTS idx_fav_memberships_comic
        ON favorite_memberships (source, comic_id);
        """,
        """
        CREATE INDEX IF NOT EXISTS idx_reading_history_last_read
        ON reading_history (last_read_at_micros DESC);
        """,
        """
        CREATE INDEX IF NOT EXISTS idx_favorite_comics_added_at
        ON favorite_comics (added_at DESC);
        """,
        """
        CREATE INDEX IF NOT EXISTS idx_read_later_added_at
        ON read_later_comics (added_at_micros DESC);
        """,
        """
        CREATE INDEX IF NOT EXISTS idx_image_favorites_added_at
        ON image_favorites (added_at DESC);
        """,
        """
        CREATE INDEX IF NOT EXISTS idx_local_comics_imported_at
        ON local_comics (imported_at DESC);
        """,
    ]
}
