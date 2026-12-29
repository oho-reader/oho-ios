import Foundation

// MARK: - ComicDetailViewModel

/// Presentation state and actions for the comic detail screen.
public actor ComicDetailViewModel {
    public static let collapsedChapterLimit = 10

    public struct State: Sendable, Equatable {
        public var details: ComicDetails?
        public var summary: ComicSummary
        public var hasDirectory: Bool
        public var allChapters: [ChapterInfo]
        public var chapterGroups: [ChapterGroupInfo]
        public var selectedGroupId: String?
        public var isChaptersAscending: Bool
        public var isChaptersExpanded: Bool
        public var isLiked: Bool
        public var likesCount: Int?
        public var isReadLater: Bool
        public var isFollowing: Bool
        public var isFavorited: Bool
        public var historyEntry: HistoryEntry?
        public var thumbnails: [ComicThumbnailTarget]
        public var hasMoreThumbnails: Bool
        public var isLoadingThumbnails: Bool
        public var recommendations: [ComicSummary]
        public var canLike: Bool
        public var canComment: Bool
        public var canThumbnails: Bool
        public var canRecommendations: Bool
        public var areActionsReady: Bool
        public var sourceName: String
        public var sourceDisplay: SourceDisplay?
        public var isLoading: Bool
        public var hasLoaded: Bool
        public var error: String?

        public init(
            identity: ComicIdentity,
            initialSummary: ComicSummary? = nil
        ) {
            self.details = nil
            self.summary = initialSummary ?? ComicSummary(sourceId: identity.source, id: identity.id, title: "")
            self.hasDirectory = false
            self.allChapters = []
            self.chapterGroups = []
            self.selectedGroupId = nil
            self.isChaptersAscending = true
            self.isChaptersExpanded = false
            self.isLiked = false
            self.likesCount = nil
            self.isReadLater = false
            self.isFollowing = false
            self.isFavorited = false
            self.historyEntry = nil
            self.thumbnails = []
            self.hasMoreThumbnails = true
            self.isLoadingThumbnails = false
            self.recommendations = []
            self.canLike = false
            self.canComment = false
            self.canThumbnails = false
            self.canRecommendations = false
            self.areActionsReady = false
            self.sourceName = ""
            self.sourceDisplay = nil
            self.isLoading = false
            self.hasLoaded = false
            self.error = nil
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
            groupFilteredChapters.count > ComicDetailViewModel.collapsedChapterLimit
        }

        public var visibleChapters: [ChapterInfo] {
            let sorted = groupFilteredChapters
            if isChaptersExpanded || sorted.count <= ComicDetailViewModel.collapsedChapterLimit {
                return sorted
            }
            return Array(sorted.prefix(ComicDetailViewModel.collapsedChapterLimit))
        }
    }

    public let identity: ComicIdentity
    public let initialSummary: ComicSummary?
    public let comicRepository: ComicRepository
    public let historyRepository: HistoryRepository?
    public let favoritesRepository: FavoritesRepository?
    public let readLaterRepository: ReadLaterRepository?
    public let followingRepository: FollowingRepository?
    public let downloadRepository: DownloadRepository?

    public private(set) var state: State
    public private(set) var directory: ChapterDirectory?
    private var thumbnailsCursor: String?
    private var seenThumbnailCursors: Set<String> = []
    private var broadcaster = StateBroadcaster<State>()

    public init(
        identity: ComicIdentity,
        initialSummary: ComicSummary? = nil,
        comicRepository: ComicRepository,
        historyRepository: HistoryRepository? = nil,
        favoritesRepository: FavoritesRepository? = nil,
        readLaterRepository: ReadLaterRepository? = nil,
        followingRepository: FollowingRepository? = nil,
        downloadRepository: DownloadRepository? = nil
    ) {
        self.identity = identity
        self.initialSummary = initialSummary
        self.comicRepository = comicRepository
        self.historyRepository = historyRepository
        self.favoritesRepository = favoritesRepository
        self.readLaterRepository = readLaterRepository
        self.followingRepository = followingRepository
        self.downloadRepository = downloadRepository
        self.state = State(identity: identity, initialSummary: initialSummary)
    }

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func load(forceRefresh: Bool = true) async {
        updateState {
            $0.isLoading = true
            $0.error = nil
        }
        await prepareActionBarState()
        do {
            let loaded = try await comicRepository.details(identity: identity, forceRefresh: forceRefresh)
            try await applyDetails(loaded)
            await refreshMembershipFlags()
            await refreshHistory()
            updateState {
                $0.isLoading = false
                $0.hasLoaded = true
            }
        } catch {
            updateState {
                $0.error = "\(error)"
                $0.isLoading = false
            }
        }
    }

    public func refreshInformation() async {
        updateState {
            $0.isLoading = true
            $0.error = nil
        }
        await prepareActionBarState()
        do {
            let loaded = try await comicRepository.refreshInformation(identity: identity)
            try await applyDetails(loaded)
            await refreshMembershipFlags()
            await refreshHistory()
            updateState {
                $0.isLoading = false
                $0.hasLoaded = true
            }
        } catch {
            updateState {
                $0.error = "\(error)"
                $0.isLoading = false
            }
        }
    }

    public func refreshMembership() async {
        await refreshMembershipFlags()
    }

    public func refreshHistory() async {
        guard let historyRepository else { return }
        let entry = try? await historyRepository.find(identity: identity)
        updateState { $0.historyEntry = entry }
    }

    public func resolveListTarget(title: String, target: [String: JSONValue]) async throws -> CategoryEntry {
        guard identity.source != "local" else {
            throw LibraryValidationError("本地漫画不支持源列表跳转")
        }
        guard let sourceRepository = comicRepository.sourceRepository else {
            throw LibraryValidationError("未配置漫画源仓库")
        }
        let installed = (try? await sourceRepository.listInstalled()) ?? []
        let manifest = installed.first(where: { $0.manifest.id == identity.source })?.manifest
        let instance = try await sourceRepository.load(sourceId: identity.source)
        let descriptor = instance.descriptor
        let fallbackName = state.sourceName.isEmpty ? identity.source : state.sourceName
        let source = CategorySource(
            id: identity.source,
            name: manifest?.name ?? fallbackName,
            revision: manifest?.version ?? "",
            filters: descriptor.listFilters,
            pagination: descriptor.paginationMode(for: "getList")
        )
        return CategoryEntry(source: source, title: title, target: target)
    }

    public func prepareReadingSession(
        chapterId: String? = nil,
        fromStart: Bool = false
    ) async throws -> PreparedReadingSession {
        guard let historyRepository else {
            throw LibraryValidationError("未配置阅读历史仓库")
        }
        let requestedId: String?
        if fromStart {
            requestedId = try? await directory?.first()
        } else {
            requestedId = chapterId
        }
        return try await ReadingSession.prepare(
            comic: state.summary,
            details: state.details,
            requestedChapterId: requestedId,
            policy: .firstAvailableChapter,
            comicRepository: comicRepository,
            historyRepository: historyRepository
        )
    }

    /// Resolves source capabilities, local membership flags, and reading history in one batch
    /// so all action buttons appear together in their final positions without layout shift.
    private func prepareActionBarState() async {
        let sourceName: String
        let sourceDisplay: SourceDisplay?
        let canLike: Bool
        let canComment: Bool
        let canThumbnails: Bool
        let canRecommendations: Bool

        if identity.source == "local" {
            sourceName = "本地漫画"
            sourceDisplay = nil
            canLike = false
            canComment = false
            canThumbnails = false
            canRecommendations = false
        } else if let sourceRepository = comicRepository.sourceRepository,
            let instance = try? await sourceRepository.load(sourceId: identity.source)
        {
            sourceName = instance.manifest.name
            sourceDisplay = instance.descriptor.display
            canLike = await instance.supports(.setLike)
            canComment = await instance.supports(.getComments)
            canThumbnails = await instance.supports(.getThumbnails)
            canRecommendations = await instance.supports(.getRecommendations)
        } else {
            sourceName = identity.source
            sourceDisplay = nil
            canLike = false
            canComment = false
            canThumbnails = false
            canRecommendations = false
        }

        var nextFavorited = state.isFavorited
        var nextReadLater = state.isReadLater
        var nextFollowing = state.isFollowing
        if let favoritesRepository, let snapshot = try? await favoritesRepository.load() {
            nextFavorited = snapshot.contains(identity)
        }
        if let readLaterRepository, let entries = try? await readLaterRepository.list() {
            nextReadLater = entries.contains { $0.identity == identity }
        }
        if let followingRepository, let entries = try? await followingRepository.list() {
            nextFollowing = entries.contains { $0.comic.identity == identity }
        }
        let nextHistory: HistoryEntry?
        if let historyRepository {
            nextHistory = try? await historyRepository.find(identity: identity)
        } else {
            nextHistory = state.historyEntry
        }

        let favorited = nextFavorited
        let readLater = nextReadLater
        let following = nextFollowing
        updateState {
            $0.sourceName = sourceName
            $0.sourceDisplay = sourceDisplay
            $0.canLike = canLike
            $0.canComment = canComment
            $0.canThumbnails = canThumbnails
            $0.canRecommendations = canRecommendations
            $0.isFavorited = favorited
            $0.isReadLater = readLater
            $0.isFollowing = following
            $0.historyEntry = nextHistory
            $0.areActionsReady = true
        }
    }

    public func selectGroup(_ groupId: String?) {
        updateState { $0.selectedGroupId = groupId }
    }

    public func toggleChapterOrder() {
        updateState { $0.isChaptersAscending.toggle() }
    }

    public func setChaptersExpanded(_ expanded: Bool) {
        updateState { $0.isChaptersExpanded = expanded }
    }

    public func toggleChaptersExpanded() {
        updateState { $0.isChaptersExpanded.toggle() }
    }

    @discardableResult
    public func toggleLike() async throws -> ComicLike {
        if state.isLiked && !(state.details?.canUnlike ?? true) {
            return ComicLike(isLiked: state.isLiked, likesCount: state.likesCount)
        }
        let target = !state.isLiked
        let like = try await comicRepository.setLike(identity: identity, isLiked: target)
        updateState {
            $0.isLiked = like.isLiked
            $0.likesCount = like.likesCount
            if let current = $0.details {
                $0.details = current.withLike(like)
            }
        }
        return like
    }

    public func loadMoreThumbnails() async {
        guard !state.isLoadingThumbnails, state.hasMoreThumbnails else { return }
        updateState { $0.isLoadingThumbnails = true }
        do {
            let page = try await comicRepository.thumbnails(identity: identity, cursor: thumbnailsCursor)
            let existingIds = Set(state.thumbnails.map(\.id))
            let unique = page.items.filter { !existingIds.contains($0.id) }
            let nextCursor = page.nextCursor
            if let nextCursor, nextCursor == thumbnailsCursor || seenThumbnailCursors.contains(nextCursor) {
                throw SourceException(code: "invalidData", message: "缩略图 cursor 循环")
            }
            if let nextCursor {
                seenThumbnailCursors.insert(nextCursor)
            }
            thumbnailsCursor = nextCursor
            updateState {
                $0.thumbnails.append(contentsOf: unique)
                $0.hasMoreThumbnails = nextCursor != nil
                $0.isLoadingThumbnails = false
            }
        } catch {
            updateState {
                $0.error = "\(error)"
                $0.isLoadingThumbnails = false
            }
        }
    }

    public func loadRecommendations() async {
        do {
            let loaded = try await comicRepository.recommendations(identity: identity)
            updateState { $0.recommendations = loaded }
        } catch {
            updateState { $0.error = "\(error)" }
        }
    }

    @discardableResult
    public func toggleReadLater() async throws -> Bool {
        guard let readLaterRepository else {
            throw LibraryValidationError("未配置稍后再看仓库")
        }
        if state.isReadLater {
            try await readLaterRepository.delete(identities: [identity])
            updateState { $0.isReadLater = false }
        } else {
            let currentSummary = state.summary
            let entry = ReadLaterEntry(
                identity: identity,
                title: currentSummary.title,
                coverUrl: currentSummary.coverUrl,
                snapshot: currentSummary,
                addedAt: Date()
            )
            try await readLaterRepository.add(entry)
            updateState { $0.isReadLater = true }
        }
        return state.isReadLater
    }

    @discardableResult
    public func toggleFollowing() async throws -> Bool {
        guard let followingRepository else {
            throw LibraryValidationError("未配置追更仓库")
        }
        if state.isFollowing {
            try await followingRepository.delete(identities: [identity])
            updateState { $0.isFollowing = false }
        } else {
            try await followingRepository.add(summary: state.summary, chapters: state.allChapters)
            updateState { $0.isFollowing = true }
        }
        return state.isFollowing
    }

    @discardableResult
    public func enqueueChapterDownload(_ chapter: ChapterInfo) async throws -> DownloadEnqueueResult {
        guard let downloadRepository else {
            throw LibraryValidationError("未配置下载仓库")
        }
        return try await downloadRepository.enqueue(comic: state.summary, chapter: chapter)
    }

    @discardableResult
    public func enqueueGalleryDownload() async throws -> DownloadEnqueueResult {
        guard let downloadRepository else {
            throw LibraryValidationError("未配置下载仓库")
        }
        let galleryChapter = ChapterInfo(id: galleryChapterId, title: state.summary.title, order: 1)
        return try await downloadRepository.enqueue(comic: state.summary, chapter: galleryChapter)
    }

    private func applyDetails(_ loaded: ComicDetails) async throws {
        let dir = try await comicRepository.directory(for: loaded.summary, details: loaded)
        directory = dir
        let items = await dir.items
        let groups = await dir.groups
        updateState {
            $0.details = loaded
            $0.summary = loaded.summary
            $0.hasDirectory = true
            $0.isLiked = loaded.isLiked
            $0.likesCount = loaded.likesCount
            $0.allChapters = items
            $0.chapterGroups = groups
            if let current = $0.selectedGroupId, groups.contains(where: { $0.id == current }) {
                $0.selectedGroupId = current
            } else {
                $0.selectedGroupId = groups.first?.id
            }
        }
    }

    private func refreshMembershipFlags() async {
        var nextFavorited = state.isFavorited
        var nextReadLater = state.isReadLater
        var nextFollowing = state.isFollowing
        if let favoritesRepository, let snapshot = try? await favoritesRepository.load() {
            nextFavorited = snapshot.contains(identity)
        }
        if let readLaterRepository, let entries = try? await readLaterRepository.list() {
            nextReadLater = entries.contains { $0.identity == identity }
        }
        if let followingRepository, let entries = try? await followingRepository.list() {
            nextFollowing = entries.contains { $0.comic.identity == identity }
        }
        let favorited = nextFavorited
        let readLater = nextReadLater
        let following = nextFollowing
        updateState {
            $0.isFavorited = favorited
            $0.isReadLater = readLater
            $0.isFollowing = following
        }
    }
}

