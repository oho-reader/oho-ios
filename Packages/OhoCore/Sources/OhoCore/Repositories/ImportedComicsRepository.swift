import Foundation

// MARK: - Import Models

public struct ImportCandidate: Sendable {
    public let title: String
    public let chapters: [(title: String, pages: [Data])]
    public let metadata: ComicMetadata
    public let isConflict: Bool

    public init(
        title: String,
        chapters: [(title: String, pages: [Data])],
        metadata: ComicMetadata = ComicMetadata(),
        isConflict: Bool = false
    ) {
        self.title = title
        self.chapters = chapters
        self.metadata = metadata
        self.isConflict = isConflict
    }
}

public struct ImportResult: Sendable {
    public let imported: [ImportedComic]
    public let skipped: [String]
    public let failed: [(String, String)]

    public init(
        imported: [ImportedComic] = [],
        skipped: [String] = [],
        failed: [(String, String)] = []
    ) {
        self.imported = imported
        self.skipped = skipped
        self.failed = failed
    }
}

// MARK: - Imported Chapter Content

private struct LocalChapterContent: ChapterContent {
    let comicId: String
    let chapterId: String
    let title: String
    let pageCount: Int
    let files: ImportedComicFileStore

    func readPage(_ index: Int) async throws -> Data {
        guard index >= 0, index < pageCount else {
            throw LibraryValidationError("页码超出范围: \(index)")
        }
        guard let data = await files.readPage(comicId: comicId, chapterId: chapterId, pageIndex: index) else {
            throw LibraryValidationError("无法读取本地页面: \(index)")
        }
        return data
    }
}

// MARK: - ImportedComicsRepository

