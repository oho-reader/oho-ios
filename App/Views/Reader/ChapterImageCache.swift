import Foundation
import OhoCore
import UIKit

/// Page-local observable slot so loading one page never invalidates sibling views or the chapter root.
@MainActor
public final class PageSlot: ObservableObject {
    @Published public fileprivate(set) var image: UIImage?
    @Published public fileprivate(set) var error: String?
    fileprivate var isQueuedOrLoading = false
    fileprivate var activeTask: Task<Void, Never>?
    fileprivate var continuations: [CheckedContinuation<Void, Never>] = []

    fileprivate func resolveWaiters() {
        let waiters = continuations
        continuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

/// 1:1 port of Flutter's `ChapterImageCache`.
/// Owns decoded `UIImage` bitmaps off-main-thread with 2-way parallel loading,
/// priority queue pruning, 4-entry raw-bytes LRU, and sliding-window memory eviction.
@MainActor
public final class ChapterImageCache: ObservableObject {
    public static let parallelLoads = 2
    public static let maxRawBytesEntries = 4

    public let chapter: any ChapterContent
    public let slots: [PageSlot]
    private let log: AppLog?
    private let sourceId: String?
    private let comicId: String?
    private let chapterId: String?

    @Published public private(set) var completed: Int = 0

    private var ahead: Int
    private var queue: [Int] = []
    private var rawBytes: [Int: Data] = [:]
    private var rawBytesOrder: [Int] = []
    private var activeLoads = 0
    private var focusIndex = 0
    private var preparingAll = false
    private var isDisposed = false
    private var drainScheduled = false

    public var pageCount: Int { slots.count }

    public init(
        chapter: any ChapterContent,
        ahead: Int = 3,
        log: AppLog? = nil,
        sourceId: String? = nil,
        comicId: String? = nil,
        chapterId: String? = nil
    ) {
        self.chapter = chapter
        self.ahead = max(0, ahead)
        self.log = log
        self.sourceId = sourceId
        self.comicId = comicId
        self.chapterId = chapterId
        self.slots = (0..<max(0, chapter.pageCount)).map { _ in PageSlot() }
    }

    public subscript(index: Int) -> PageSlot {
        slots[index]
    }

    public func readRawPage(_ index: Int) async throws -> Data {
        if let cached = rawBytes[index] {
            rememberRawBytes(index, data: cached)
            return cached
        }
        let chapterRef = chapter
        let data = try await Task.detached(priority: .userInitiated) {
            try await chapterRef.readPage(index)
        }.value
        rememberRawBytes(index, data: data)
        return data
    }

    private func rememberRawBytes(_ index: Int, data: Data) {
        guard !isDisposed else { return }
        rawBytes[index] = data
        rawBytesOrder.removeAll { $0 == index }
        rawBytesOrder.append(index)
        while rawBytesOrder.count > Self.maxRawBytesEntries {
            let evicted = rawBytesOrder.removeFirst()
            rawBytes.removeValue(forKey: evicted)
        }
    }

    public func setAhead(_ count: Int, from index: Int) {
        ahead = max(0, count)
        focus(index)
    }

    /// Loads the visible page with priority, then queues `ahead` following pages in logical order.
    public func focus(_ index: Int) {
        guard !isDisposed, pageCount > 0 else { return }
        focusIndex = min(max(index, 0), pageCount - 1)
        if !preparingAll {
            pruneStaleQueue(center: focusIndex)
            evictDistantPages(center: focusIndex)
        }
        load(focusIndex)
        if ahead > 0 {
            let end = min(pageCount - 1, focusIndex + ahead)
            if focusIndex + 1 <= end {
                for next in (focusIndex + 1)...end {
                    enqueue(next, priority: false)
                }
            }
        }
    }

    public func load(_ index: Int) {
        enqueue(index, priority: true)
    }

    public func retry(_ index: Int) {
        guard !isDisposed, index >= 0, index < pageCount else { return }
        let slot = slots[index]
        guard slot.error != nil else {
            load(index)
            return
        }
        completed = max(0, completed - 1)
        slot.error = nil
        slot.isQueuedOrLoading = false
        load(index)
    }

    /// Prepares every page in the chapter when `preloadAll` is enabled.
    public func prepare() async {
        guard !isDisposed, pageCount > 0 else { return }
        preparingAll = true
        for index in 0..<pageCount {
            enqueue(index, priority: false)
        }
        for index in 0..<pageCount {
            await requestAndWait(index, priority: false)
        }
    }

    public func dispose() {
        guard !isDisposed else { return }
        isDisposed = true
        queue.removeAll()
        rawBytes.removeAll()
        rawBytesOrder.removeAll()
        for slot in slots {
            slot.activeTask?.cancel()
            slot.activeTask = nil
            slot.isQueuedOrLoading = false
            slot.image = nil
            slot.resolveWaiters()
        }
    }

    // MARK: - Queue & Eviction

    private func requestAndWait(_ index: Int, priority: Bool) async {
        guard !isDisposed, index >= 0, index < pageCount else { return }
        let slot = slots[index]
        if slot.image != nil || slot.error != nil {
            return
        }
        await withCheckedContinuation { continuation in
            slot.continuations.append(continuation)
            enqueue(index, priority: priority)
        }
    }

    private func enqueue(_ index: Int, priority: Bool) {
        guard !isDisposed, index >= 0, index < pageCount else { return }
        let slot = slots[index]
        if slot.image != nil || slot.error != nil {
            slot.resolveWaiters()
            return
        }
        if slot.isQueuedOrLoading {
            if priority, let existingPos = queue.firstIndex(of: index) {
                queue.remove(at: existingPos)
                queue.insert(index, at: 0)
            }
            return
        }
        slot.isQueuedOrLoading = true
        if priority {
            queue.insert(index, at: 0)
        } else {
            queue.append(index)
        }
        scheduleDrain()
    }

    private func scheduleDrain() {
        guard !drainScheduled, !isDisposed else { return }
        drainScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.drainScheduled = false
            self.drain()
        }
    }

    private func drain() {
        while !isDisposed && activeLoads < Self.parallelLoads && !queue.isEmpty {
            let index = queue.removeFirst()
            let slot = slots[index]
            if slot.image != nil || slot.error != nil {
                slot.isQueuedOrLoading = false
                slot.resolveWaiters()
                continue
            }
            activeLoads += 1
            startLoad(index)
        }
    }

    private func startLoad(_ index: Int) {
        let slot = slots[index]
        let chapterRef = chapter
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let result: Result<(Data, UIImage), Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let bytes = try await chapterRef.readPage(index)
                    try Task.checkCancellation()
                    guard let decoded = UIImage(data: bytes) else {
                        throw LibraryValidationError("无法解码图片数据")
                    }
                    // Pre-decompress bitmap off the main thread so scrolling stays 60/120fps.
                    let prepared = await decoded.byPreparingForDisplay() ?? decoded
                    try Task.checkCancellation()
                    return .success((bytes, prepared))
                } catch {
                    return .failure(error)
                }
            }.value

