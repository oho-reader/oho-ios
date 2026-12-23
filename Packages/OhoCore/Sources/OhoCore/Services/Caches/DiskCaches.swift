import Foundation

private func sha256Hex(_ value: String) -> String {
    let digest = SHA256.hash(Data(value.utf8))
    return (try? CryptoEncoding.decode(digest, encoding: .hex)) ?? ""
}

private func atomicWrite(_ data: Data, to destination: URL) throws {
    let directory = destination.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let temp = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
    do {
        try data.write(to: temp, options: .atomic)
        if FileManager.default.fileExists(atPath: destination.path) {
            #if os(Windows)
                try FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temp, to: destination)
            #else
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
            #endif
        } else {
            try FileManager.default.moveItem(at: temp, to: destination)
        }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
}

// MARK: - ComicCache

/// v3 JSON disk/memory cache for comic details and browsing lists.
public actor ComicCache {
    public static let formatVersion = 3
    public static let listTTLSeconds: TimeInterval = 15 * 60
    public static let maxUnretainedDetails = 300
    public static let maxLists = 256

    private struct ListRecord {
        let sourceId: String
        let savedAt: Date
        let data: [String: JSONValue]
    }

    private let directory: URL?
    private let nowProvider: @Sendable () -> Date
    private var details: [String: [String: JSONValue]] = [:]
    private var detailOrder: [String] = []
    private var lists: [String: ListRecord] = [:]
    private var listOrder: [String] = []
    private var revisions: [String: String] = [:]
    private var sourceEpochs: [String: Int] = [:]
    private var comicEpochs: [String: Int] = [:]
    private var retained: Set<String> = []
    private var dirty = false
    private var loaded = false
    private var flushTask: Task<Void, Never>?

    private func markDirty() {
        dirty = true
        guard indexURL != nil, flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            await self?.runScheduledFlush()
        }
    }

    private func runScheduledFlush() {
        flushTask = nil
        try? flush()
    }

    public init(directory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.nowProvider = now
    }

    private var indexURL: URL? {
        directory?.appendingPathComponent("index.json")
    }

    public func initialize() {
        guard !loaded else { return }
        loaded = true
        guard let indexURL,
            let data = try? Data(contentsOf: indexURL),
            let parsed = try? JSONValue.parse(data: data),
            let root = parsed.objectValue,
            let version = root["version"]?.intValue,
            version == 2 || version == Self.formatVersion
        else {
            return
        }
        if let rawDetails = root["details"]?.objectValue {
            for (key, value) in rawDetails {
                if let obj = value.objectValue {
                    details[key] = obj
                    detailOrder.append(key)
                    retained.insert(key)
                }
            }
        }
        if let rawRevisions = root["revisions"]?.objectValue {
            for (key, value) in rawRevisions {
                if let rev = value.stringValue {
                    revisions[key] = rev
                }
            }
        }
    }

    public func updateRetention(_ retainedKeys: Set<String>) {
        initialize()
        if retainedKeys == retained { return }
        retained = retainedKeys
        evictUnretainedDetails()
        dirty = true
    }

    public func getDetail(for identity: ComicIdentity) -> ComicDetails? {
        initialize()
        guard let data = details[identity.key],
            let summary = try? ComicSummary.fromJSON(sourceId: identity.source, data)
        else {
            return nil
        }
        return try? ComicDetails.merge(previous: summary, data: data)
    }

    public func putDetail(sourceId: String, data: [String: JSONValue]) throws {
        initialize()
        guard let comicId = data["id"]?.stringValue else {
            throw LibraryValidationError("Missing comic id in detail cache")
        }
        let identity = ComicIdentity(sourceId, comicId)
        var merged = details[identity.key] ?? [:]
        for (k, v) in data {
            merged[k] = v
        }
        _ = try ComicSummary.fromJSON(sourceId: sourceId, merged)
        details[identity.key] = merged
        detailOrder.removeAll { $0 == identity.key }
        detailOrder.append(identity.key)
        evictUnretainedDetails()
        dirty = true
    }

    public func replaceDetail(_ detail: ComicDetails) {
        initialize()
        let key = detail.summary.identity.key
        comicEpochs[key] = (comicEpochs[key] ?? 0) + 1
        var payload = detail.summary.toJSON()
        payload["detailSubtitle"] = detail.detailSubtitle.map { .string($0) } ?? .null
        payload["description"] = detail.description.map { .string($0) } ?? .null
        payload["status"] = detail.status.map { .string($0) } ?? .null
        if let likesCount = detail.likesCount {
            payload["likesCount"] = .int(Int64(likesCount))
        }
        payload["isLiked"] = .bool(detail.isLiked)
        payload["canUnlike"] = .bool(detail.canUnlike)
        payload["chapters"] = .array(detail.chapters.map { .object($0.toJSON()) })
        details[key] = payload
        detailOrder.removeAll { $0 == key }
        detailOrder.append(key)
        evictUnretainedDetails()
        markDirty()
    }

    public func comicEpoch(for identity: ComicIdentity) -> Int {
        comicEpochs[identity.key] ?? 0
    }

    public func sourceEpoch(for sourceId: String) -> Int {
        sourceEpochs[sourceId] ?? 0
    }

    public func syncSources(_ nextRevisions: [String: String]) {
        initialize()
        var changed: Set<String> = []
        for (sourceId, oldRevision) in revisions where nextRevisions[sourceId] != oldRevision {
            changed.insert(sourceId)
        }
        revisions = nextRevisions
        guard !changed.isEmpty else { return }
        for sourceId in changed {
            sourceEpochs[sourceId] = (sourceEpochs[sourceId] ?? 0) + 1
        }
        let staleKeys = lists.compactMap { key, record in
            changed.contains(record.sourceId) ? key : nil
        }
        for key in staleKeys {
            lists.removeValue(forKey: key)
            listOrder.removeAll { $0 == key }
        }
        dirty = true
    }

    public func getList(key: String) -> [String: JSONValue]? {
        initialize()
        return lists[key]?.data
    }

    public func isListStale(key: String) -> Bool {
        initialize()
        guard let record = lists[key] else { return true }
        return nowProvider().timeIntervalSince(record.savedAt) >= Self.listTTLSeconds
    }

    public func putList(key: String, sourceId: String, data: [String: JSONValue]) {
        initialize()
        lists[key] = ListRecord(sourceId: sourceId, savedAt: nowProvider(), data: data)
        listOrder.removeAll { $0 == key }
        listOrder.append(key)
        while listOrder.count > Self.maxLists {
            let evicted = listOrder.removeFirst()
            lists.removeValue(forKey: evicted)
        }
    }

    public func invalidateLists(where predicate: @Sendable (String) -> Bool) {
        initialize()
        let keys = listOrder.filter(predicate)
        for key in keys {
            lists.removeValue(forKey: key)
        }
        listOrder.removeAll(where: predicate)
    }

    public func flush() throws {
        initialize()
        flushTask?.cancel()
        flushTask = nil
        guard dirty, let indexURL else { return }
        var retainedDetails: [String: JSONValue] = [:]
        for (key, value) in details where retained.contains(key) {
            retainedDetails[key] = .object(value)
        }
        var revisionJSON: [String: JSONValue] = [:]
        for (key, value) in revisions {
            revisionJSON[key] = .string(value)
        }
        let root = JSONValue.object([
            "version": .int(Int64(Self.formatVersion)),
            "details": .object(retainedDetails),
            "revisions": .object(revisionJSON),
        ])
        let data = try root.encodeData()
        try atomicWrite(data, to: indexURL)
        dirty = false
    }

    public func clear() {
        details.removeAll()
        detailOrder.removeAll()
        lists.removeAll()
        listOrder.removeAll()
        revisions.removeAll()
        sourceEpochs.removeAll()
        comicEpochs.removeAll()
        retained.removeAll()
        dirty = false
        flushTask?.cancel()
        flushTask = nil
        if let indexURL {
            try? FileManager.default.removeItem(at: indexURL)
        }
    }

    private func evictUnretainedDetails() {
        var unretainedCount = detailOrder.filter { !retained.contains($0) }.count
        guard unretainedCount > Self.maxUnretainedDetails else { return }
        var nextOrder: [String] = []
        nextOrder.reserveCapacity(detailOrder.count)
        for key in detailOrder {
            if !retained.contains(key) && unretainedCount > Self.maxUnretainedDetails {
                details.removeValue(forKey: key)
                unretainedCount -= 1
            } else {
                nextOrder.append(key)
            }
        }
        detailOrder = nextOrder
    }
}

