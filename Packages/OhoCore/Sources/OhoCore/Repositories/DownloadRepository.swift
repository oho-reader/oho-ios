import Foundation

// MARK: - Network Connectivity

public enum NetworkConnectivity: String, Sendable, Codable, Equatable, Hashable {
    case none
    case cellular
    case wifi
}

// MARK: - Loaded Chapter Loader Seam

public struct DownloadLoadedChapter: Sendable {
    public let pages: [JSONValue]
    public let fetchPage: @Sendable (_ index: Int) async throws -> Data

    public init(
        pages: [JSONValue],
        fetchPage: @escaping @Sendable (_ index: Int) async throws -> Data
    ) {
        self.pages = pages
        self.fetchPage = fetchPage
    }
}

public typealias DownloadChapterLoader =
    @Sendable (
        _ comic: ComicSummary,
        _ chapter: ChapterInfo
    ) async throws -> DownloadLoadedChapter

public typealias DownloadRetryDelay = @Sendable (_ nanoseconds: UInt64) async throws -> Void
public typealias DownloadPageValidator = @Sendable (_ data: Data) async throws -> Void

// MARK: - Offline ChapterContent

private struct DownloadedChapterContent: ChapterContent {
    let downloadId: String
    let title: String
    let pageCount: Int
    let fileStore: DownloadFileStore

    func readPage(_ index: Int) async throws -> Data {
        guard index >= 0, index < pageCount else {
            throw LibraryValidationError("Page index \(index) out of range 0..<\(pageCount)")
        }
        guard let data = await fileStore.readPage(downloadId: downloadId, pageIndex: index) else {
            throw LibraryValidationError("Downloaded page missing: \(downloadId)/\(index)")
        }
        return data
    }
}

// MARK: - DownloadRepository