// MARK: - CommentsViewModel

/// Presentation state and actions for paginated comic comments or nested comment replies.
public actor CommentsViewModel {
    public struct State: Sendable, Equatable {
        public var allComments: [ComicComment]
        public var comments: [ComicComment]
        public var filteredOutCount: Int
        public var isFilterEnabled: Bool
        public var canReadReplies: Bool
        public var keywords: [String]
        public var pagination: PaginationCursorState
        public var hasLoaded: Bool
        public var error: String?

        public init(
            allComments: [ComicComment] = [],
            comments: [ComicComment] = [],
            filteredOutCount: Int = 0,
            isFilterEnabled: Bool = true,
            canReadReplies: Bool = false,
            keywords: [String] = [],
            pagination: PaginationCursorState = PaginationCursorState(),
            hasLoaded: Bool = false,
            error: String? = nil
        ) {
            self.allComments = allComments
            self.comments = comments
            self.filteredOutCount = filteredOutCount
            self.isFilterEnabled = isFilterEnabled
            self.canReadReplies = canReadReplies
            self.keywords = keywords
            self.pagination = pagination
            self.hasLoaded = hasLoaded
            self.error = error
        }
    }

    public let identity: ComicIdentity
    public let commentId: String?
    public let comicRepository: ComicRepository
    public let filterPreferences: CommentFilterPreferences

    public private(set) var state = State()
    private var broadcaster = StateBroadcaster<State>()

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

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func refresh() async {
        let keywords = await filterPreferences.loadKeywords()
        updateState {
            $0.keywords = keywords
            $0.pagination.beginLoad(reset: true)
            $0.error = nil
        }
        do {
            let page = try await fetchPage(page: 1)
            updateState {
                $0.allComments = page.items
                $0.canReadReplies = page.canReadReplies
                Self.recomputeFiltered(in: &$0)
                $0.pagination.finishLoad(
                    page: 1,
                    totalPages: page.totalPages,
                    hasMore: 1 < page.totalPages
                )
                $0.hasLoaded = true
            }
        } catch {
            let message = "\(error)"
            updateState {
                $0.pagination.fail(message)
                $0.error = message
                $0.hasLoaded = true
            }
        }
    }

    public func loadNext() async {
        guard state.pagination.hasMore, !state.pagination.isLoading, !state.pagination.isLoadingMore else { return }
        let nextPage = state.pagination.page + 1
        updateState {
            $0.pagination.beginLoad(reset: false)
            $0.error = nil
        }
        do {
            let page = try await fetchPage(page: nextPage)
            updateState {
                var existingIds = Set($0.allComments.map(\.id))
                for item in page.items where existingIds.insert(item.id).inserted {
                    $0.allComments.append(item)
                }
                $0.canReadReplies = page.canReadReplies
                Self.recomputeFiltered(in: &$0)
                $0.pagination.finishLoad(
                    page: nextPage,
                    totalPages: page.totalPages,
                    hasMore: nextPage < page.totalPages
                )
            }
        } catch {
            let message = "\(error)"
            updateState {
                $0.pagination.fail(message)
                $0.error = message
            }
        }
    }

    public func setFilterEnabled(_ enabled: Bool) {
        updateState {
            $0.isFilterEnabled = enabled
            Self.recomputeFiltered(in: &$0)
        }
    }

    public func toggleFilterEnabled() {
        updateState {
            $0.isFilterEnabled.toggle()
            Self.recomputeFiltered(in: &$0)
        }
    }

    public func addKeyword(_ raw: String) async throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = try await filterPreferences.add(trimmed)
        await reloadKeywords()
    }

    public func removeKeyword(_ keyword: String) async throws {
        let updated = state.keywords.filter { $0 != keyword }
        try await filterPreferences.setKeywords(updated)
        await reloadKeywords()
    }

    public func reloadKeywords() async {
        let keywords = await filterPreferences.loadKeywords()
        guard keywords != state.keywords else { return }
        updateState {
            $0.keywords = keywords
            Self.recomputeFiltered(in: &$0)
        }
    }

    private func fetchPage(page: Int) async throws -> ComicCommentPage {
        if let commentId {
            return try await comicRepository.commentReplies(identity: identity, commentId: commentId, page: page)
        }
        return try await comicRepository.comments(identity: identity, page: page)
    }

    private static func recomputeFiltered(in state: inout State) {
        guard state.isFilterEnabled, !state.keywords.isEmpty else {
            state.comments = state.allComments
            state.filteredOutCount = 0
            return
        }
        let loweredKeywords = state.keywords.map { $0.lowercased() }
        let visible = state.allComments.filter { comment in
            let text = comment.content.lowercased()
            return !loweredKeywords.contains { text.contains($0) }
        }
        state.comments = visible
        state.filteredOutCount = state.allComments.count - visible.count
    }
}

