import Foundation

// MARK: - Remote Chapter Content

private struct RemoteChapterContent: ChapterContent {
    let comicId: String
    let chapterId: String?
    let title: String
    let pages: [JSONValue]
    let instance: SourceInstance

    var pageCount: Int { pages.count }

    func readPage(_ index: Int) async throws -> Data {
        guard index >= 0, index < pages.count else {
            throw LibraryValidationError("Page index \(index) out of range 0..<\(pages.count)")
        }
        return try await instance.fetchImagePage(
            comicId: comicId,
            chapterId: chapterId,
            pageIndex: index,
            page: pages[index]
        )
    }
}

// MARK: - Cover Concurrency Limiter

private actor CoverConcurrencyLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int = 4) {
        self.limit = max(1, limit)
    }

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            active = max(0, active - 1)
        }
    }
}

public typealias CoverRetryDelay = @Sendable (_ nanoseconds: UInt64) async throws -> Void

// MARK: - ComicRepository

/// Unified comic read access across local imports, offline downloads, and remote sources.
public actor ComicRepository {
    public let sourceRepository: SourceRepository?
    public let importedComicsRepository: ImportedComicsRepository?
    public let downloadRepository: DownloadRepository?
    public let comicCache: ComicCache
    public let coverCache: CoverCache
    public let snapshotRepository: ComicSnapshotRepository?
    public let followingRepository: FollowingRepository?
    public let httpTransport: (any HTTPTransport)?
    public let log: AppLog?

    private static let maxCoverRetryAttempts = 3
    private static let retryableCoverErrorCodes: Set<String> = [
        "busy",
        "networkError",
        "timeout",
        "imageServerError",
    ]

    private let coverLimiter = CoverConcurrencyLimiter(limit: 4)
    private let coverRetryDelay: CoverRetryDelay
    private var inFlightDetails: [String: Task<ComicDetails, Error>] = [:]
    private var inFlightCovers: [String: Task<Data?, Error>] = [:]
    private var inFlightSourceImages: [String: Task<Data?, Error>] = [:]
    private var explicitNoCoverKeys: Set<String> = []
    private static let maxThumbnailSprites = 16
    private static let maxThumbnailSpriteBytes = 24 * 1024 * 1024
    private var thumbnailSpriteCache: [String: Data] = [:]
    private var thumbnailSpriteOrder: [String] = []
    private var thumbnailSpriteBytes = 0
    private var inFlightThumbnailSprites: [String: Task<Data?, Error>] = [:]

    public init(
        sourceRepository: SourceRepository? = nil,
        importedComicsRepository: ImportedComicsRepository? = nil,
        downloadRepository: DownloadRepository? = nil,
        comicCache: ComicCache = ComicCache(),
        coverCache: CoverCache = CoverCache(),
        snapshotRepository: ComicSnapshotRepository? = nil,
        followingRepository: FollowingRepository? = nil,
        httpTransport: (any HTTPTransport)? = nil,
        log: AppLog? = nil,
        coverRetryDelay: @escaping CoverRetryDelay = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.sourceRepository = sourceRepository
        self.importedComicsRepository = importedComicsRepository
        self.downloadRepository = downloadRepository
        self.comicCache = comicCache
        self.coverCache = coverCache
        self.snapshotRepository = snapshotRepository
        self.followingRepository = followingRepository
        self.httpTransport = httpTransport
        self.log = log
        self.coverRetryDelay = coverRetryDelay
    }

    public func details(identity: ComicIdentity, forceRefresh: Bool = false) async throws -> ComicDetails {
        if identity.source == "local" {
            return try await loadLocalDetails(comicId: identity.id)
        }
        if !forceRefresh, let cached = await comicCache.getDetail(for: identity),
            !cached.chapters.isEmpty || cached.readingMode == "gallery"
        {
            return cached
        }
        return try await refreshInformation(identity: identity)
    }

    /// Singleflight refresh of comic details per `identity.key`.
    public func refreshInformation(identity: ComicIdentity) async throws -> ComicDetails {
        if identity.source == "local" {
            return try await loadLocalDetails(comicId: identity.id)
        }
        let key = identity.key
        if let existing = inFlightDetails[key] {
            return try await existing.value
        }

        let task = Task<ComicDetails, Error> {
            try await self.performRemoteRefresh(identity: identity)
        }
        inFlightDetails[key] = task
        defer { inFlightDetails.removeValue(forKey: key) }
        return try await task.value
    }

    public func thumbnails(identity: ComicIdentity, cursor: String? = nil) async throws -> ComicThumbnailPage {
        guard identity.source != "local" else { return ComicThumbnailPage(items: [], nextCursor: nil) }
        let instance = try await requireSourceInstance(sourceId: identity.source)
        return try await instance.getThumbnails(comicId: identity.id, cursor: cursor)
    }

    public func recommendations(identity: ComicIdentity) async throws -> [ComicSummary] {
        guard identity.source != "local" else { return [] }
        let instance = try await requireSourceInstance(sourceId: identity.source)
        let items = try await instance.getRecommendations(comicId: identity.id)
        if let snapshotRepository {
            let seq = await snapshotRepository.beginRequest()
            for item in items {
                try? await snapshotRepository.observe(
                    sourceId: identity.source,
                    comic: item.toJSON(),
                    requestSequence: seq
                )
            }
        }
        return items
    }

    public func setLike(identity: ComicIdentity, isLiked: Bool) async throws -> ComicLike {
        guard identity.source != "local" else {
            throw LibraryValidationError("本地漫画不支持点赞")
        }
        let instance = try await requireSourceInstance(sourceId: identity.source)
        let like = try await instance.setLike(comicId: identity.id, isLiked: isLiked)
        if let cached = await comicCache.getDetail(for: identity) {
            await comicCache.replaceDetail(cached.withLike(like))
        }
        return like
    }

    public func comments(identity: ComicIdentity, page: Int = 1) async throws -> ComicCommentPage {
        guard identity.source != "local" else {
            return ComicCommentPage(items: [], totalPages: 0)
        }
        let instance = try await requireSourceInstance(sourceId: identity.source)
        return try await instance.getComments(comicId: identity.id, page: page)
    }

    public func commentReplies(
        identity: ComicIdentity,
        commentId: String,
        page: Int = 1
    ) async throws -> ComicCommentPage {
        guard identity.source != "local" else {
            return ComicCommentPage(items: [], totalPages: 0)
        }
        let instance = try await requireSourceInstance(sourceId: identity.source)
        return try await instance.getCommentReplies(comicId: identity.id, commentId: commentId, page: page)
    }

    public func resolveInput(_ input: String, sourceId: String? = nil) async throws -> [ComicInputSuggestion] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let sourceRepository else { return [] }

        let installed = try await sourceRepository.listInstalled()
        let targets: [InstalledSource]
        if let sourceId {
            targets = installed.filter { $0.manifest.id == sourceId && $0.enabled && $0.error == nil }
        } else {
            targets = installed.filter { $0.enabled && $0.error == nil }
        }

        var suggestions: [ComicInputSuggestion] = []
        for source in targets {
            guard let instance = try? await sourceRepository.load(sourceId: source.manifest.id),
                await instance.supports(.resolveInput)
            else {
                continue
            }
            if let summary = try? await instance.resolveInput(trimmed) {
                suggestions.append(ComicInputSuggestion(sourceName: source.manifest.name, comic: summary))
            }
        }
        return suggestions
    }

    public func cachedCover(for comic: ComicSummary) async -> Data? {
        guard let key = Self.coverKey(for: comic) else { return nil }
        if let downloaded = await downloadRepository?.coverStore.readCover(key: key) {
            return downloaded
        }
        return await coverCache.get(key: key)
    }

    /// Fetches an auxiliary source-authenticated image (such as a comment avatar) using
    /// the source's HTTP client, cookies, and `resolveCover` hook when supported.
    public func sourceImage(sourceId: String, url rawUrl: String) async throws -> Data? {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, sourceId != "local" else { return nil }

        let key = "\(sourceId)\n\(trimmed)"
        if let existing = inFlightSourceImages[key] {
            return try await existing.value
        }

        let task = Task<Data?, Error> {
            try await self.fetchRemoteCoverBytes(sourceId: sourceId, comicId: nil, coverUrl: trimmed)
        }
        inFlightSourceImages[key] = task
        defer { inFlightSourceImages.removeValue(forKey: key) }
        return try await task.value
    }

    public func cover(for comic: ComicSummary) async throws -> Data? {
        if comic.sourceId == "local" {
            return try await importedComicsRepository?.cover(id: comic.id)
        }
        if let cached = await cachedCover(for: comic) {
            return cached
        }

        let identityKey = comic.identity.key
        if (comic.coverUrl?.isEmpty ?? true) && explicitNoCoverKeys.contains(identityKey) {
            return nil
        }

        if let existing = inFlightCovers[identityKey] {
            return try await existing.value
        }

        let task = Task<Data?, Error> {
            try await self.loadOrFetchRemoteCover(for: comic)
        }
        inFlightCovers[identityKey] = task
        defer { inFlightCovers.removeValue(forKey: identityKey) }
        return try await task.value
    }

    private func loadOrFetchRemoteCover(for comic: ComicSummary) async throws -> Data? {
        var resolvedComic = comic
        if resolvedComic.coverUrl?.isEmpty ?? true {
            if let cachedDetail = await comicCache.getDetail(for: comic.identity),
                let url = cachedDetail.summary.coverUrl, !url.isEmpty
            {
                resolvedComic = cachedDetail.summary
            } else if let snapshot = try? await snapshotRepository?.load(identity: comic.identity),
                let url = snapshot.coverUrl, !url.isEmpty
            {
                resolvedComic = snapshot
            } else if sourceRepository != nil {
                let fetchedDetails = try await coverLimiter.run {
                    try await self.details(identity: comic.identity)
                }
                if let url = fetchedDetails.summary.coverUrl, !url.isEmpty {
                    resolvedComic = fetchedDetails.summary
                    explicitNoCoverKeys.remove(comic.identity.key)
                } else {
                    explicitNoCoverKeys.insert(comic.identity.key)
                    return nil
                }
            } else {
                return nil
            }
        } else {
            explicitNoCoverKeys.remove(comic.identity.key)
        }

        if let cached = await cachedCover(for: resolvedComic) {
            return cached
        }
        guard let coverUrl = resolvedComic.coverUrl, !coverUrl.isEmpty, let key = Self.coverKey(for: resolvedComic)
        else {
            return nil
        }

        let data = try await fetchRemoteCoverBytes(
            sourceId: resolvedComic.sourceId,
            comicId: resolvedComic.id,
            coverUrl: coverUrl
        )
        try? await coverCache.put(key: key, data: data)
        return data
    }

    private func fetchRemoteCoverBytes(
        sourceId: String,
        comicId: String?,
        coverUrl: String
    ) async throws -> Data {
        for attempt in 0..<Self.maxCoverRetryAttempts {
            try Task.checkCancellation()
            do {
                return try await coverLimiter.run {
                    try await self.fetchRemoteCoverOnce(
                        sourceId: sourceId,
                        comicId: comicId,
                        coverUrl: coverUrl
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let canRetry = (attempt + 1) < Self.maxCoverRetryAttempts && Self.isRetryableCoverError(error)
                guard canRetry else {
                    throw error
                }
                let delayNs = UInt64(300 * (attempt + 1)) * 1_000_000
                try await coverRetryDelay(delayNs)
            }
        }
        throw SourceException(code: "requestFailed", message: "Cover fetch failed")
    }

    private func fetchRemoteCoverOnce(
        sourceId: String,
        comicId: String?,
        coverUrl: String
    ) async throws -> Data {
        if let sourceRepository {
            do {
                let instance = try await sourceRepository.load(sourceId: sourceId)
                let spec: ImageRequestSpec
                if await instance.supports(.resolveCover) {
                    spec = try await instance.resolveCover(coverUrl: coverUrl, comicId: comicId)
                } else {
                    spec = ImageRequestSpec(url: coverUrl)
                }
                guard let url = URL(string: spec.url) else {
                    throw SourceException(code: "invalidData", message: "Invalid cover URL: \(spec.url)")
                }
                let response = try await instance.host.httpClient.send(
                    HTTPRequestOptions(
                        url: url,
                        method: "GET",
                        headers: spec.headers,
                        maxResponseBytes: HTTPRequestOptions.maxBinaryResponseBytes
                    )
                )
                guard (200...299).contains(response.statusCode) else {
                    throw SourceException.imageHttp(response.statusCode)
                }
                return response.body
            } catch let error as SourceException where error.code == "notFound" || error.code == "disabled" {
                if let httpTransport, let url = URL(string: coverUrl) {
                    let response = try await httpTransport.send(
                        HTTPRequestOptions(
                            url: url,
                            method: "GET",
                            maxResponseBytes: HTTPRequestOptions.maxBinaryResponseBytes
                        )
                    )
                    guard (200...299).contains(response.statusCode) else {
                        throw SourceException.imageHttp(response.statusCode)
                    }
                    return response.body
                }
                throw error
            }
        } else if let httpTransport, let url = URL(string: coverUrl) {
            let response = try await httpTransport.send(
                HTTPRequestOptions(
                    url: url,
                    method: "GET",
                    maxResponseBytes: HTTPRequestOptions.maxBinaryResponseBytes
                )
            )
            guard (200...299).contains(response.statusCode) else {
                throw SourceException.imageHttp(response.statusCode)
            }
            return response.body
        } else {
            throw SourceException(code: "notFound", message: "No source or HTTP transport available for cover")
        }
    }

    private static func isRetryableCoverError(_ error: Error) -> Bool {
        if let sourceError = error as? SourceException {
            if let status = sourceError.httpStatus {
                return status >= 500 || status == 429
            }
            return retryableCoverErrorCodes.contains(sourceError.code)
        }
        return error is HTTPClientError || error is URLError
    }

    /// Fetches a comic preview thumbnail (or shared sprite sheet) using the source's HTTP client,
    /// preserving cookies and declared headers while deduplicating/caching sprite downloads across tiles.
    public func thumbnailImage(for comic: ComicSummary, target: ComicThumbnailTarget) async throws -> Data? {
        guard let urlString = target.image["url"]?.stringValue,
            let url = URL(string: urlString)
        else {
            return nil
        }

        var headers: [String: String] = [:]
        if let rawHeaders = target.image["headers"]?.objectValue {
            for (key, value) in rawHeaders {
                if let str = value.stringValue {
                    headers[key] = str
                } else if let first = value.arrayValue?.first?.stringValue {
                    headers[key] = first
                }
            }
        }

        let sortedHeaders = headers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        let spriteKey = "\(comic.sourceId)\n\(urlString)\n\(sortedHeaders)"

        if let cached = cachedThumbnailSprite(forKey: spriteKey) {
            return cached
        }
        if let existing = inFlightThumbnailSprites[spriteKey] {
            return try await existing.value
        }

        let request = HTTPRequestOptions(
            url: url,
            method: "GET",
            headers: headers,
            maxResponseBytes: HTTPRequestOptions.maxBinaryResponseBytes
        )
        let sourceRepository = self.sourceRepository
        let httpTransport = self.httpTransport
        let sourceId = comic.sourceId

        let task = Task<Data?, Error> {
            if let sourceRepository, let instance = try? await sourceRepository.load(sourceId: sourceId) {
                let response = try await instance.host.httpClient.send(request)
                guard (200...299).contains(response.statusCode) else {
                    throw SourceException.imageHttp(response.statusCode)
                }
                return response.body
            }
            if let httpTransport {
                let response = try await httpTransport.send(request)
                guard (200...299).contains(response.statusCode) else {
                    throw SourceException.imageHttp(response.statusCode)
                }
                return response.body
            }
            return nil
        }
        inFlightThumbnailSprites[spriteKey] = task
        defer { inFlightThumbnailSprites.removeValue(forKey: spriteKey) }
        let data = try await task.value
        if let data {
            storeThumbnailSprite(data, forKey: spriteKey)
        }
        return data
    }

    private func cachedThumbnailSprite(forKey key: String) -> Data? {
        guard let data = thumbnailSpriteCache[key] else { return nil }
        if let idx = thumbnailSpriteOrder.firstIndex(of: key) {
            thumbnailSpriteOrder.remove(at: idx)
        }
        thumbnailSpriteOrder.append(key)
        return data
    }

    private func storeThumbnailSprite(_ data: Data, forKey key: String) {
        guard data.count <= Self.maxThumbnailSpriteBytes else { return }
        if let existing = thumbnailSpriteCache.removeValue(forKey: key) {
            thumbnailSpriteBytes -= existing.count
            if let idx = thumbnailSpriteOrder.firstIndex(of: key) {
                thumbnailSpriteOrder.remove(at: idx)
            }
        }
        thumbnailSpriteCache[key] = data
        thumbnailSpriteOrder.append(key)
        thumbnailSpriteBytes += data.count
        while thumbnailSpriteOrder.count > Self.maxThumbnailSprites
            || thumbnailSpriteBytes > Self.maxThumbnailSpriteBytes
        {
            guard let oldestKey = thumbnailSpriteOrder.first else { break }
            thumbnailSpriteOrder.removeFirst()
            if let removed = thumbnailSpriteCache.removeValue(forKey: oldestKey) {
                thumbnailSpriteBytes -= removed.count
            }
        }
    }

    public func directory(
        for comic: ComicSummary,
        details: ComicDetails? = nil,
        offlineOnly: Bool = false
    ) async throws -> ChapterDirectory {
        if comic.sourceId == "local" {
            let localDetails = try await loadLocalDetails(comicId: comic.id)
            return try ChapterDirectory(items: localDetails.chapters)
        }

        if offlineOnly {
            let downloaded = await downloadRepository?.forComic(comic.identity) ?? []
            guard !downloaded.isEmpty else {
                throw SourceException(code: "notFound", message: "没有可离线阅读的已下载章节")
            }
            return try ChapterDirectory(items: downloaded.map(\.chapter))
        }

        if let details {
            if !details.chapters.isEmpty {
                return try ChapterDirectory(items: details.chapters)
            }
            if details.readingMode == "gallery" {
                return try ChapterDirectory(items: [
                    ChapterInfo(id: galleryChapterId, title: details.summary.title, order: 1)
                ])
            }
        }

        if details == nil, comic.readingMode == "gallery" {
            return try ChapterDirectory(items: [
                ChapterInfo(id: galleryChapterId, title: comic.title, order: 1)
            ])
        }

        if let loaded = try? await self.details(identity: comic.identity) {
            if !loaded.chapters.isEmpty {
                return try ChapterDirectory(items: loaded.chapters)
            }
            if loaded.readingMode == "gallery" {
                return try ChapterDirectory(items: [
                    ChapterInfo(id: galleryChapterId, title: loaded.summary.title, order: 1)
                ])
            }
        }

        if let downloaded = await downloadRepository?.forComic(comic.identity), !downloaded.isEmpty {
            return try ChapterDirectory(items: downloaded.map(\.chapter))
        }

        if comic.readingMode == "gallery" {
            return try ChapterDirectory(items: [
                ChapterInfo(id: galleryChapterId, title: comic.title, order: 1)
            ])
        }

        return try ChapterDirectory(items: [])
    }

    /// Resolves chapter content in priority order: local import -> downloaded offline -> remote source.
    public func chapter(
        comic: ComicSummary,
        chapterId: String,
        offlineOnly: Bool = false
    ) async throws -> any ChapterContent {
        if comic.sourceId == "local" {
            guard let importedComicsRepository else {
                throw LibraryValidationError("未配置本地漫画仓库")
            }
            return try await importedComicsRepository.chapterContent(comicId: comic.id, chapterId: chapterId)
        }

        if let downloadRepository {
            let downloaded = await downloadRepository.forComic(comic.identity)
            if let match = downloaded.first(where: { $0.chapter.id == chapterId }),
                let content = await downloadRepository.chapterContent(downloadId: match.id)
            {
                return content
            }
        }

        if offlineOnly {
            throw SourceException(code: "notFound", message: "章节未下载，无法离线阅读: \(chapterId)")
        }

        let instance = try await requireSourceInstance(sourceId: comic.sourceId)
        let supportsGallery = await instance.supports(.getGallery)
        let isGallery = chapterId == galleryChapterId && supportsGallery
        let unit: ReadingUnit
        do {
            if isGallery {
                unit = try await instance.getGallery(comicId: comic.id)
            } else {
                unit = try await instance.getChapter(comicId: comic.id, chapterId: chapterId)
            }
        } catch {
            await log?.error(
                tag: "reader",
                message: "Load chapter failed",
                sourceId: comic.sourceId,
                fields: ["comicId": comic.id, "chapterId": chapterId],
                error: "\(error)"
            )
            throw error
        }
        await log?.debug(
            tag: "reader",
            message: "Loaded chapter (\(unit.pages.count) pages)",
            sourceId: comic.sourceId,
            fields: ["comicId": comic.id, "chapterId": chapterId, "pages": "\(unit.pages.count)"]
        )
        return RemoteChapterContent(
            comicId: comic.id,
            chapterId: isGallery ? nil : chapterId,
            title: chapterId,
            pages: unit.pages,
            instance: instance
        )
    }

    public static func coverKey(for comic: ComicSummary) -> String? {
        guard let coverUrl = comic.coverUrl, !coverUrl.isEmpty else { return nil }
        return "\(comic.sourceId)::\(comic.id)::\(coverUrl)"
    }

    // MARK: - Private Helpers

    private func requireSourceInstance(sourceId: String) async throws -> SourceInstance {
        guard let sourceRepository else {
            throw SourceException(code: "unsupported", message: "Source repository is not configured")
        }
        return try await sourceRepository.load(sourceId: sourceId)
    }

    private func loadLocalDetails(comicId: String) async throws -> ComicDetails {
        guard let importedComicsRepository,
            let comic = try await importedComicsRepository.find(id: comicId)
        else {
            throw SourceException(code: "notFound", message: "本地漫画不存在: \(comicId)")
        }
        let chapters = comic.chapters.enumerated().map { index, info in
            ChapterInfo(id: info.id, title: info.title, order: Double(index + 1))
        }
        return ComicDetails(
            comic.summary,
            description: comic.metadata.description,
            chapters: chapters
        )
    }

    private func performRemoteRefresh(identity: ComicIdentity) async throws -> ComicDetails {
        let instance = try await requireSourceInstance(sourceId: identity.source)
        let sequence = await snapshotRepository?.beginRequest() ?? 0
        let detail = try await instance.getComic(id: identity.id)
        if let snapshotRepository {
            try? await snapshotRepository.observe(
                sourceId: identity.source,
                comic: detail.summary.toJSON(),
                requestSequence: sequence
            )
        }
        await comicCache.replaceDetail(detail)
        if let followingRepository {
            try? await followingRepository.observe(
                identity: identity,
                summary: detail.summary,
                chapters: detail.chapters
            )
        }
        return detail
    }
}

// MARK: - ReadingSession

public struct PreparedReadingSession: Sendable {
    public let comic: ComicSummary
    public let directory: ChapterDirectory
    public let initialChapter: ChapterInfo
    public let initialPosition: ReadingPosition
    public let progressWriter: ReadingProgressWriter
    public let historyRepository: HistoryRepository?
    public let preloadAll: Bool
    public let isOffline: Bool

    public init(
        comic: ComicSummary,
        directory: ChapterDirectory,
        initialChapter: ChapterInfo,
        initialPosition: ReadingPosition,
        progressWriter: ReadingProgressWriter,
        historyRepository: HistoryRepository? = nil,
        preloadAll: Bool = false,
        isOffline: Bool = false
    ) {
        self.comic = comic
        self.directory = directory
        self.initialChapter = initialChapter
        self.initialPosition = initialPosition
        self.progressWriter = progressWriter
        self.historyRepository = historyRepository
        self.preloadAll = preloadAll
        self.isOffline = isOffline
    }
}

public enum ReadingSession {
    public static func prepare(
        comic: ComicSummary,
        details: ComicDetails? = nil,
        requestedChapterId: String? = nil,
        policy: ReadingResumePolicy = .firstAvailableChapter,
        isOffline: Bool = false,
        comicRepository: ComicRepository,
        historyRepository: HistoryRepository
    ) async throws -> PreparedReadingSession {
        let offlineOnly = isOffline && comic.sourceId != "local"
        let directory: ChapterDirectory
        if offlineOnly {
            directory = try await comicRepository.directory(for: comic, details: nil, offlineOnly: true)
        } else if requestedChapterId == galleryChapterId {
            directory = try ChapterDirectory(items: [
                ChapterInfo(id: galleryChapterId, title: comic.title, order: 1)
            ])
        } else {
            directory = try await comicRepository.directory(for: comic, details: details)
        }
        let history = try await historyRepository.find(identity: comic.identity)

        let targetChapterId: String
        if let requestedChapterId {
            try await directory.requireChapter(id: requestedChapterId)
            targetChapterId = requestedChapterId
        } else if let history {
            do {
                try await directory.requireChapter(id: history.chapterId)
                targetChapterId = history.chapterId
            } catch {
                switch policy {
                case .requireSavedChapter:
                    throw error
                case .firstAvailableChapter:
                    targetChapterId = try await directory.first()
                }
            }
        } else {
            targetChapterId = try await directory.first()
        }

        let items = await directory.items
        guard let initialChapter = items.first(where: { $0.id == targetChapterId }) else {
            throw SourceException(code: "notFound", message: "章节不存在: \(targetChapterId)")
        }

        let positionInfo = try await directory.chapterPosition(id: initialChapter.id)
        let initialPosition: ReadingPosition
        if history?.chapterId == initialChapter.id, let saved = history?.position {
            initialPosition = saved
        } else {
            initialPosition = ReadingPosition()
        }

        let progressWriter = ReadingProgressWriter { position in
            let entry = HistoryEntry(
                identity: comic.identity,
                chapterId: initialChapter.id,
                chapterNumber: positionInfo.number,
                hasMultipleChapters: positionInfo.hasMultipleChapters,
                title: initialChapter.title,
                comicTitle: comic.title,
                coverUrl: comic.coverUrl,
                snapshot: comic,
                pageCount: history?.chapterId == initialChapter.id ? (history?.pageCount ?? 0) : 0,
                position: position,
                lastReadAt: Date()
            )
            try await historyRepository.save(entry)
        }

        return PreparedReadingSession(
            comic: comic,
            directory: directory,
            initialChapter: initialChapter,
            initialPosition: initialPosition,
            progressWriter: progressWriter,
            historyRepository: historyRepository,
            isOffline: offlineOnly
        )
    }
}

// MARK: - ComicCacheRetention

/// Keeps retained comic detail and cover keys synchronized across user library collections.
public actor ComicCacheRetention {
    private let comicCache: ComicCache
    private let coverCache: CoverCache
    private let favoritesRepository: FavoritesRepository?
    private let historyRepository: HistoryRepository?
    private let readLaterRepository: ReadLaterRepository?
    private let followingRepository: FollowingRepository?
    private let downloadRepository: DownloadRepository?

    public init(
        comicCache: ComicCache,
        coverCache: CoverCache,
        favoritesRepository: FavoritesRepository? = nil,
        historyRepository: HistoryRepository? = nil,
        readLaterRepository: ReadLaterRepository? = nil,
        followingRepository: FollowingRepository? = nil,
        downloadRepository: DownloadRepository? = nil
    ) {
        self.comicCache = comicCache
        self.coverCache = coverCache
        self.favoritesRepository = favoritesRepository
        self.historyRepository = historyRepository
        self.readLaterRepository = readLaterRepository
        self.followingRepository = followingRepository
        self.downloadRepository = downloadRepository
    }

    public func sync() async throws {
        var comicKeys: Set<String> = []
        var coverKeys: Set<String> = []

        func retain(_ summary: ComicSummary) {
            comicKeys.insert(summary.identity.key)
            if let coverKey = ComicRepository.coverKey(for: summary) {
                coverKeys.insert(coverKey)
            }
        }

        if let favorites = try await favoritesRepository?.load() {
            for comic in favorites.comics {
                retain(favorites.summary(for: comic))
            }
        }
        if let history = try await historyRepository?.list() {
            for entry in history {
                retain(entry.summary)
            }
        }
        if let readLater = try await readLaterRepository?.list() {
            for entry in readLater {
                retain(entry.summary)
            }
        }
        if let following = try await followingRepository?.list() {
            for entry in following {
                retain(entry.comic)
            }
        }
        if let downloaded = await downloadRepository?.downloaded() {
            for item in downloaded {
                retain(item.comic)
            }
        }
        if let tasks = await downloadRepository?.tasks() {
            for task in tasks {
                retain(task.content.comic)
            }
        }

        await comicCache.updateRetention(comicKeys)
        await coverCache.updateRetention(coverKeys)
    }
}

// MARK: - FollowingCheckCoordinator

public struct FollowingCheckResult: Sendable, Equatable {
    public let identity: ComicIdentity
    public let updated: Bool
    public let unreadCount: Int
    public let error: String?

    public init(identity: ComicIdentity, updated: Bool, unreadCount: Int, error: String? = nil) {
        self.identity = identity
        self.updated = updated
        self.unreadCount = unreadCount
        self.error = error
    }
}

/// Batches update checks across followed comics with global and per-source concurrency limits.
public actor FollowingCheckCoordinator {
    public static let maxGlobal = 4
    public static let maxPerSource = 2

    public let followingRepository: FollowingRepository
    public let comicRepository: ComicRepository
    public let preferences: FollowingPreferences

    private var activeGlobal = 0
    private var activePerSource: [String: Int] = [:]
    private var waiting: [(sourceId: String, continuation: CheckedContinuation<Void, Never>)] = []

    public init(
        followingRepository: FollowingRepository,
        comicRepository: ComicRepository,
        preferences: FollowingPreferences
    ) {
        self.followingRepository = followingRepository
        self.comicRepository = comicRepository
        self.preferences = preferences
    }

    public func check(identity: ComicIdentity) async throws -> FollowingCheckResult {
        await acquireSlot(for: identity.source)
        defer { releaseSlot(for: identity.source) }

        let before = try await followingRepository.list().first { $0.comic.identity == identity }
        let beforeUnread = before?.unread.count ?? 0
        do {
            let detail = try await comicRepository.refreshInformation(identity: identity)
            try await followingRepository.observe(
                identity: identity,
                summary: detail.summary,
                chapters: detail.chapters
            )
            let after = try await followingRepository.list().first { $0.comic.identity == identity }
            let afterUnread = after?.unread.count ?? 0
            return FollowingCheckResult(
                identity: identity,
                updated: afterUnread > beforeUnread,
                unreadCount: afterUnread
            )
        } catch {
            return FollowingCheckResult(
                identity: identity,
                updated: false,
                unreadCount: beforeUnread,
                error: "\(error)"
            )
        }
    }

    public func checkAll() async throws -> [FollowingCheckResult] {
        let entries = try await followingRepository.list()
        guard !entries.isEmpty else { return [] }
        return await withTaskGroup(of: FollowingCheckResult.self) { group in
            for entry in entries {
                let identity = entry.comic.identity
                group.addTask {
                    (try? await self.check(identity: identity))
                        ?? FollowingCheckResult(
                            identity: identity,
                            updated: false,
                            unreadCount: entry.unread.count
                        )
                }
            }
            var results: [FollowingCheckResult] = []
            results.reserveCapacity(entries.count)
            for await result in group {
                results.append(result)
            }
            return results
        }
    }

    /// Runs `checkAll()` at most once per calendar day when auto-check is enabled.
    /// Returns `nil` when auto-check is disabled or already claimed for the day.
    public func checkAutomatically(now: Date = Date()) async throws -> [FollowingCheckResult]? {
        guard try await preferences.claimDay(now) else {
            return nil
        }
        return try await checkAll()
    }

    private func acquireSlot(for sourceId: String) async {
        if canAcquire(for: sourceId) {
            activeGlobal += 1
            activePerSource[sourceId, default: 0] += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiting.append((sourceId: sourceId, continuation: continuation))
        }
    }

    private func releaseSlot(for sourceId: String) {
        activeGlobal = max(0, activeGlobal - 1)
        let nextSourceCount = max(0, (activePerSource[sourceId] ?? 0) - 1)
        if nextSourceCount == 0 {
            activePerSource.removeValue(forKey: sourceId)
        } else {
            activePerSource[sourceId] = nextSourceCount
        }
        wakeEligibleWaiters()
    }

    private func canAcquire(for sourceId: String) -> Bool {
        activeGlobal < Self.maxGlobal && (activePerSource[sourceId] ?? 0) < Self.maxPerSource
    }

    private func wakeEligibleWaiters() {
        var index = 0
        while index < waiting.count && activeGlobal < Self.maxGlobal {
            let candidate = waiting[index]
            if canAcquire(for: candidate.sourceId) {
                waiting.remove(at: index)
                activeGlobal += 1
                activePerSource[candidate.sourceId, default: 0] += 1
                candidate.continuation.resume()
            } else {
                index += 1
            }
        }
    }
}
