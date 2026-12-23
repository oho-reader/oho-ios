import Foundation

/// Pure-Swift snapshot hydration and seed-merge rules shared by persistence adapters
/// (`InMemoryOhoDatabase` and `SQLiteDatabase`) so production and test stores stay in parity.
public enum PersistenceHydration {
    public static func decodeSnapshot(sourceId: String, json: String?) -> ComicSummary? {
        guard let raw = json,
            let object = try? JSONValue.parse(string: raw).objectValue
        else {
            return nil
        }
        return try? ComicSummary.fromJSON(sourceId: sourceId, object)
    }

    /// Merges an incoming seed summary into an existing cached snapshot, filling missing cover/title.
    public static func mergeSeedSnapshot(existing: ComicSummary?, incoming: ComicSummary) -> ComicSummary {
        guard let existing else { return incoming }
        let needsCover =
            (existing.coverUrl == nil || existing.coverUrl?.isEmpty == true)
            && (incoming.coverUrl?.isEmpty == false)
        let needsTitle = existing.title == incoming.id && !incoming.title.isEmpty && incoming.title != incoming.id
        guard needsCover || needsTitle else { return existing }
        return ComicSummary(
            sourceId: existing.sourceId,
            id: existing.id,
            title: needsTitle ? incoming.title : existing.title,
            coverUrl: needsCover ? incoming.coverUrl : existing.coverUrl,
            commentCount: existing.commentCount,
            readingMode: existing.readingMode,
            fields: existing.fields,
            observed: existing.observed
        )
    }

    public static func hydrateHistory(_ entry: HistoryEntry, snapshot: ComicSummary?) -> HistoryEntry {
        guard let summary = snapshot else { return entry }
        return HistoryEntry(
            identity: entry.identity,
            chapterId: entry.chapterId,
            chapterNumber: entry.chapterNumber,
            hasMultipleChapters: entry.hasMultipleChapters,
            title: entry.title,
            comicTitle: summary.title,
            coverUrl: summary.coverUrl ?? entry.coverUrl,
            snapshot: summary,
            pageCount: entry.pageCount,
            position: entry.position,
            lastReadAt: entry.lastReadAt
        )
    }

    public static func hydrateReadLater(_ entry: ReadLaterEntry, snapshot: ComicSummary?) -> ReadLaterEntry {
        guard let summary = snapshot else { return entry }
        return ReadLaterEntry(
            identity: entry.identity,
            title: summary.title,
            coverUrl: summary.coverUrl ?? entry.coverUrl,
            snapshot: summary,
            addedAt: entry.addedAt
        )
    }

    public static func hydrateFollowing(_ entry: FollowingEntry, snapshot: ComicSummary?) -> FollowingEntry {
        guard let summary = snapshot else { return entry }
        return entry.withComic(summary)
    }
}
