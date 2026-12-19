import Foundation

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

    private var dictionary: TagDictionary?
    private var enabled: Bool = false
    private var restored = false

    public init(
        preferencesStore: any PreferencesStore,
        cacheFileURL: URL,
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        dictionaryURL: URL = TagTranslationRepository.defaultDictionaryURL
    ) {
        self.preferencesStore = preferencesStore
        self.cacheFileURL = cacheFileURL
        self.httpTransport = httpTransport
        self.dictionaryURL = dictionaryURL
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
        try await update(from: dictionaryURL, expectedSHA256: expectedSHA256)
        return true
    }

    public func update(from url: URL, expectedSHA256: String? = nil) async throws {
        let request = HTTPRequestOptions(
            url: url,
            method: "GET",
            maxResponseBytes: Self.maxDownloadBytes
        )
        let response = try await httpTransport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw HTTPClientError.networkError("Tag dictionary HTTP \(response.statusCode)")
        }
        guard response.body.count <= Self.maxDownloadBytes else {
            throw HTTPClientError.responseBodyTooLarge(
                limitBytes: Self.maxDownloadBytes,
                actualBytes: response.body.count
            )
        }
        try loadDictionaryData(response.body, expectedSHA256: expectedSHA256)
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
