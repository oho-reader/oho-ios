import Foundation

public enum TagTranslationUpdateError: Error, LocalizedError, Sendable, Equatable {
    case noNetwork
    case invalidRedirect(String)
    case tooManyRedirects

    public var errorDescription: String? {
        switch self {
        case .noNetwork:
            return "当前无网络连接，请检查网络后重试"
        case .invalidRedirect(let location):
            return "服务器返回了无效的重定向地址：\(location)"
        case .tooManyRedirects:
            return "重定向次数过多，无法下载标签数据库"
        }
    }
}

public struct TagDictionaryUpdateResult: Sendable, Equatable {
    public let wasUnchanged: Bool
    public let entryCount: Int
    public let sha256: String

    public init(wasUnchanged: Bool, entryCount: Int, sha256: String) {
        self.wasUnchanged = wasUnchanged
        self.entryCount = entryCount
        self.sha256 = sha256
    }
}

/// Manages EhTagTranslation `db.text.json` v7 dictionary caching, translation lookups,
/// tag suggestions, and Wi-Fi-gated weekly update checks.
public actor TagTranslationRepository {
    public static let maxDownloadBytes = 8 * 1024 * 1024
    public static let probeThrottleSeconds: TimeInterval = 15 * 60
    public static let updateIntervalSeconds: TimeInterval = 7 * 24 * 60 * 60
    public static let defaultDictionaryURL = URL(
        string: "https://github.com/EhTagTranslation/Database/releases/latest/download/db.text.json"
    )!

    public let preferencesStore: any PreferencesStore
    public let cacheFileURL: URL
    public let httpTransport: any HTTPTransport
    public let dictionaryURL: URL
    public let log: AppLog?

    private var dictionary: TagDictionary?
    private var enabled: Bool = false
    private var restored = false

    public init(
        preferencesStore: any PreferencesStore,
        cacheFileURL: URL,
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        dictionaryURL: URL = TagTranslationRepository.defaultDictionaryURL,
        log: AppLog? = nil
    ) {
        self.preferencesStore = preferencesStore
        self.cacheFileURL = cacheFileURL
        self.httpTransport = httpTransport
        self.dictionaryURL = dictionaryURL
        self.log = log
    }

    public func restore() async {
        enabled = await preferencesStore.getBool(.tagTranslationEnabled) ?? false
        if let data = try? Data(contentsOf: cacheFileURL),
            data.count <= Self.maxDownloadBytes,
            let parsed = try? TagDictionary.parse(data: data)
        {
            dictionary = parsed
        }
        restored = true
    }

    public func isEnabled() async -> Bool {
        if !restored {
            await restore()
        }
        return enabled
    }

    public func setEnabled(_ value: Bool) async throws {
        try await preferencesStore.setBool(.tagTranslationEnabled, value)
        enabled = value
    }

    public func watchEnabled() -> AsyncStream<Bool> {
        let store = preferencesStore
        return AsyncStream { continuation in
            let task = Task {
                let stream = await store.changes(for: [.tagTranslationEnabled])
                for await _ in stream {
                    if Task.isCancelled { break }
                    let current = await store.getBool(.tagTranslationEnabled) ?? false
                    continuation.yield(current)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func label(namespace: String, name: String) -> String? {
        guard enabled, let dictionary else { return nil }
        return dictionary.translate(namespace: namespace, name: name)
    }

    public func groupLabel(_ namespace: String) -> String? {
        guard enabled, let dictionary else { return nil }
        return dictionary.translateGroup(namespace)
    }

    public func suggestions(for query: String, limit: Int = 200) -> [TagSuggestion] {
        guard enabled, let dictionary else { return [] }
        return TagSuggestionEngine(dictionary: dictionary).suggest(input: query, limit: limit)
    }

    public func snapshot() -> (enabled: Bool, dictionary: TagDictionary?) {
        (enabled, dictionary)
    }

    @discardableResult
    public func checkForUpdates(
        connectivity: NetworkConnectivity,
        now: Date = Date(),
        expectedSHA256: String? = nil
    ) async throws -> Bool {
        if !restored {
            await restore()
        }
        guard enabled, connectivity == .wifi else {
            return false
        }

        // 15-minute Wi-Fi probe throttle.
        if let lastProbeRaw = await preferencesStore.getString(.tagTranslationLastWifiProbe),
            let lastProbe = SourceConstraints.parseISODate(lastProbeRaw),
            now.timeIntervalSince(lastProbe) < Self.probeThrottleSeconds
        {
            return false
        }
        try await preferencesStore.setString(.tagTranslationLastWifiProbe, Self.formatISO(now))

        // Weekly update interval (skip only if a dictionary is already loaded).
        if dictionary != nil,
            let lastAttemptRaw = await preferencesStore.getString(.tagTranslationLastAttempt),
            let lastAttempt = SourceConstraints.parseISODate(lastAttemptRaw),
            now.timeIntervalSince(lastAttempt) < Self.updateIntervalSeconds
        {
            return false
        }

        try await preferencesStore.setString(.tagTranslationLastAttempt, Self.formatISO(now))
        do {
            try await update(from: dictionaryURL, expectedSHA256: expectedSHA256)
            return true
        } catch {
            await log?.error(
                tag: "tags",
                message: "Automatic tag translation update failed",
                error: "\(error)",
                deduplicate: false
            )
            throw error
        }
    }

    public func updateManually(
        connectivity: NetworkConnectivity,
        now: Date = Date(),
        expectedSHA256: String? = nil
    ) async throws -> TagDictionaryUpdateResult {
        do {
            if !restored {
                await restore()
            }
            guard connectivity != .none else {
                throw TagTranslationUpdateError.noNetwork
            }

            let previousHash: String? = {
                guard let existing = try? Data(contentsOf: cacheFileURL) else { return nil }
                return try? CryptoEncoding.decode(SHA256.hash(existing), encoding: .hex)
            }()

            let data = try await fetchDictionaryData(from: dictionaryURL)
            let newHash = try CryptoEncoding.decode(SHA256.hash(data), encoding: .hex)
            try await preferencesStore.setString(.tagTranslationLastAttempt, Self.formatISO(now))

            if let previousHash, previousHash == newHash, let existingDict = dictionary {
                return TagDictionaryUpdateResult(
                    wasUnchanged: true,
                    entryCount: existingDict.totalEntryCount,
                    sha256: newHash
                )
            }

            try loadDictionaryData(data, expectedSHA256: expectedSHA256)
            return TagDictionaryUpdateResult(
                wasUnchanged: false,
                entryCount: dictionary?.totalEntryCount ?? 0,
                sha256: newHash
            )
        } catch {
            await log?.error(
                tag: "tags",
                message: "Manual tag translation update failed",
                error: "\(error)",
                deduplicate: false
            )
            throw error
        }
    }

    public func update(from url: URL, expectedSHA256: String? = nil) async throws {
        let data = try await fetchDictionaryData(from: url)
        try loadDictionaryData(data, expectedSHA256: expectedSHA256)
    }

    private func fetchDictionaryData(from initialURL: URL) async throws -> Data {
        var currentURL = initialURL
        let maxRedirects = 5
        for _ in 0...maxRedirects {
            let request = HTTPRequestOptions(
                url: currentURL,
                method: "GET",
                maxResponseBytes: Self.maxDownloadBytes
            )
            let response = try await httpTransport.send(request)
            if (300...399).contains(response.statusCode),
                let location = response.headers.first(where: { $0.key.lowercased() == "location" })?.value.first
            {
                guard let nextURL = URL(string: location, relativeTo: currentURL)?.absoluteURL,
                    let scheme = nextURL.scheme?.lowercased(),
                    scheme == "https" || scheme == "http"
                else {
                    throw TagTranslationUpdateError.invalidRedirect(location)
                }
                currentURL = nextURL
                continue
            }
            guard (200...299).contains(response.statusCode) else {
                throw HTTPClientError.networkError("下载失败（HTTP \(response.statusCode)）")
            }
            guard response.body.count <= Self.maxDownloadBytes else {
                throw HTTPClientError.responseBodyTooLarge(
                    limitBytes: Self.maxDownloadBytes,
                    actualBytes: response.body.count
                )
            }
            return response.body
        }
        throw TagTranslationUpdateError.tooManyRedirects
    }

    public func loadDictionaryData(_ data: Data, expectedSHA256: String? = nil) throws {
        guard data.count <= Self.maxDownloadBytes else {
            throw HTTPClientError.responseBodyTooLarge(
                limitBytes: Self.maxDownloadBytes,
                actualBytes: data.count
            )
        }
        let parsed = try TagDictionary.parse(data: data, expectedSHA256: expectedSHA256)
        try atomicWriteFile(data, to: cacheFileURL)
        dictionary = parsed
        restored = true
    }

    private static func formatISO(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