/// Manages the persistent download queue, concurrency & Wi-Fi gating, offline page storage,
/// atomic publication into `DownloadsStoreProtocol`, and offline `ChapterContent` reads.
public actor DownloadRepository {
    public let store: any DownloadsStoreProtocol
    public let fileStore: DownloadFileStore
    public let coverStore: DownloadCoverStore
    public let preferences: DownloadPreferences
    public let sourceRepository: SourceRepository?
    private let chapterLoader: DownloadChapterLoader?
    private let retryDelay: DownloadRetryDelay
    private let validatePage: DownloadPageValidator?
    public let log: AppLog?

    private static let rateLimitBackoffMs: [UInt64] = [2_000, 4_000, 8_000, 16_000, 30_000]
    private static let maxTransientAttempts = 3
    private static let transientSourceErrorCodes: Set<String> = [
        "timeout",
        "networkError",
        "busy",
        "imageServerError",
    ]

    private var cachedTasks: [DownloadTask] = []
    private var cachedDownloaded: [ChapterDownloadInfo] = []
    private var connectivity: NetworkConnectivity = .wifi
    private var wifiOnly: Bool = false
    private var concurrencyLimit: Int = DownloadPreferences.defaultConcurrency
    private var activeTaskJobs: [String: (token: UUID, job: Task<Void, Never>)] = [:]
    private var initialized = false
    private var closed = false

    public init(
        store: any DownloadsStoreProtocol,
        fileStore: DownloadFileStore,
        coverStore: DownloadCoverStore,
        preferences: DownloadPreferences,
        sourceRepository: SourceRepository? = nil,
        chapterLoader: DownloadChapterLoader? = nil,
        initialConnectivity: NetworkConnectivity = .wifi,
        retryDelay: @escaping DownloadRetryDelay = { try await Task.sleep(nanoseconds: $0) },
        validatePage: DownloadPageValidator? = nil,
        log: AppLog? = nil
    ) {
        self.store = store
        self.fileStore = fileStore
        self.coverStore = coverStore
        self.preferences = preferences
        self.sourceRepository = sourceRepository
        self.chapterLoader = chapterLoader
        self.connectivity = initialConnectivity
        self.retryDelay = retryDelay
        self.validatePage = validatePage
        self.log = log
    }

    public func initialize() async throws {
        guard !initialized else { return }
        wifiOnly = await preferences.isWifiOnly()
        concurrencyLimit = await preferences.concurrency()
        cachedTasks = try await store.listTasks()
        cachedDownloaded = try await store.listDownloaded()

        // Recover any tasks stuck in `.downloading` after an abrupt termination.
        for index in cachedTasks.indices where cachedTasks[index].state == .downloading {
            cachedTasks[index].update(state: .queued, clearError: true)
            try await store.upsertTask(cachedTasks[index])
        }
        initialized = true
    }

    public func updateNetwork(_ next: NetworkConnectivity) async {
        connectivity = next
        if canStartDownloads() {
            await runNextIfPossible()
        } else {
            await pauseActiveForNetwork()
        }
    }

    public func setWifiOnly(_ value: Bool) async throws {
        try await preferences.setWifiOnly(value)
        wifiOnly = value
        if canStartDownloads() {
            await runNextIfPossible()
        } else {
            await pauseActiveForNetwork()
        }
    }

    public func setConcurrency(_ value: Int) async throws {
        let clamped = min(max(value, DownloadPreferences.minConcurrency), DownloadPreferences.maxConcurrency)
        try await preferences.setConcurrency(clamped)
        concurrencyLimit = clamped
        if canStartDownloads() {
            await runNextIfPossible()
        }
    }

    public func enqueue(
        comic: ComicSummary,
        chapter: ChapterInfo,
        pageCount: Int = 0
    ) async throws -> DownloadEnqueueResult {
        try await initialize()
        let key = chapterKey(comic: comic, chapterId: chapter.id)
        if cachedDownloaded.contains(where: { $0.key == key }) {
            return DownloadEnqueueResult(added: 0, alreadyQueued: 0, alreadyDownloaded: 1)
        }
        if cachedTasks.contains(where: { $0.content.key == key }) {
            return DownloadEnqueueResult(added: 0, alreadyQueued: 1, alreadyDownloaded: 0)
        }
        let info = ChapterDownloadInfo(
            id: randomHex32(),
            comic: comic,
            chapter: chapter,
            pageCount: max(0, pageCount)
        )
        let task = DownloadTask(content: info, state: .queued)
        try await store.upsertTask(task)
        cachedTasks.append(task)
        await runNextIfPossible()
        return DownloadEnqueueResult(added: 1, alreadyQueued: 0, alreadyDownloaded: 0)
    }

    public func pause(taskId: String) async throws {
        try await initialize()
        activeTaskJobs[taskId]?.job.cancel()
        activeTaskJobs.removeValue(forKey: taskId)
        guard let index = cachedTasks.firstIndex(where: { $0.id == taskId }) else { return }
        cachedTasks[index].update(state: .paused, clearError: true)
        try await store.upsertTask(cachedTasks[index])
        await runNextIfPossible()
    }

    public func resume(taskId: String) async throws {
        try await initialize()
        guard let index = cachedTasks.firstIndex(where: { $0.id == taskId }) else { return }
        if cachedTasks[index].state == .paused || cachedTasks[index].state == .failed {
            cachedTasks[index].update(state: .queued, clearError: true)
            try await store.upsertTask(cachedTasks[index])
            await runNextIfPossible()
        }
    }

    public func pauseAll() async throws {
        try await initialize()
        for entry in activeTaskJobs.values {
            entry.job.cancel()
        }
        activeTaskJobs.removeAll()
        for index in cachedTasks.indices {
            if cachedTasks[index].state == .queued || cachedTasks[index].state == .downloading {
                cachedTasks[index].update(state: .paused, clearError: true)
                try await store.upsertTask(cachedTasks[index])
            }
        }
    }

    public func resumeAll() async throws {
        try await initialize()
        var resumedAny = false
        for index in cachedTasks.indices {
            if cachedTasks[index].state == .paused || cachedTasks[index].state == .failed {
                cachedTasks[index].update(state: .queued, clearError: true)
                try await store.upsertTask(cachedTasks[index])
                resumedAny = true
            }
        }
        if resumedAny {
            await runNextIfPossible()
        }
    }

    public func controlComic(identity: ComicIdentity, pause shouldPause: Bool) async throws {
        try await initialize()
        let targetKey = identity.key
        for index in cachedTasks.indices where cachedTasks[index].content.comic.identity.key == targetKey {
            if shouldPause {
                let taskId = cachedTasks[index].id
                activeTaskJobs[taskId]?.job.cancel()
                activeTaskJobs.removeValue(forKey: taskId)
                if cachedTasks[index].state == .queued || cachedTasks[index].state == .downloading {
                    cachedTasks[index].update(state: .paused, clearError: true)
                    try await store.upsertTask(cachedTasks[index])
                }
            } else if cachedTasks[index].state == .paused || cachedTasks[index].state == .failed {
                cachedTasks[index].update(state: .queued, clearError: true)
                try await store.upsertTask(cachedTasks[index])
            }
        }
        await runNextIfPossible()
    }

    public func reorderComics(keys: [String]) async throws {
        try await initialize()
        var rank: [String: Int] = [:]
        for (idx, key) in keys.enumerated() {
            rank[key] = idx
        }
        let indexed = cachedTasks.enumerated().sorted { lhs, rhs in
            let leftRank = rank[lhs.element.content.comic.identity.key] ?? Int.max
            let rightRank = rank[rhs.element.content.comic.identity.key] ?? Int.max
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            return lhs.offset < rhs.offset
        }
        cachedTasks = indexed.map(\.element)
        try await store.reorderTasks(ids: cachedTasks.map(\.id))
    }

    public func reorderChapters(comicKey: String, taskIds: [String]) async throws {
        try await initialize()
        let matchingIndices = cachedTasks.indices.filter {
            cachedTasks[$0].content.comic.identity.key == comicKey
        }
        guard !matchingIndices.isEmpty else { return }
        var byId: [String: DownloadTask] = [:]
        for idx in matchingIndices {
            let task = cachedTasks[idx]
            byId[task.id] = task
        }
        var ordered: [DownloadTask] = []
        for id in taskIds {
            if let task = byId.removeValue(forKey: id) {
                ordered.append(task)
            }
        }
        for idx in matchingIndices {
            let task = cachedTasks[idx]
            if let remaining = byId.removeValue(forKey: task.id) {
                ordered.append(remaining)
            }
        }
        for (slot, task) in zip(matchingIndices, ordered) {
            cachedTasks[slot] = task
        }
        try await store.reorderTasks(ids: cachedTasks.map(\.id))
    }

    public func cancel(taskId: String) async throws {
        try await initialize()
        activeTaskJobs[taskId]?.job.cancel()
        activeTaskJobs.removeValue(forKey: taskId)
        cachedTasks.removeAll { $0.id == taskId }
        try await store.removeTask(id: taskId)
        await fileStore.deleteDownload(taskId)
        await runNextIfPossible()
    }

    public func cancelSource(sourceId: String) async throws {
        try await initialize()
        let toCancel = cachedTasks.filter { $0.content.comic.sourceId == sourceId }.map(\.id)
        for taskId in toCancel {
            try await cancel(taskId: taskId)
        }
    }

    public func deleteChapters(ids: [String]) async throws {
        try await initialize()
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)
        try await store.deleteDownloaded(ids: ids)
        cachedDownloaded.removeAll { idSet.contains($0.id) }
        for id in ids {
            await fileStore.deleteDownload(id)
        }
    }

    public func tasks() async -> [DownloadTask] {
        cachedTasks
    }

    public func downloaded() async -> [ChapterDownloadInfo] {
        cachedDownloaded
    }

    public func progress(forComic identity: ComicIdentity? = nil) async -> DownloadProgress {
        if let identity {
            let targetKey = identity.key
            return DownloadProgress(cachedTasks.filter { $0.content.comic.identity.key == targetKey })
        }
        return DownloadProgress(cachedTasks)
    }

    public func chapterContent(downloadId: String) async -> (any ChapterContent)? {
        guard let info = cachedDownloaded.first(where: { $0.id == downloadId }) else {
            return nil
        }
        return DownloadedChapterContent(
            downloadId: info.id,
            title: info.chapter.title,
            pageCount: info.pageCount,
            fileStore: fileStore
        )
    }

    public func forComic(_ identity: ComicIdentity) async -> [ChapterDownloadInfo] {
        let targetKey = identity.key
        return
            cachedDownloaded
            .filter { $0.comic.identity.key == targetKey }
            .sorted { $0.chapter.order < $1.chapter.order }
    }

    public func contains(comic: ComicIdentity, chapterId: String) async -> Bool {
        let key = chapterKey(comic: ComicSummary(sourceId: comic.source, id: comic.id, title: ""), chapterId: chapterId)
        return cachedDownloaded.contains { $0.key == key }
    }

    public func runNextIfPossible() async {
        guard !closed, canStartDownloads() else { return }
        while activeTaskJobs.count < concurrencyLimit {
            guard let nextIndex = cachedTasks.firstIndex(where: { $0.state == .queued }) else {
                break
            }
            cachedTasks[nextIndex].update(state: .downloading, clearError: true)
            let task = cachedTasks[nextIndex]
            try? await store.upsertTask(task)
            let token = UUID()
            let job: Task<Void, Never> = Task { [weak self] in
                await self?.executeDownload(task, token: token)
            }
            activeTaskJobs[task.id] = (token: token, job: job)
        }
    }

    /// Awaits all currently executing download jobs (useful for tests and graceful drain).
    public func waitForActiveTasks() async {
        while !activeTaskJobs.isEmpty {
            let current = activeTaskJobs.values.map(\.job)
            for job in current {
                await job.value
            }
        }
    }

    public func close() async {
        closed = true
        let jobs = activeTaskJobs.values.map(\.job)
        activeTaskJobs.removeAll()
        for job in jobs {
            job.cancel()
        }
        for job in jobs {
            await job.value
        }
    }

    // MARK: - Execution

    private func pauseActiveForNetwork() async {
        guard !activeTaskJobs.isEmpty else { return }
        let jobs = activeTaskJobs.values.map(\.job)
        activeTaskJobs.removeAll()
        for index in cachedTasks.indices where cachedTasks[index].state == .downloading {
            cachedTasks[index].update(state: .queued, clearError: true)
            try? await store.upsertTask(cachedTasks[index])
        }
        for job in jobs {
            job.cancel()
        }
    }

    private func canStartDownloads() -> Bool {
        switch connectivity {
        case .none:
            return false
        case .cellular:
            return !wifiOnly
        case .wifi:
            return true
        }
    }

    private func chapterKey(comic: ComicSummary, chapterId: String) -> String {
        let array: [JSONValue] = [.string(comic.sourceId), .string(comic.id), .string(chapterId)]
        return (try? JSONValue.array(array).encodeString()) ?? ""
    }

    private func loadChapter(comic: ComicSummary, chapter: ChapterInfo) async throws -> DownloadLoadedChapter {
        if let chapterLoader {
            return try await chapterLoader(comic, chapter)
        }
        guard let sourceRepository else {
            throw LibraryValidationError("No source repository or chapter loader configured")
        }
        let instance = try await sourceRepository.load(sourceId: comic.sourceId)
        let unit: ReadingUnit
        let supportsGallery = await instance.supports(.getGallery)
        let isGallery = chapter.id == galleryChapterId && supportsGallery
        if isGallery {
            unit = try await instance.getGallery(comicId: comic.id)
        } else {
            unit = try await instance.getChapter(comicId: comic.id, chapterId: chapter.id)
        }
        let pages = unit.pages
        let resolvedChapterId: String? = isGallery ? nil : chapter.id
        return DownloadLoadedChapter(pages: pages) { index in
            try await instance.fetchImagePage(
                comicId: comic.id,
                chapterId: resolvedChapterId,
                pageIndex: index,
                page: pages[index]
            )
        }
    }

    private func executeDownload(_ task: DownloadTask, token: UUID) async {
        defer {
            if activeTaskJobs[task.id]?.token == token {
                activeTaskJobs.removeValue(forKey: task.id)
            }
            if !closed && canStartDownloads() {
                Task { await self.runNextIfPossible() }
            }
        }

        do {
            let loaded = try await loadChapter(comic: task.content.comic, chapter: task.content.chapter)
            let pageCount = loaded.pages.count
            let updatedInfo = ChapterDownloadInfo(
                id: task.id,
                comic: task.content.comic,
                chapter: task.content.chapter,
                pageCount: pageCount
            )

            // Resume from already-checkpointed pages on disk instead of restarting from page 0.
            let existing = await fileStore.existingPages(downloadId: task.id, pageCount: pageCount)
            var missing: [Int] = []
            missing.reserveCapacity(pageCount)
            for index in 0..<pageCount {
                try Task.checkCancellation()
                if !existing.contains(index) {
                    missing.append(index)
                    continue
                }
                if let validatePage {
                    if let saved = await fileStore.readPage(downloadId: task.id, pageIndex: index) {
                        do {
                            try await validatePage(saved)
                        } catch {
                            missing.append(index)
                        }
                    } else {
                        missing.append(index)
                    }
                }
            }

            var completedCount = pageCount - missing.count
            updateCachedTask(id: task.id) { current in
                current.update(content: updatedInfo, state: .downloading, completed: completedCount, clearError: true)
            }
            if let current = cachedTasks.first(where: { $0.id == task.id }) {
                try await store.upsertTask(current)
            }

            for index in missing {
                try Task.checkCancellation()
                let data = try await fetchPageWithRetry(index: index, loaded: loaded)
                try Task.checkCancellation()
                try await fileStore.writePage(downloadId: task.id, pageIndex: index, data: data)
                completedCount += 1
                updateCachedTask(id: task.id) { current in
                    current.update(completed: completedCount)
                }
                if let current = cachedTasks.first(where: { $0.id == task.id }) {
                    try? await store.upsertTask(current)
                }
            }

            try Task.checkCancellation()
            let finalExisting = await fileStore.existingPages(downloadId: task.id, pageCount: pageCount)
            if finalExisting.count != pageCount {
                throw LibraryValidationError("章节图片不完整")
            }
            try await store.publishDownload(taskId: task.id, info: updatedInfo)
            cachedTasks.removeAll { $0.id == task.id }
            cachedDownloaded.removeAll { $0.id == updatedInfo.id }
            cachedDownloaded.append(updatedInfo)
        } catch is CancellationError {
            updateCachedTask(id: task.id) { current in
                if current.state == .downloading {
                    current.update(state: .paused, clearError: true)
                }
            }
        } catch {
            let message = "\(error)"
            await log?.error(
                tag: "download",
                message: "Download task failed: \(task.content.comic.title) / \(task.content.chapter.title)",
                sourceId: task.content.comic.sourceId,
                fields: [
                    "taskId": task.id,
                    "comicId": task.content.comic.id,
                    "chapterId": task.content.chapter.id,
                ],
                error: message,
                deduplicate: false
            )
            updateCachedTask(id: task.id) { current in
                current.update(state: .failed, error: message)
            }
            if let current = cachedTasks.first(where: { $0.id == task.id }) {
                try? await store.upsertTask(current)
            }
        }
    }

    private func fetchPageWithRetry(
        index: Int,
        loaded: DownloadLoadedChapter
    ) async throws -> Data {
        var transientAttempt = 1
        var rateLimitRetries = 0

        while true {
            try Task.checkCancellation()
            do {
                let data = try await loaded.fetchPage(index)
                if let validatePage {
                    try await validatePage(data)
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let rateLimited = isRateLimitedOrUnavailable(error)
                let canRetry: Bool
                let baseDelayMs: UInt64

                if rateLimited, rateLimitRetries < Self.rateLimitBackoffMs.count {
                    canRetry = true
                    baseDelayMs = Self.rateLimitBackoffMs[rateLimitRetries]
                    rateLimitRetries += 1
                } else if !rateLimited, transientAttempt < Self.maxTransientAttempts, isTransientError(error) {
                    canRetry = true
                    baseDelayMs = UInt64(1_000 * (1 << (transientAttempt - 1)))
                    transientAttempt += 1
                } else {
                    canRetry = false
                    baseDelayMs = 0
                }

                guard canRetry else {
                    throw error
                }

                let jitterMs = UInt64.random(in: 0...250)
                try await retryDelay((baseDelayMs + jitterMs) * 1_000_000)
            }
        }
    }

    private func isRateLimitedOrUnavailable(_ error: Error) -> Bool {
        if let sourceError = error as? SourceException, let status = sourceError.httpStatus {
            return status == 503 || status == 429
        }
        return false
    }

    private func isTransientError(_ error: Error) -> Bool {
        if let sourceError = error as? SourceException {
            if let status = sourceError.httpStatus, (500...599).contains(status) {
                return true
            }
            return Self.transientSourceErrorCodes.contains(sourceError.code)
        }
        if error is HTTPClientError || error is URLError {
            return true
        }
        return false
    }

    private func updateCachedTask(id: String, mutate: (inout DownloadTask) -> Void) {
        guard let index = cachedTasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&cachedTasks[index])
    }
}