            self.activeLoads = max(0, self.activeLoads - 1)
            slot.activeTask = nil

            guard !self.isDisposed else {
                slot.isQueuedOrLoading = false
                slot.resolveWaiters()
                return
            }

            switch result {
            case .success(let (bytes, image)):
                self.rememberRawBytes(index, data: bytes)
                slot.image = image
                slot.error = nil
                self.completed += 1
            case .failure(let error):
                if !(error is CancellationError) {
                    slot.error = "\(error)"
                    self.completed += 1
                    if let log = self.log {
                        let sourceId = self.sourceId
                        let fields: [String: String] = [
                            "chapter": self.chapter.title,
                            "page": "\(index + 1)",
                            "comicId": self.comicId ?? "",
                            "chapterId": self.chapterId ?? "",
                        ].filter { !$0.value.isEmpty }
                        let errText = "\(error)"
                        Task {
                            await log.error(
                                tag: "reading",
                                message: "Load page \(index + 1) failed",
                                sourceId: sourceId,
                                fields: fields,
                                error: errText
                            )
                        }
                    }
                }
            }

            slot.isQueuedOrLoading = false
            slot.resolveWaiters()

            if !self.preparingAll {
                self.evictDistantPages(center: self.focusIndex)
            }
            self.scheduleDrain()
        }
        slot.activeTask = task
    }

    private func pruneStaleQueue(center: Int) {
        guard !queue.isEmpty else { return }
        let minKeep = max(0, center - 2)
        let maxKeep = min(pageCount - 1, center + max(ahead, 2))
        var kept: [Int] = []
        kept.reserveCapacity(queue.count)
        for queued in queue {
            if queued >= minKeep && queued <= maxKeep {
                kept.append(queued)
            } else {
                let slot = slots[queued]
                if slot.image == nil && slot.error == nil {
                    slot.isQueuedOrLoading = false
                    slot.resolveWaiters()
                }
            }
        }
        queue = kept
    }

    private func evictDistantPages(center: Int) {
        let behind = 8
        let forward = max(ahead + 8, 12)
        let maxRetained = behind + forward + 4
        var retained = 0
        for slot in slots where slot.image != nil {
            retained += 1
        }
        guard retained > maxRetained else { return }

        let minKeep = max(0, center - behind)
        let maxKeep = min(pageCount - 1, center + forward)
        for i in 0..<slots.count where retained > maxRetained {
            if i >= minKeep && i <= maxKeep { continue }
            let slot = slots[i]
            guard slot.image != nil else { continue }
            slot.image = nil
            slot.isQueuedOrLoading = false
            retained -= 1
        }
    }
}
