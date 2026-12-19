import Foundation

// MARK: - Platform Service Protocols

/// Manages device-local app privacy protection (e.g., app-switcher snapshot masking).
public protocol AppPrivacyService: Sendable {
    func isEnabled() async throws -> Bool
    func setEnabled(_ enabled: Bool) async throws
    func reveal() async
}

/// Manages biometric or device-passcode authentication.
public protocol BiometricAuthService: Sendable {
    func canAuthenticate() async -> Bool
    func authenticate(reason: String) async throws -> Bool
}

// MARK: - AppLockRepository

/// Owns the device-local lock preference and authenticated access to the app.
public actor AppLockRepository {
    private let authentication: any BiometricAuthService
    public let privacy: any AppPrivacyService

    public private(set) var isEnabled = false
    public private(set) var isLocked = false
    public private(set) var isBusy = false
    public private(set) var lastError: String?

    private var isBackgrounded = false

    public init(authentication: any BiometricAuthService, privacy: any AppPrivacyService) {
        self.authentication = authentication
        self.privacy = privacy
    }

    /// Loads persisted lock state from `privacy`. Read failures propagate rather than disabling an existing lock.
    public func load() async throws {
        let enabled = try await privacy.isEnabled()
        isEnabled = enabled
        isLocked = enabled
    }

    public func setEnabled(_ value: Bool) async {
        guard value != isEnabled else { return }
        let reason = value ? "验证身份以开启 Oho 应用锁" : "验证身份以关闭 Oho 应用锁"
        await performAuthentication(reason: reason) {
            try await self.privacy.setEnabled(value)
            self.isEnabled = value
            self.isLocked = value && self.isBackgrounded
        }
    }

    public func setBackgrounded(_ value: Bool) {
        isBackgrounded = value
        if value && isEnabled {
            isLocked = true
        }
    }

    public func unlock() async {
        guard isLocked, !isBackgrounded else { return }
        await performAuthentication(reason: "验证身份以解锁 Oho") {
            if !self.isBackgrounded {
                self.isLocked = false
                await self.privacy.reveal()
            }
        }
    }

    private func performAuthentication(
        reason: String,
        onSuccess: () async throws -> Void
    ) async {
        guard !isBusy else { return }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        do {
            let success = try await authentication.authenticate(reason: reason)
            if success {
                try await onSuccess()
            } else {
                lastError = "验证未完成，请重试"
            }
        } catch {
            lastError = "操作失败，请重试"
        }
    }
}

// MARK: - DiagnosticsRepository

/// Provides cached access, filtering, verbosity control, clearing, and text export over `AppLog`.
public actor DiagnosticsRepository {
    public static let cacheTTLSeconds: TimeInterval = 60

    private let appLog: AppLog
    private let nowProvider: @Sendable () -> Date
    private var cachedSnapshot: DiagnosticsHistory?
    private var cachedAt: Date?

    public init(appLog: AppLog, now: @escaping @Sendable () -> Date = { Date() }) {
        self.appLog = appLog
        self.nowProvider = now
    }

    public func snapshot(forceRefresh: Bool = false) async -> DiagnosticsHistory {
        let now = nowProvider()
        if !forceRefresh,
            let cachedSnapshot,
            let cachedAt,
            now.timeIntervalSince(cachedAt) < Self.cacheTTLSeconds
        {
            return cachedSnapshot
        }
        let fresh = await appLog.snapshot()
        cachedSnapshot = fresh
        cachedAt = now
        return fresh
    }

    public func filteredEntries(_ filter: LogFilter) async -> [LogEntry] {
        let history = await snapshot()
        return history.entries.filter { filter.matches($0) }
    }

    public func isVerbose() async -> Bool {
        await appLog.isVerbose
    }

    public func setVerbose(_ value: Bool) async {
        await appLog.setVerbose(value)
    }

    public func clear() async {
        await appLog.clear()
        cachedSnapshot = nil
        cachedAt = nil
    }

    public func exportText(filter: LogFilter? = nil, appVersion: String = "1.0.0") async -> String {
        await appLog.exportText(filter: filter, appVersion: appVersion)
    }
}
