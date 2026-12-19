import Foundation

// MARK: - ComicDetailViewModel

/// Presentation state and actions for the comic detail screen.
public actor ComicDetailViewModel {
    public static let collapsedChapterLimit = 10

    public let identity: ComicIdentity
    public let initialSummary: ComicSummary?
    public let comicRepository: ComicRepository
    public let favoritesRepository: FavoritesRepository?
    public let readLaterRepository: ReadLaterRepository?
    public let followingRepository: FollowingRepository?
    public let downloadRepository: DownloadRepository?

    public private(set) var details: ComicDetails?
    public private(set) var directory: ChapterDirectory?
    public private(set) var allChapters: [ChapterInfo] = []
    public private(set) var chapterGroups: [ChapterGroupInfo] = []
    public private(set) var selectedGroupId: String?
    public private(set) var isChaptersAscending: Bool = true
    public private(set) var isChaptersExpanded: Bool = false
    public private(set) var isLiked: Bool = false
    public private(set) var likesCount: Int?
    public private(set) var isReadLater: Bool = false
    public private(set) var isFollowing: Bool = false
    public private(set) var isFavorited: Bool = false
    public private(set) var thumbnails: [ComicThumbnailTarget] = []
    public private(set) var thumbnailsCursor: String?
    public private(set) var hasMoreThumbnails: Bool = true
    public private(set) var isLoadingThumbnails: Bool = false
    public private(set) var recommendations: [ComicSummary] = []
    public private(set) var isLoading: Bool = false
    public private(set) var error: String?

    public init(
        identity: ComicIdentity,
        initialSummary: ComicSummary? = nil,
        comicRepository: ComicRepository,
        favoritesRepository: FavoritesRepository? = nil,
        readLaterRepository: ReadLaterRepository? = nil,
        followingRepository: FollowingRepository? = nil,
        downloadRepository: DownloadRepository? = nil
    ) {
        self.identity = identity
        self.initialSummary = initialSummary
        self.comicRepository = comicRepository
        self.favoritesRepository = favoritesRepository
        self.readLaterRepository = readLaterRepository
        self.followingRepository = followingRepository
        self.downloadRepository = downloadRepository
    }

    public var summary: ComicSummary {
        details?.summary ?? initialSummary ?? ComicSummary(sourceId: identity.source, id: identity.id, title: "")
    }

    private var groupFilteredChapters: [ChapterInfo] {
        let filtered: [ChapterInfo]
        if chapterGroups.contains(where: { $0.id != nil }), let selectedGroupId {
            filtered = allChapters.filter { $0.groupId == selectedGroupId }
        } else if chapterGroups.count > 1 {
            filtered = allChapters.filter { $0.groupId == selectedGroupId }
        } else {
            filtered = allChapters
        }
        return filtered.sorted { lhs, rhs in
            isChaptersAscending ? lhs.order < rhs.order : lhs.order > rhs.order
        }
    }

    public var filteredChapterCount: Int {
        groupFilteredChapters.count
    }

    public var canExpandChapters: Bool {
        groupFilteredChapters.count > Self.collapsedChapterLimit
    }

    public var visibleChapters: [ChapterInfo] {
        let sorted = groupFilteredChapters
        if isChaptersExpanded || sorted.count <= Self.collapsedChapterLimit {
            return sorted
        }
        return Array(sorted.prefix(Self.collapsedChapterLimit))
    }

    public private(set) var canLike: Bool = false
    public private(set) var canComment: Bool = false
    public private(set) var canThumbnails: Bool = false
    public private(set) var canRecommendations: Bool = false
    public private(set) var sourceName: String = ""
    public private(set) var sourceDisplay: SourceDisplay?

    public func load(forceRefresh: Bool = true) async {
        isLoading = true
        error = nil
        await refreshSourceCapabilities()
        do {
            let loaded = try await comicRepository.details(identity: identity, forceRefresh: forceRefresh)
            try await applyDetails(loaded)
            await refreshMembershipFlags()
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func refreshInformation() async {
        isLoading = true
        error = nil
        await refreshSourceCapabilities()
        do {
            let loaded = try await comicRepository.refreshInformation(identity: identity)
            try await applyDetails(loaded)
            await refreshMembershipFlags()
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    private func refreshSourceCapabilities() async {
        guard identity.source != "local" else {
            canLike = false
            canComment = false
            canThumbnails = false
            canRecommendations = false
            sourceName = "本地漫画"
            sourceDisplay = nil
            return
        }
        sourceName = identity.source
        guard let sourceRepository = comicRepository.sourceRepository,
            let instance = try? await sourceRepository.load(sourceId: identity.source)
        else {
            canLike = false
            canComment = false
            canThumbnails = false
            canRecommendations = false
            sourceDisplay = nil
            return
        }
        sourceName = instance.manifest.name
        sourceDisplay = instance.descriptor.display
        canLike = await instance.supports(.setLike)
        canComment = await instance.supports(.getComments)
        canThumbnails = await instance.supports(.getThumbnails)
        canRecommendations = await instance.supports(.getRecommendations)
    }

    public func selectGroup(_ groupId: String?) {
        selectedGroupId = groupId
    }

    public func toggleChapterOrder() {
        isChaptersAscending.toggle()
    }

    public func setChaptersExpanded(_ expanded: Bool) {
        isChaptersExpanded = expanded
    }

    public func toggleChaptersExpanded() {
        isChaptersExpanded.toggle()
    }

    @discardableResult
    public func toggleLike() async throws -> ComicLike {
        let target = !isLiked
        let like = try await comicRepository.setLike(identity: identity, isLiked: target)
        isLiked = like.isLiked
        likesCount = like.likesCount
        if let current = details {
            details = current.withLike(like)
        }
        return like
    }

    public func loadMoreThumbnails() async {
        guard !isLoadingThumbnails, hasMoreThumbnails else { return }
        isLoadingThumbnails = true
        do {
            let batch = try await comicRepository.thumbnails(identity: identity, cursor: thumbnailsCursor)
            if batch.isEmpty {
                hasMoreThumbnails = false
            } else {
                let existingIds = Set(thumbnails.map(\.id))
                let unique = batch.filter { !existingIds.contains($0.id) }
                thumbnails.append(contentsOf: unique)
                thumbnailsCursor = batch.last?.id
                if unique.isEmpty {
                    hasMoreThumbnails = false
                }
            }
            isLoadingThumbnails = false
        } catch {
            self.error = "\(error)"
            isLoadingThumbnails = false
        }
    }

    public func loadRecommendations() async {
        do {
            recommendations = try await comicRepository.recommendations(identity: identity)
        } catch {
            self.error = "\(error)"
        }
    }

    @discardableResult
    public func toggleReadLater() async throws -> Bool {
        guard let readLaterRepository else {
            throw LibraryValidationError("未配置稍后再看仓库")
        }
        if isReadLater {
            try await readLaterRepository.delete(identities: [identity])
            isReadLater = false
        } else {
            let currentSummary = summary
            let entry = ReadLaterEntry(
                identity: identity,
                title: currentSummary.title,
                coverUrl: currentSummary.coverUrl,
                snapshot: currentSummary,
                addedAt: Date()
            )
            try await readLaterRepository.add(entry)
            isReadLater = true
        }
        return isReadLater
    }

    @discardableResult
    public func toggleFollowing() async throws -> Bool {
        guard let followingRepository else {
            throw LibraryValidationError("未配置追更仓库")
        }
        if isFollowing {
            try await followingRepository.delete(identities: [identity])
            isFollowing = false
        } else {
            try await followingRepository.add(summary: summary, chapters: allChapters)
            isFollowing = true
        }
        return isFollowing
    }

    @discardableResult
    public func enqueueChapterDownload(_ chapter: ChapterInfo) async throws -> DownloadEnqueueResult {
        guard let downloadRepository else {
            throw LibraryValidationError("未配置下载仓库")
        }
        return try await downloadRepository.enqueue(comic: summary, chapter: chapter)
    }

    @discardableResult
    public func enqueueGalleryDownload() async throws -> DownloadEnqueueResult {
        guard let downloadRepository else {
            throw LibraryValidationError("未配置下载仓库")
        }
        let galleryChapter = ChapterInfo(id: galleryChapterId, title: summary.title, order: 1)
        return try await downloadRepository.enqueue(comic: summary, chapter: galleryChapter)
    }

    private func applyDetails(_ loaded: ComicDetails) async throws {
        details = loaded
        isLiked = loaded.isLiked
        likesCount = loaded.likesCount
        let dir = try await comicRepository.directory(for: loaded.summary, details: loaded)
        directory = dir
        allChapters = await dir.items
        chapterGroups = await dir.groups
        if let current = selectedGroupId, chapterGroups.contains(where: { $0.id == current }) {
            selectedGroupId = current
        } else {
            selectedGroupId = chapterGroups.first?.id
        }
    }

    private func refreshMembershipFlags() async {
        if let favoritesRepository, let snapshot = try? await favoritesRepository.load() {
            isFavorited = snapshot.contains(identity)
        }
        if let readLaterRepository, let entries = try? await readLaterRepository.list() {
            isReadLater = entries.contains { $0.identity == identity }
        }
        if let followingRepository, let entries = try? await followingRepository.list() {
            isFollowing = entries.contains { $0.comic.identity == identity }
        }
    }
}

// MARK: - CommentsViewModel

/// Presentation state and actions for paginated comic comments or nested comment replies.
public actor CommentsViewModel {
    public let identity: ComicIdentity
    public let commentId: String?
    public let comicRepository: ComicRepository
    public let filterPreferences: CommentFilterPreferences

    public private(set) var allComments: [ComicComment] = []
    public private(set) var comments: [ComicComment] = []
    public private(set) var filteredOutCount: Int = 0
    public private(set) var isFilterEnabled: Bool = true
    public private(set) var canReadReplies: Bool = false
    public private(set) var keywords: [String] = []
    public private(set) var pagination: PaginationCursorState = PaginationCursorState()
    public private(set) var error: String?

    public init(
        identity: ComicIdentity,
        commentId: String? = nil,
        comicRepository: ComicRepository,
        filterPreferences: CommentFilterPreferences
    ) {
        self.identity = identity
        self.commentId = commentId
        self.comicRepository = comicRepository
        self.filterPreferences = filterPreferences
    }

    public func refresh() async {
        keywords = await filterPreferences.loadKeywords()
        pagination.beginLoad(reset: true)
        error = nil
        do {
            let page = try await fetchPage(page: 1)
            allComments = page.items
            canReadReplies = page.canReadReplies
            recomputeFiltered()
            pagination.finishLoad(
                page: 1,
                totalPages: page.totalPages,
                hasMore: 1 < page.totalPages
            )
        } catch {
            let message = "\(error)"
            pagination.fail(message)
            self.error = message
        }
    }

    public func loadNext() async {
        guard pagination.hasMore, !pagination.isLoading, !pagination.isLoadingMore else { return }
        let nextPage = pagination.page + 1
        pagination.beginLoad(reset: false)
        error = nil
        do {
            let page = try await fetchPage(page: nextPage)
            allComments.append(contentsOf: page.items)
            canReadReplies = page.canReadReplies
            recomputeFiltered()
            pagination.finishLoad(
                page: nextPage,
                totalPages: page.totalPages,
                hasMore: nextPage < page.totalPages
            )
        } catch {
            let message = "\(error)"
            pagination.fail(message)
            self.error = message
        }
    }

    public func setFilterEnabled(_ enabled: Bool) {
        isFilterEnabled = enabled
        recomputeFiltered()
    }

    public func toggleFilterEnabled() {
        isFilterEnabled.toggle()
        recomputeFiltered()
    }

    public func reloadKeywords() async {
        keywords = await filterPreferences.loadKeywords()
        recomputeFiltered()
    }

    private func fetchPage(page: Int) async throws -> ComicCommentPage {
        if let commentId {
            return try await comicRepository.commentReplies(identity: identity, commentId: commentId, page: page)
        }
        return try await comicRepository.comments(identity: identity, page: page)
    }

    private func recomputeFiltered() {
        guard isFilterEnabled, !keywords.isEmpty else {
            comments = allComments
            filteredOutCount = 0
            return
        }
        let loweredKeywords = keywords.map { $0.lowercased() }
        let visible = allComments.filter { comment in
            let text = comment.content.lowercased()
            return !loweredKeywords.contains { text.contains($0) }
        }
        comments = visible
        filteredOutCount = allComments.count - visible.count
    }
}

// MARK: - ChapterDownloadsViewModel

/// Presentation state and actions for batch-selecting and enqueueing chapter downloads.
public actor ChapterDownloadsViewModel {
    public let comic: ComicSummary
    public let directory: ChapterDirectory
    public let downloadRepository: DownloadRepository

    public private(set) var chapters: [ChapterInfo] = []
    public private(set) var groups: [ChapterGroupInfo] = []
    public private(set) var selectedGroupId: String?
    public private(set) var downloadedIds: Set<String> = []
    public private(set) var queuedIds: Set<String> = []
    public private(set) var selection: SelectionState<String> = SelectionState()
    public private(set) var isComplete: Bool = false
    public private(set) var isLoading: Bool = false
    public private(set) var isEnqueuing: Bool = false
    public private(set) var error: String?

    public init(
        comic: ComicSummary,
        directory: ChapterDirectory,
        downloadRepository: DownloadRepository
    ) {
        self.comic = comic
        self.directory = directory
        self.downloadRepository = downloadRepository
    }

    public var disabledIds: Set<String> {
        downloadedIds.union(queuedIds)
    }

    public var groupChapters: [ChapterInfo] {
        if groups.count > 1 {
            return chapters.filter { $0.groupId == selectedGroupId }
        }
        return chapters
    }

    public var selectableGroupChapters: [ChapterInfo] {
        let disabled = disabledIds
        return groupChapters.filter { !disabled.contains($0.id) }
    }

    public func load() async {
        isLoading = true
        error = nil
        do {
            chapters = await directory.items
            let isDirectoryComplete = await directory.complete
            if chapters.isEmpty && !isDirectoryComplete {
                try await directory.loadNext()
                chapters = await directory.items
            }
            isComplete = await directory.complete
            groups = await directory.groups
            if let current = selectedGroupId, groups.contains(where: { $0.id == current }) {
                selectedGroupId = current
            } else {
                selectedGroupId = groups.first?.id
            }
            await refreshDisabledStates()
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func loadMoreChapters() async {
        guard !isComplete else { return }
        isLoading = true
        error = nil
        do {
            try await directory.loadNext()
            chapters = await directory.items
            isComplete = await directory.complete
            groups = await directory.groups
            if selectedGroupId == nil {
                selectedGroupId = groups.first?.id
            }
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func selectGroup(_ groupId: String?) {
        selectedGroupId = groupId
    }

    public func isDisabled(_ chapterId: String) -> Bool {
        disabledIds.contains(chapterId)
    }

    public func toggleSelection(_ chapterId: String) {
        guard !disabledIds.contains(chapterId) else { return }
        selection.toggle(chapterId)
    }

    public func selectAllInGroup() {
        selection.selectAll(selectableGroupChapters.map(\.id))
    }

    public func clearSelection() {
        selection.clear()
    }

    public func invertSelection() {
        selection.invert(among: selectableGroupChapters.map(\.id))
    }

    @discardableResult
    public func enqueueSelected() async throws -> DownloadEnqueueResult {
        isEnqueuing = true
        error = nil
        defer { isEnqueuing = false }

        let targetIds = selection.selected.subtracting(disabledIds)
        let targets = chapters.filter { targetIds.contains($0.id) }
        var added = 0
        var alreadyQueued = 0
        var alreadyDownloaded = 0

        for chapter in targets {
            let result = try await downloadRepository.enqueue(comic: comic, chapter: chapter)
            added += result.added
            alreadyQueued += result.alreadyQueued
            alreadyDownloaded += result.alreadyDownloaded
        }
        selection.clear()
        await refreshDisabledStates()
        return DownloadEnqueueResult(
            added: added,
            alreadyQueued: alreadyQueued,
            alreadyDownloaded: alreadyDownloaded
        )
    }

    private func refreshDisabledStates() async {
        let identity = comic.identity
        let downloaded = await downloadRepository.forComic(identity)
        downloadedIds = Set(downloaded.map(\.chapter.id))

        let tasks = await downloadRepository.tasks()
        let key = identity.key
        queuedIds = Set(tasks.filter { $0.content.comic.identity.key == key }.map(\.content.chapter.id))
    }
}

// MARK: - ReaderViewModel

/// Presentation state and actions for reading a comic chapter with in-memory caching and preload.
public actor ReaderViewModel {
    public let session: PreparedReadingSession
    public let readerPreferences: ReaderPreferences
    public let comicRepository: ComicRepository
    public let imageFavoritesRepository: ImageFavoritesRepository?
    public let followingRepository: FollowingRepository?
    public let readLaterRepository: ReadLaterRepository?
    public let log: AppLog?

    public var canChooseChapters: Bool { session.comic.readingMode != "gallery" }
    public var canSwitchAdjacent: Bool { session.comic.readingMode != "gallery" }

    public private(set) var chapter: ChapterInfo
    public private(set) var chapterContent: (any ChapterContent)?
    public private(set) var pageCount: Int = 0
    public private(set) var pageIndex: Int = 0
    public private(set) var pageOffset: Double = 0
    public private(set) var isControlsVisible: Bool = false
    public private(set) var settings: ReaderSettings = ReaderSettings()
    public private(set) var preloadProgress: (completed: Int, total: Int)?
    public private(set) var hasPreviousChapter: Bool = false
    public private(set) var hasNextChapter: Bool = false
    public private(set) var hasPreviousChapterState: Bool? = nil
    public private(set) var hasNextChapterState: Bool? = nil
    public private(set) var previousChapterTitle: String?
    public private(set) var nextChapterTitle: String?
    public private(set) var isLoading: Bool = false
    public private(set) var error: String?

    private var activeProgressWriter: ReadingProgressWriter
    private var previousProgressWriters: [ReadingProgressWriter] = []
    private var pageCache: [Int: Data] = [:]
    private var pageCacheOrder: [Int] = []

    public init(
        session: PreparedReadingSession,
        readerPreferences: ReaderPreferences,
        comicRepository: ComicRepository,
        imageFavoritesRepository: ImageFavoritesRepository? = nil,
        followingRepository: FollowingRepository? = nil,
        readLaterRepository: ReadLaterRepository? = nil,
        log: AppLog? = nil
    ) {
        self.session = session
        self.readerPreferences = readerPreferences
        self.comicRepository = comicRepository
        self.imageFavoritesRepository = imageFavoritesRepository
        self.followingRepository = followingRepository
        self.readLaterRepository = readLaterRepository
        self.log = log
        self.chapter = session.initialChapter
        self.pageIndex = session.initialPosition.pageIndex
        self.pageOffset = session.initialPosition.pageOffset
        self.activeProgressWriter = session.progressWriter
    }

    public func open() async {
        isLoading = true
        error = nil
        settings = await readerPreferences.load()
        do {
            try await loadChapter(session.initialChapter, initialPosition: session.initialPosition)
            isLoading = false
            if let readLaterRepository {
                _ = try? await readLaterRepository.delete(identities: [session.comic.identity])
            }
        } catch {
            self.error = "\(error)"
            isLoading = false
            await log?.error(
                tag: "reader",
                message: "Open chapter failed",
                sourceId: session.comic.sourceId,
                fields: ["comicId": session.comic.id, "chapterId": session.initialChapter.id],
                error: "\(error)"
            )
        }
    }

    public func cachedPageData(at index: Int) -> Data? {
        pageCache[index]
    }

    public func pageData(at index: Int) async throws -> Data {
        if let cached = pageCache[index] {
            rememberPageCache(index, data: cached)
            return cached
        }
        guard let chapterContent else {
            throw LibraryValidationError("章节尚未加载")
        }
        let data = try await chapterContent.readPage(index)
        rememberPageCache(index, data: data)
        return data
    }

    private func rememberPageCache(_ index: Int, data: Data) {
        let limit = max(4, settings.preloadPages + 2)
        pageCache[index] = data
        pageCacheOrder.removeAll { $0 == index }
        pageCacheOrder.append(index)
        while pageCacheOrder.count > limit {
            let evicted = pageCacheOrder.removeFirst()
            pageCache.removeValue(forKey: evicted)
        }
    }

    public func preloadAround(_ index: Int) async {
        guard pageCount > 0, settings.preloadPages > 0 else { return }
        let start = max(0, index)
        let end = min(pageCount - 1, index + settings.preloadPages)
        guard start <= end else { return }
        for page in start...end {
            if pageCache[page] == nil {
                _ = try? await pageData(at: page)
            }
        }
    }

    public func preloadAll() async {
        guard pageCount > 0 else { return }
        preloadProgress = (completed: 0, total: pageCount)
        var completed = 0
        for index in 0..<pageCount {
            if pageCache[index] == nil {
                _ = try? await pageData(at: index)
            }
            completed += 1
            preloadProgress = (completed: completed, total: pageCount)
        }
    }

    public func reportPosition(_ position: ReadingPosition) async {
        let maxIndex = max(0, pageCount - 1)
        let clamped = min(max(position.pageIndex, 0), maxIndex)
        let clampedOffset = position.pageOffset.isFinite ? min(max(position.pageOffset, 0), 1) : 0
        pageIndex = clamped
        pageOffset = clampedOffset
        await activeProgressWriter.report(
            ReadingPosition(pageIndex: clamped, pageOffset: clampedOffset, completed: position.completed)
        )
    }

    public func setPageIndex(_ index: Int, offset: Double = 0, completed: Bool? = nil) async {
        let maxIndex = max(0, pageCount - 1)
        let clamped = min(max(index, 0), maxIndex)
        let isCompleted = completed ?? (pageCount > 0 && clamped == maxIndex)
        await reportPosition(ReadingPosition(pageIndex: clamped, pageOffset: offset, completed: isCompleted))
    }

    public func nextPage() async {
        if pageIndex + 1 < pageCount {
            await setPageIndex(pageIndex + 1, offset: 0)
        }
    }

    public func previousPage() async {
        if pageIndex > 0 {
            await setPageIndex(pageIndex - 1, offset: 0)
        }
    }

    public func toggleControls() {
        isControlsVisible.toggle()
    }

    public func updateSettings(_ next: ReaderSettings) async throws {
        try await readerPreferences.save(next)
        settings = next
    }

    public func switchToChapter(_ chapterId: String) async {
        isLoading = true
        error = nil
        await flushProgress()
        do {
            try await session.directory.requireChapter(id: chapterId)
            let items = await session.directory.items
            guard let target = items.first(where: { $0.id == chapterId }) else {
                throw SourceException(code: "notFound", message: "章节不存在: \(chapterId)")
            }
            try await loadChapter(target, initialPosition: ReadingPosition())
            isLoading = false
        } catch {
            self.error = "\(error)"
            isLoading = false
        }
    }

    public func switchToAdjacent(direction: Int) async {
        guard direction != 0 else { return }
        do {
            if let targetId = try await session.directory.adjacent(id: chapter.id, direction: direction) {
                await switchToChapter(targetId)
            }
        } catch {
            self.error = "\(error)"
        }
    }

    public func isImageFavorited(pageIndex: Int) async -> Bool {
        guard let imageFavoritesRepository, session.comic.sourceId != "local" else {
            return false
        }
        guard
            let item = try? ImageFavorite(
                comic: session.comic,
                chapterId: chapter.id,
                chapterTitle: chapter.title,
                pageIndex: pageIndex,
                addedAt: Date()
            )
        else {
            return false
        }
        return (try? await imageFavoritesRepository.contains(item)) ?? false
    }

    @discardableResult
    public func toggleImageFavorite(pageIndex: Int? = nil) async throws -> Bool {
        guard let imageFavoritesRepository else {
            throw LibraryValidationError("未配置图片收藏仓库")
        }
        let targetIndex = pageIndex ?? self.pageIndex
        let item = try ImageFavorite(
            comic: session.comic,
            chapterId: chapter.id,
            chapterTitle: chapter.title,
            pageIndex: targetIndex,
            addedAt: Date()
        )
        if try await imageFavoritesRepository.contains(item) {
            try await imageFavoritesRepository.remove(item)
            return false
        }
        let data = try await pageData(at: targetIndex)
        try await imageFavoritesRepository.add(item, data: data)
        return true
    }

    public func flushProgress() async {
        for writer in previousProgressWriters {
            await writer.flush()
        }
        previousProgressWriters.removeAll()
        await activeProgressWriter.flush()
    }

    private func loadChapter(_ target: ChapterInfo, initialPosition: ReadingPosition) async throws {
        let content = try await comicRepository.chapter(comic: session.comic, chapterId: target.id)
        chapter = target
        chapterContent = content
        pageCount = content.pageCount
        pageCache.removeAll()
        pageCacheOrder.removeAll()
        preloadProgress = nil

        let maxIndex = max(0, content.pageCount - 1)
        pageIndex = min(max(initialPosition.pageIndex, 0), maxIndex)
        pageOffset = initialPosition.pageOffset.isFinite
            ? min(max(initialPosition.pageOffset, 0), 1)
            : 0

        if let historyRepository = session.historyRepository {
            let positionInfo = (try? await session.directory.chapterPosition(id: target.id))
                ?? ChapterPosition(number: 1, hasMultipleChapters: false)
            let comic = session.comic
            let chapterCount = content.pageCount
            previousProgressWriters.append(activeProgressWriter)
            activeProgressWriter = ReadingProgressWriter { position in
                let entry = HistoryEntry(
                    identity: comic.identity,
                    chapterId: target.id,
                    chapterNumber: positionInfo.number,
                    hasMultipleChapters: positionInfo.hasMultipleChapters,
                    title: target.title,
                    comicTitle: comic.title,
                    coverUrl: comic.coverUrl,
                    snapshot: comic,
                    pageCount: chapterCount,
                    position: position,
                    lastReadAt: Date()
                )
                try await historyRepository.save(entry)
            }
        }

        if let followingRepository {
            try? await followingRepository.opened(identity: session.comic.identity, chapterId: target.id)
        }

        await updateAdjacentMetadata(for: target.id)
    }

    private func updateAdjacentMetadata(for chapterId: String) async {
        guard canSwitchAdjacent else {
            hasPreviousChapter = false
            hasNextChapter = false
            hasPreviousChapterState = false
            hasNextChapterState = false
            previousChapterTitle = nil
            nextChapterTitle = nil
            return
        }
        hasPreviousChapterState = nil
        hasNextChapterState = nil
        let items = await session.directory.items
        if let prevId = try? await session.directory.adjacent(id: chapterId, direction: -1) {
            hasPreviousChapter = true
            hasPreviousChapterState = true
            previousChapterTitle = items.first { $0.id == prevId }?.title
        } else {
            hasPreviousChapter = false
            hasPreviousChapterState = false
            previousChapterTitle = nil
        }
        if let nextId = try? await session.directory.adjacent(id: chapterId, direction: 1) {
            hasNextChapter = true
            hasNextChapterState = true
            nextChapterTitle = items.first { $0.id == nextId }?.title
        } else {
            hasNextChapter = false
            hasNextChapterState = false
            nextChapterTitle = nil
        }
    }
}