// MARK: - CoverCache

/// SHA-256 keyed LRU disk cache for remote comic covers with retention-priority eviction.
public actor CoverCache {
    public static let defaultMaxBytes = 200 * 1024 * 1024

    private struct CoverEntry {
        var usedAt: Int64
        var size: Int
    }

    private let directory: URL?
    private let maxBytes: Int
    private let nowProvider: @Sendable () -> Date
    private var entries: [String: CoverEntry] = [:]
    private var memoryFallback: [String: Data] = [:]
    private var retained: Set<String> = []
    private var currentBytes = 0
    private var dirty = false
    private var loaded = false

    public init(
        directory: URL? = nil,
        maxBytes: Int = defaultMaxBytes,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.nowProvider = now
    }

    private var indexURL: URL? {
        directory?.appendingPathComponent("index.json")
    }

    private static let touchThrottleMs: Int64 = 5 * 60 * 1000
    private var flushTask: Task<Void, Never>?

    private func markDirty() {
        dirty = true
        guard indexURL != nil, flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await self?.runScheduledFlush()
        }
    }

    private func runScheduledFlush() {
        flushTask = nil
        try? flush()
    }

    private func fileURL(for key: String) -> URL? {
        directory?.appendingPathComponent(sha256Hex(key))
    }

    private func timestampMs() -> Int64 {
        Int64(nowProvider().timeIntervalSince1970 * 1000)
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let indexURL,
            let data = try? Data(contentsOf: indexURL),
            let parsed = try? JSONValue.parse(data: data),
            let root = parsed.objectValue,
            root["version"]?.intValue == 1,
            let rawEntries = root["entries"]?.objectValue
        else {
            return
        }
        for (key, value) in rawEntries {
            if let obj = value.objectValue,
                let used = obj["used"]?.int64Value,
                let size = obj["size"]?.intValue,
                size > 0
            {
                entries[key] = CoverEntry(usedAt: used, size: size)
            }
        }
        recomputeTotalBytes()
    }

    public func get(key: String) -> Data? {
        ensureLoaded()
        guard var entry = entries[key] else { return nil }
        let data: Data?
        if let fileURL = fileURL(for: key) {
            data = try? Data(contentsOf: fileURL)
        } else {
            data = memoryFallback[key]
        }
        guard let data else {
            entries.removeValue(forKey: key)
            recomputeTotalBytes()
            markDirty()
            return nil
        }
        let now = timestampMs()
        if now - entry.usedAt >= Self.touchThrottleMs {
            entry.usedAt = now
            entries[key] = entry
            markDirty()
        }
        return data
    }

    public func put(key: String, data: Data) throws {
        ensureLoaded()
        guard data.count <= maxBytes else { return }
        if let fileURL = fileURL(for: key) {
            try atomicWrite(data, to: fileURL)
        } else {
            memoryFallback[key] = data
        }
        entries[key] = CoverEntry(usedAt: timestampMs(), size: data.count)
        recomputeTotalBytes()
        evictIfNeeded()
        markDirty()
    }

    public func remove(key: String) {
        ensureLoaded()
        entries.removeValue(forKey: key)
        memoryFallback.removeValue(forKey: key)
        if let fileURL = fileURL(for: key) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        recomputeTotalBytes()
        markDirty()
    }

    public func updateRetention(_ retainedKeys: Set<String>) {
        ensureLoaded()
        retained = retainedKeys
    }

    public func totalBytes() -> Int {
        ensureLoaded()
        return currentBytes
    }

    public func clear() {
        ensureLoaded()
        flushTask?.cancel()
        flushTask = nil
        entries.removeAll()
        memoryFallback.removeAll()
        currentBytes = 0
        dirty = false
        if let directory {
            if let items = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) {
                for item in items {
                    try? FileManager.default.removeItem(at: item)
                }
            }
        }
    }

    public func flush() throws {
        ensureLoaded()
        flushTask?.cancel()
        flushTask = nil
        guard dirty, let indexURL else { return }
        var entriesJSON: [String: JSONValue] = [:]
        for (key, entry) in entries {
            entriesJSON[key] = .object([
                "used": .int(entry.usedAt),
                "size": .int(Int64(entry.size)),
            ])
        }
        let payload = JSONValue.object([
            "version": .int(1),
            "entries": .object(entriesJSON),
        ])
        try atomicWrite(try payload.encodeData(), to: indexURL)
        dirty = false
    }

    private func recomputeTotalBytes() {
        currentBytes = entries.values.reduce(0) { $0 + $1.size }
    }

    private func evictIfNeeded() {
        guard currentBytes > maxBytes else { return }
        let sorted = entries.sorted { lhs, rhs in
            let leftRetained = retained.contains(lhs.key)
            let rightRetained = retained.contains(rhs.key)
            if leftRetained != rightRetained {
                return !leftRetained
            }
            return lhs.value.usedAt < rhs.value.usedAt
        }
        for (key, entry) in sorted {
            guard currentBytes > maxBytes else { break }
            entries.removeValue(forKey: key)
            memoryFallback.removeValue(forKey: key)
            if let fileURL = fileURL(for: key) {
                try? FileManager.default.removeItem(at: fileURL)
            }
            currentBytes -= entry.size
        }
    }
}