// MARK: - ChapterDownloadsViewModel

/// Presentation state and actions for batch-selecting and enqueueing chapter downloads.
public actor ChapterDownloadsViewModel {
    public struct State: Sendable, Equatable {
        public var chapters: [ChapterInfo]
        public var groups: [ChapterGroupInfo]
        public var selectedGroupId: String?
        public var downloadedIds: Set<String>
        public var queuedIds: Set<String>
        public var selection: SelectionState<String>
        public var isComplete: Bool
        public var isLoading: Bool
        public var isEnqueuing: Bool
        public var error: String?

        public init(
            chapters: [ChapterInfo] = [],
            groups: [ChapterGroupInfo] = [],
            selectedGroupId: String? = nil,
            downloadedIds: Set<String> = [],
            queuedIds: Set<String> = [],
            selection: SelectionState<String> = SelectionState(),
            isComplete: Bool = false,
            isLoading: Bool = false,
            isEnqueuing: Bool = false,
            error: String? = nil
        ) {
            self.chapters = chapters
            self.groups = groups
            self.selectedGroupId = selectedGroupId ?? groups.first?.id
            self.downloadedIds = downloadedIds
            self.queuedIds = queuedIds
            self.selection = selection
            self.isComplete = isComplete
            self.isLoading = isLoading
            self.isEnqueuing = isEnqueuing
            self.error = error
        }

        public var disabledIds: Set<String> {
            downloadedIds.union(queuedIds)
        }

        public var groupChapters: [ChapterInfo] {
            if groups.count > 1, let selectedGroupId {
                return chapters.filter { $0.groupId == selectedGroupId }
            }
            return chapters
        }

        public var selectableGroupChapters: [ChapterInfo] {
            let disabled = disabledIds
            return groupChapters.filter { !disabled.contains($0.id) }
        }

        public func isDisabled(_ chapterId: String) -> Bool {
            disabledIds.contains(chapterId)
        }
    }

    public let comic: ComicSummary
    public let directory: ChapterDirectory?
    public let downloadRepository: DownloadRepository

    public private(set) var state: State
    private var broadcaster = StateBroadcaster<State>()

    public init(
        comic: ComicSummary,
        directory: ChapterDirectory,
        downloadRepository: DownloadRepository
    ) {
        self.comic = comic
        self.directory = directory
        self.downloadRepository = downloadRepository
        self.state = State()
    }

    public init(
        comic: ComicSummary,
        chapters: [ChapterInfo],
        groups: [ChapterGroupInfo] = [],
        downloadRepository: DownloadRepository
    ) {
        self.comic = comic
        self.directory = nil
        self.downloadRepository = downloadRepository
        self.state = State(
            chapters: chapters,
            groups: groups,
            selectedGroupId: groups.first?.id,
            isComplete: true
        )
    }

    public func stateStream() -> AsyncStream<State> {
        broadcaster.stream(initial: state)
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        broadcaster.publish(state)
    }

    public func load() async {
        updateState {
            $0.isLoading = true
            $0.error = nil
        }
        do {
            if let directory {
                if !(await directory.complete) {
                    try await directory.loadAll()
                }
                let loadedChapters = await directory.items
                let loadedComplete = await directory.complete
                let loadedGroups = await directory.groups
                updateState {
                    $0.chapters = loadedChapters
                    $0.isComplete = loadedComplete
                    $0.groups = loadedGroups
                    if let current = $0.selectedGroupId, loadedGroups.contains(where: { $0.id == current }) {
                        $0.selectedGroupId = current
                    } else {
                        $0.selectedGroupId = loadedGroups.first?.id
                    }
                }
            }
            await refreshDisabledStates()
            updateState { $0.isLoading = false }
        } catch {
            updateState {
                $0.error = "\(error)"
                $0.isLoading = false
            }
        }
    }

    public func loadMoreChapters() async {
        guard let directory, !state.isComplete else { return }
        updateState {
            $0.isLoading = true
            $0.error = nil
        }
        do {
            try await directory.loadNext()
            let loadedChapters = await directory.items
            let loadedComplete = await directory.complete
            let loadedGroups = await directory.groups
            updateState {
                $0.chapters = loadedChapters
                $0.isComplete = loadedComplete
                $0.groups = loadedGroups
                if $0.selectedGroupId == nil {
                    $0.selectedGroupId = loadedGroups.first?.id
                }
                $0.isLoading = false
            }
        } catch {
            updateState {
                $0.error = "\(error)"
                $0.isLoading = false
            }
        }
    }

    public func selectGroup(_ groupId: String?) {
        updateState { $0.selectedGroupId = groupId }
    }

    public func toggleSelection(_ chapterId: String) {
        updateState {
            guard !$0.disabledIds.contains(chapterId) else { return }
            $0.selection.toggle(chapterId)
        }
    }

    public func selectAllInGroup() {
        updateState { $0.selection.selectAll($0.selectableGroupChapters.map(\.id)) }
    }

    public func clearGroupSelection() {
        updateState {
            let groupIds = Set($0.selectableGroupChapters.map(\.id))
            $0.selection.selected.subtract(groupIds)
        }
    }

    public func clearSelection() {
        updateState { $0.selection.clear() }
    }

    public func invertSelection() {
        updateState { $0.selection.invert(among: $0.selectableGroupChapters.map(\.id)) }
    }

    @discardableResult
    public func enqueueSelected() async throws -> DownloadEnqueueResult {
        updateState {
            $0.isEnqueuing = true
            $0.error = nil
        }
        defer { updateState { $0.isEnqueuing = false } }

        let targetIds = state.selection.selected.subtracting(state.disabledIds)
        let targets = state.chapters.filter { targetIds.contains($0.id) }
        var added = 0
        var alreadyQueued = 0
        var alreadyDownloaded = 0

        for chapter in targets {
            let result = try await downloadRepository.enqueue(comic: comic, chapter: chapter)
            added += result.added
            alreadyQueued += result.alreadyQueued
            alreadyDownloaded += result.alreadyDownloaded
        }
        updateState { $0.selection.clear() }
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
        let downloadedIds = Set(downloaded.map(\.chapter.id))

        let tasks = await downloadRepository.tasks()
        let key = identity.key
        let queuedIds = Set(tasks.filter { $0.content.comic.identity.key == key }.map(\.content.chapter.id))
        updateState {
            $0.downloadedIds = downloadedIds
            $0.queuedIds = queuedIds
        }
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
        let content = try await comicRepository.chapter(
            comic: session.comic,
            chapterId: target.id,
            offlineOnly: session.isOffline
        )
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