/// Manages local imported comics, ZIP preparation with `ComicInfo.xml`, atomic staging publish, and cascading deletes.
public actor ImportedComicsRepository {
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "bmp", "avif", "heic", "heif", "tif", "tiff",
    ]

    private let store: any ImportedComicsStoreProtocol
    private let files: ImportedComicFileStore
    private let historyStore: any HistoryStoreProtocol
    public let deflateCodec: (any DeflateCodec)?
    public let log: AppLog?

    public init(
        store: any ImportedComicsStoreProtocol,
        files: ImportedComicFileStore,
        historyStore: any HistoryStoreProtocol,
        deflateCodec: (any DeflateCodec)? = nil,
        log: AppLog? = nil
    ) {
        self.store = store
        self.files = files
        self.historyStore = historyStore
        self.deflateCodec = deflateCodec
        self.log = log
    }

    public func list() async throws -> [ImportedComic] {
        try await store.list()
    }

    public nonisolated func watch() -> AsyncStream<[ImportedComic]> {
        store.watch()
    }

    public func find(id: String) async throws -> ImportedComic? {
        try await store.find(id: id)
    }

    public func cover(id: String) async throws -> Data? {
        guard let comic = try await store.find(id: id),
            let firstChapter = comic.chapters.first,
            firstChapter.pageCount > 0
        else {
            return nil
        }
        return await files.readPage(comicId: id, chapterId: firstChapter.id, pageIndex: 0)
    }

    public func chapterContent(comicId: String, chapterId: String) async throws -> any ChapterContent {
        guard let comic = try await store.find(id: comicId),
            let chapter = comic.chapters.first(where: { $0.id == chapterId })
        else {
            throw LibraryValidationError("本地章节不存在: \(chapterId)")
        }
        return LocalChapterContent(
            comicId: comicId,
            chapterId: chapter.id,
            title: chapter.title,
            pageCount: chapter.pageCount,
            files: files
        )
    }

    public func prepareZIPImport(
        archiveData: Data,
        filename: String
    ) async throws -> ImportCandidate {
        let entries = try ZIPArchive.read(archiveData, codec: deflateCodec)
        let filtered = entries.filter { !Self.isIgnoredEntry($0.path) }
        let fallbackTitle = Self.stripExtension(filename)
        let existing = try await store.list()
        guard let candidate = Self.buildCandidate(from: filtered, fallbackTitle: fallbackTitle, existing: existing)
        else {
            throw LibraryValidationError("压缩包中未找到受支持的图片文件")
        }
        return candidate
    }

    public func prepareMultiZIPImport(
        archiveData: Data,
        filename: String
    ) async throws -> [ImportCandidate] {
        let entries = try ZIPArchive.read(archiveData, codec: deflateCodec)
        let filtered = entries.filter { !Self.isIgnoredEntry($0.path) }
        let unwrapped = Self.unwrapSingleWrapperIfMulti(filtered)

        var folderGroups: [String: [ZIPEntry]] = [:]
        var nestedArchives: [ZIPEntry] = []

        for entry in unwrapped {
            let parts = entry.path.split(separator: "/").map(String.init)
            if parts.count == 1, Self.isArchivePath(parts[0]) {
                nestedArchives.append(entry)
            } else if parts.count >= 2 {
                let topFolder = parts[0]
                let relativePath = parts.dropFirst().joined(separator: "/")
                folderGroups[topFolder, default: []].append(
                    ZIPEntry(
                        path: relativePath,
                        data: entry.data,
                        crc32: entry.crc32,
                        compressionMethod: entry.compressionMethod
                    )
                )
            }
        }

        enum GroupItem {
            case folder(name: String, entries: [ZIPEntry])
            case archive(entry: ZIPEntry)

            var sortKey: String {
                switch self {
                case .folder(let name, _): return name
                case .archive(let entry): return entry.path
                }
            }
        }

        var items: [GroupItem] = []
        items.append(contentsOf: folderGroups.map { .folder(name: $0.key, entries: $0.value) })
        items.append(contentsOf: nestedArchives.map { .archive(entry: $0) })
        items.sort { NaturalCompare.compare($0.sortKey, $1.sortKey) == .orderedAscending }

        let existing = try await store.list()
        var candidates: [ImportCandidate] = []

        for item in items {
            switch item {
            case .folder(let name, let groupEntries):
                if let candidate = Self.buildCandidate(from: groupEntries, fallbackTitle: name, existing: existing) {
                    candidates.append(candidate)
                }
            case .archive(let entry):
                let candidate = try await prepareZIPImport(
                    archiveData: entry.data,
                    filename: entry.path
                )
                candidates.append(candidate)
            }
        }

        guard !candidates.isEmpty else {
            throw LibraryValidationError("总压缩包中未找到可导入的漫画")
        }
        return candidates
    }

    public func prepareDirectoryImport(
        directoryURL: URL,
        multiple: Bool
    ) async throws -> [ImportCandidate] {
        let existing = try await store.list()

        if !multiple {
            let entries = try Self.collectDirectoryEntries(in: directoryURL)
            let fallbackTitle = directoryURL.lastPathComponent
            guard let candidate = Self.buildCandidate(from: entries, fallbackTitle: fallbackTitle, existing: existing)
            else {
                throw LibraryValidationError("目录中未找到可导入的漫画")
            }
            return [candidate]
        }

        let children = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        let sortedChildren = children
            .filter { !Self.isIgnoredDirectoryItem($0) }
            .sorted { NaturalCompare.compare($0.lastPathComponent, $1.lastPathComponent) == .orderedAscending }

        var candidates: [ImportCandidate] = []
        for child in sortedChildren {
            let values = try child.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                let entries = try Self.collectDirectoryEntries(in: child)
                if let candidate = Self.buildCandidate(
                    from: entries,
                    fallbackTitle: child.lastPathComponent,
                    existing: existing
                ) {
                    candidates.append(candidate)
                }
            } else if Self.isArchivePath(child.lastPathComponent) {
                let archiveData = try Data(contentsOf: child)
                let candidate = try await prepareZIPImport(
                    archiveData: archiveData,
                    filename: child.lastPathComponent
                )
                candidates.append(candidate)
            }
        }

        guard !candidates.isEmpty else {
            throw LibraryValidationError("目录中未找到可导入的漫画")
        }
        return candidates
    }

    public func importCandidates(
        _ candidates: [ImportCandidate],
        replaceConflicts: Bool
    ) async throws -> ImportResult {
        var existing = try await store.list()
        var imported: [ImportedComic] = []
        var skipped: [String] = []
        var failed: [(String, String)] = []

        for candidate in candidates {
            let matching = existing.first { comic in
                if let stableId = candidate.metadata.stableId, !stableId.isEmpty,
                    comic.metadata.stableId == stableId
                {
                    return true
                }
                return Self.normalizedTitle(comic.title) == Self.normalizedTitle(candidate.title)
            }

            if (candidate.isConflict || matching != nil) && !replaceConflicts {
                skipped.append(candidate.title)
                continue
            }

            do {
                let comicId = matching?.id ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                let stagingURL = try await files.createStagingDirectory()
                var chapterInfos: [ImportedChapterInfo] = []
                var totalPages = 0

                do {
                    for (index, chapter) in candidate.chapters.enumerated() {
                        let chapterId = "ch_\(index + 1)"
                        let chapterDir = stagingURL.appendingPathComponent(chapterId, isDirectory: true)
                        try FileManager.default.createDirectory(at: chapterDir, withIntermediateDirectories: true)
                        for (pageIndex, pageData) in chapter.pages.enumerated() {
                            let pageURL = chapterDir.appendingPathComponent("\(pageIndex).page")
                            try pageData.write(to: pageURL, options: .atomic)
                        }
                        chapterInfos.append(
                            ImportedChapterInfo(
                                id: chapterId,
                                title: chapter.title,
                                pageCount: chapter.pages.count
                            )
                        )
                        totalPages += chapter.pages.count
                    }
                    try await files.publishStaging(from: stagingURL, comicId: comicId)
                } catch {
                    try? FileManager.default.removeItem(at: stagingURL)
                    throw error
                }

                let comic = ImportedComic(
                    id: comicId,
                    title: candidate.title,
                    pageCount: totalPages,
                    importedAt: Date(),
                    chapters: chapterInfos,
                    metadata: candidate.metadata
                )
                try await store.save(comic)
                imported.append(comic)
                existing.removeAll { $0.id == comicId }
                existing.append(comic)
            } catch {
                await log?.error(
                    tag: "local",
                    message: "Import comic failed: \(candidate.title)",
                    fields: ["title": candidate.title],
                    error: "\(error)",
                    deduplicate: false
                )
                failed.append((candidate.title, String(describing: error)))
            }
        }

        return ImportResult(imported: imported, skipped: skipped, failed: failed)
    }

    public func deleteChapters(comicId: String, chapterIds: [String]) async throws {
        guard let comic = try await store.find(id: comicId) else { return }
        let removeSet = Set(chapterIds)
        let remaining = comic.chapters.filter { !removeSet.contains($0.id) }

        if remaining.isEmpty {
            try await delete(comicId: comicId)
            return
        }

        for chapterId in removeSet {
            await files.deleteChapter(comicId: comicId, chapterId: chapterId)
        }
        let totalPages = remaining.reduce(0) { $0 + $1.pageCount }
        let updated = ImportedComic(
            id: comic.id,
            title: comic.title,
            pageCount: totalPages,
            importedAt: comic.importedAt,
            chapters: remaining,
            metadata: comic.metadata
        )
        try await store.save(updated)
    }

    public func delete(comicId: String) async throws {
        try await store.delete(id: comicId)
        await files.deleteComic(comicId)
        try await historyStore.delete(identities: [.local(comicId)])
    }

    // MARK: - Helpers

    private static func isIgnoredEntry(_ path: String) -> Bool {
        if path.hasSuffix("/") { return true }
        let components = path.split(separator: "/").map(String.init)
        if components.contains("__MACOSX") { return true }
        if let name = components.last {
            if name.hasPrefix("._") || name == ".DS_Store" || name == "Thumbs.db" {
                return true
            }
        }
        return false
    }

    private static func isImagePath(_ path: String) -> Bool {
        guard let dot = path.lastIndex(of: ".") else { return false }
        let ext = path[path.index(after: dot)...].lowercased()
        return imageExtensions.contains(ext)
    }

    private static func isArchivePath(_ path: String) -> Bool {
        guard let dot = path.lastIndex(of: ".") else { return false }
        let ext = path[path.index(after: dot)...].lowercased()
        return ext == "zip" || ext == "cbz"
    }

    private static func isIgnoredDirectoryItem(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(".") || name == "__MACOSX" || name == "Thumbs.db"
    }

    private static func buildCandidate(
        from entries: [ZIPEntry],
        fallbackTitle: String,
        existing: [ImportedComic]
    ) -> ImportCandidate? {
        let imageEntries = entries.filter { isImagePath($0.path) }
        guard !imageEntries.isEmpty else { return nil }

        let metadata = extractMetadata(from: entries)
        let resolvedTitle =
            nonEmpty(metadata.title)
            ?? nonEmpty(metadata.series)
            ?? (fallbackTitle.isEmpty ? "未命名漫画" : fallbackTitle)

        let chapters = groupChapters(from: imageEntries, defaultTitle: resolvedTitle)
        let isConflict = existing.contains { comic in
            if let stableId = metadata.stableId, !stableId.isEmpty, comic.metadata.stableId == stableId {
                return true
            }
            return normalizedTitle(comic.title) == normalizedTitle(resolvedTitle)
        }

        return ImportCandidate(
            title: resolvedTitle,
            chapters: chapters,
            metadata: metadata,
            isConflict: isConflict
        )
    }

    private static func unwrapSingleWrapperIfMulti(_ entries: [ZIPEntry]) -> [ZIPEntry] {
        var current = entries
        while !current.isEmpty {
            let splitPaths = current.map { $0.path.split(separator: "/").map(String.init) }
            guard splitPaths.allSatisfy({ $0.count >= 2 }),
                let firstRoot = splitPaths.first?.first,
                splitPaths.allSatisfy({ $0.first == firstRoot })
            else {
                break
            }
            let children = Set(splitPaths.compactMap { parts -> String? in
                parts.count >= 3 || isArchivePath(parts[1]) ? parts[1] : nil
            })
            if children.count >= 2 {
                current = zip(current, splitPaths).map { entry, parts in
                    ZIPEntry(
                        path: parts.dropFirst().joined(separator: "/"),
                        data: entry.data,
                        crc32: entry.crc32,
                        compressionMethod: entry.compressionMethod
                    )
                }
            } else {
                break
            }
        }
        return current
    }

    private static func collectDirectoryEntries(in rootURL: URL) throws -> [ZIPEntry] {
        let fm = FileManager.default
        let resolvedRoot = rootURL.resolvingSymlinksInPath()
        let rootComponents = resolvedRoot.pathComponents
        guard
            let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }

        var entries: [ZIPEntry] = []
        while let fileURL = enumerator.nextObject() as? URL {
            if isIgnoredDirectoryItem(fileURL) {
                let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    enumerator.skipDescendants()
                }
                continue
            }

            let values = try fileURL.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true { continue }

            let fileComponents = fileURL.resolvingSymlinksInPath().pathComponents
            guard fileComponents.count > rootComponents.count else { continue }
            let relativePath = fileComponents.dropFirst(rootComponents.count).joined(separator: "/")
            if isIgnoredEntry(relativePath) { continue }

            let lowerName = fileURL.lastPathComponent.lowercased()
            if isImagePath(relativePath) || lowerName == "comicinfo.xml" {
                let data = try Data(contentsOf: fileURL)
                entries.append(ZIPEntry(path: relativePath, data: data, crc32: 0, compressionMethod: 0))
            }
        }
        return entries
    }

    private static func extractMetadata(from entries: [ZIPEntry]) -> ComicMetadata {
        let candidates = entries.filter { entry in
            let last = entry.path.split(separator: "/").last.map { String($0).lowercased() } ?? ""
            return last == "comicinfo.xml"
        }.sorted { lhs, rhs in
            let leftDepth = lhs.path.split(separator: "/").count
            let rightDepth = rhs.path.split(separator: "/").count
            if leftDepth != rightDepth { return leftDepth < rightDepth }
            return lhs.path < rhs.path
        }

        guard let entry = candidates.first,
            let info = try? ComicInfoXML.parse(entry.data)
        else {
            return ComicMetadata()
        }

        var authors: [String] = []
        authors.append(contentsOf: splitList(info.writer))
        authors.append(contentsOf: splitList(info.penciller))
        var seenAuthors = Set<String>()
        let uniqueAuthors = authors.filter { seenAuthors.insert($0).inserted }

        var tags: [String] = []
        tags.append(contentsOf: splitList(info.tags))
        tags.append(contentsOf: splitList(info.genre))
        var seenTags = Set<String>()
        let uniqueTags = tags.filter { seenTags.insert($0).inserted }

        return ComicMetadata(
            title: nonEmpty(info.title),
            description: nonEmpty(info.summary),
            authors: uniqueAuthors,
            tags: uniqueTags,
            series: nonEmpty(info.series),
            number: nonEmpty(info.number),
            volume: nonEmpty(info.volume)
        )
    }

    private static func groupChapters(
        from entries: [ZIPEntry],
        defaultTitle: String
    ) -> [(title: String, pages: [Data])] {
        // Compute relative folder path for each image entry.
        var grouped: [String: [ZIPEntry]] = [:]
        for entry in entries {
            let parts = entry.path.split(separator: "/").map(String.init)
            let folder = parts.count > 1 ? parts.dropLast().joined(separator: "/") : ""
            grouped[folder, default: []].append(entry)
        }

        let sortedFolders = grouped.keys.sorted { NaturalCompare.compare($0, $1) == .orderedAscending }
        if sortedFolders.count == 1 {
            let folder = sortedFolders[0]
            let pages = (grouped[folder] ?? [])
                .sorted { NaturalCompare.compare($0.path, $1.path) == .orderedAscending }
                .map(\.data)
            return [(title: defaultTitle, pages: pages)]
        }

        // Strip any single common top-level wrapper folder for cleaner chapter titles.
        let commonPrefix = longestCommonFolderPrefix(sortedFolders)
        return sortedFolders.compactMap { folder in
            let pages = (grouped[folder] ?? [])
                .sorted { NaturalCompare.compare($0.path, $1.path) == .orderedAscending }
                .map(\.data)
            guard !pages.isEmpty else { return nil }
            let chapterTitle: String
            if folder.isEmpty {
                chapterTitle = defaultTitle
            } else if !commonPrefix.isEmpty, folder.hasPrefix(commonPrefix + "/") {
                chapterTitle = String(folder.dropFirst(commonPrefix.count + 1))
            } else {
                chapterTitle = folder
            }
            return (title: chapterTitle, pages: pages)
        }
    }

    private static func longestCommonFolderPrefix(_ folders: [String]) -> String {
        guard let first = folders.first else { return "" }
        let firstParts = first.split(separator: "/").map(String.init)
        var common: [String] = []
        for (index, part) in firstParts.enumerated() {
            let allMatch = folders.allSatisfy { folder in
                let parts = folder.split(separator: "/").map(String.init)
                return index < parts.count - 1 && parts[index] == part
            }
            if allMatch {
                common.append(part)
            } else {
                break
            }
        }
        return common.joined(separator: "/")
    }

    private static func splitList(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return
            raw
            .split(whereSeparator: { $0 == "," || $0 == "、" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func stripExtension(_ filename: String) -> String {
        let last = filename.split(separator: "/").last.map(String.init) ?? filename
        guard let dot = last.lastIndex(of: "."), dot > last.startIndex else { return last }
        return String(last[..<dot])
    }

    private static func normalizedTitle(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - ComicExportCoordinator

/// Exports comic chapters and metadata to a `.zip` archive containing `ComicInfo.xml`.
public actor ComicExportCoordinator {
    private let deflateCodec: (any DeflateCodec)?

    public init(deflateCodec: (any DeflateCodec)? = nil) {
        self.deflateCodec = deflateCodec
    }

    public func exportComic(
        title: String,
        metadata: ComicMetadata = ComicMetadata(),
        chapters: [(title: String, pages: [Data])]
    ) async throws -> Data {
        var entries: [(path: String, data: Data)] = []

        let info = ComicInfoData(
            title: metadata.title ?? title,
            summary: metadata.description,
            writer: metadata.authors.isEmpty ? nil : metadata.authors.joined(separator: ", "),
            tags: metadata.tags.isEmpty ? nil : metadata.tags.joined(separator: ", "),
            series: metadata.series,
            number: metadata.number,
            volume: metadata.volume
        )
        entries.append((path: "ComicInfo.xml", data: ComicInfoXML.serialize(info)))

        let multiChapter = chapters.count > 1
        for (chapterIndex, chapter) in chapters.enumerated() {
            let safeFolder = Self.sanitizePathComponent(chapter.title, fallback: "Chapter_\(chapterIndex + 1)")
            let width = max(4, String(chapter.pages.count).count)
            for (pageIndex, pageData) in chapter.pages.enumerated() {
                let ext = Self.detectImageExtension(pageData)
                let number = String(format: "%0\(width)d", pageIndex + 1)
                let path = multiChapter ? "\(safeFolder)/\(number).\(ext)" : "\(number).\(ext)"
                entries.append((path: path, data: pageData))
            }
        }

        return try ZIPArchive.write(entries: entries, codec: deflateCodec)
    }

    private static func sanitizePathComponent(_ raw: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
        let cleaned = raw.unicodeScalars
            .map { forbidden.contains($0) ? "_" : String($0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        return cleaned
    }

    private static func detectImageExtension(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8,
            bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47
        {
            return "png"
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 4,
            bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38
        {
            return "gif"
        }
        if bytes.count >= 12,
            bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
            bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50
        {
            return "webp"
        }
        return "jpg"
    }
}