// MARK: - DownloadFileStore & DownloadCoverStore

/// Stores downloaded chapter pages at `<root>/<downloadId>/<pageIndex>.page` using atomic temp rename.
public actor DownloadFileStore {
    private let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    private func pageURL(downloadId: String, pageIndex: Int) -> URL {
        rootDirectory
            .appendingPathComponent(downloadId, isDirectory: true)
            .appendingPathComponent("\(pageIndex).page")
    }

    public func writePage(downloadId: String, pageIndex: Int, data: Data) throws {
        try atomicWrite(data, to: pageURL(downloadId: downloadId, pageIndex: pageIndex))
    }

    public func readPage(downloadId: String, pageIndex: Int) -> Data? {
        try? Data(contentsOf: pageURL(downloadId: downloadId, pageIndex: pageIndex))
    }

    public func hasPage(downloadId: String, pageIndex: Int) -> Bool {
        FileManager.default.fileExists(atPath: pageURL(downloadId: downloadId, pageIndex: pageIndex).path)
    }

    public func existingPages(downloadId: String, pageCount: Int) -> Set<Int> {
        guard pageCount > 0 else { return [] }
        let dir = rootDirectory.appendingPathComponent(downloadId, isDirectory: true)
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        var found: Set<Int> = []
        found.reserveCapacity(min(urls.count, pageCount))
        for url in urls where url.pathExtension == "page" {
            let stem = url.deletingPathExtension().lastPathComponent
            guard let index = Int(stem), index >= 0, index < pageCount else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 0 {
                found.insert(index)
            }
        }
        return found
    }

    public func deleteDownload(_ downloadId: String) {
        let dir = rootDirectory.appendingPathComponent(downloadId, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }
}

/// Permanent SHA-256 keyed cover storage for downloaded comics.
public actor DownloadCoverStore {
    private let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    private func coverURL(for key: String) -> URL {
        rootDirectory.appendingPathComponent(sha256Hex(key))
    }

    public func writeCover(key: String, data: Data) throws {
        try atomicWrite(data, to: coverURL(for: key))
    }

    public func readCover(key: String) -> Data? {
        try? Data(contentsOf: coverURL(for: key))
    }

    public func hasCover(key: String) -> Bool {
        FileManager.default.fileExists(atPath: coverURL(for: key).path)
    }

    public func deleteCover(key: String) {
        try? FileManager.default.removeItem(at: coverURL(for: key))
    }
}

// MARK: - FavoriteImageStore

/// Stores SHA-256 named image files under `image_favorites`.
public actor FavoriteImageStore {
    private let directory: URL

    public init(baseDirectory: URL) {
        self.directory = baseDirectory.appendingPathComponent("image_favorites", isDirectory: true)
    }

    private func imageURL(for key: String) -> URL {
        directory.appendingPathComponent(sha256Hex(key))
    }

    public func save(key: String, data: Data) throws {
        try atomicWrite(data, to: imageURL(for: key))
    }

    public func load(key: String) -> Data? {
        try? Data(contentsOf: imageURL(for: key))
    }

    public func delete(key: String) {
        try? FileManager.default.removeItem(at: imageURL(for: key))
    }

    public func prune(keeping activeKeys: Set<String>) {
        let keepNames = Set(activeKeys.map { sha256Hex($0) })
        guard
            let items = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )
        else {
            return
        }
        for item in items where !keepNames.contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
    }
}

// MARK: - ImportedComicFileStore

/// Manages `local_comics/<id>/...` staging, atomic publish, page reads, and deletions.
public actor ImportedComicFileStore {
    private let rootDirectory: URL
    private let stagingDirectory: URL

    public init(baseDirectory: URL) {
        self.rootDirectory = baseDirectory.appendingPathComponent("local_comics", isDirectory: true)
        self.stagingDirectory = rootDirectory.appendingPathComponent(".staging", isDirectory: true)
    }

    public func createStagingDirectory(token: String = UUID().uuidString) throws -> URL {
        let dir = stagingDirectory.appendingPathComponent(token, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public func publishStaging(from stagingURL: URL, comicId: String) throws {
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let target = rootDirectory.appendingPathComponent(comicId, isDirectory: true)
        if FileManager.default.fileExists(atPath: target.path) {
            #if os(Windows)
                try FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: stagingURL, to: target)
            #else
                _ = try FileManager.default.replaceItemAt(target, withItemAt: stagingURL)
            #endif
        } else {
            try FileManager.default.moveItem(at: stagingURL, to: target)
        }
    }

    public func writePage(comicId: String, chapterId: String?, pageIndex: Int, data: Data) throws {
        try atomicWrite(data, to: pageURL(comicId: comicId, chapterId: chapterId, pageIndex: pageIndex))
    }

    public func readPage(comicId: String, chapterId: String?, pageIndex: Int) -> Data? {
        try? Data(contentsOf: pageURL(comicId: comicId, chapterId: chapterId, pageIndex: pageIndex))
    }

    public func deleteChapter(comicId: String, chapterId: String) {
        let dir =
            rootDirectory
            .appendingPathComponent(comicId, isDirectory: true)
            .appendingPathComponent(chapterId, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    public func deleteComic(_ comicId: String) {
        let dir = rootDirectory.appendingPathComponent(comicId, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    private func pageURL(comicId: String, chapterId: String?, pageIndex: Int) -> URL {
        var base = rootDirectory.appendingPathComponent(comicId, isDirectory: true)
        if let chapterId, !chapterId.isEmpty {
            base = base.appendingPathComponent(chapterId, isDirectory: true)
        }
        return base.appendingPathComponent("\(pageIndex).page")
    }
}
