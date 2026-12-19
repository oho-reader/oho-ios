import Foundation

/// Tracks per-call deadlines, pause/resume during `oho.webview.open`, pending invoke caps,
/// and serialized `transformImage` execution.
public actor SourceCallBudget {
    public static let defaultTimeoutSeconds: TimeInterval = 30.0
    public static let maxPendingCalls = 32
    public static let maxQueuedTransforms = 32

    public let defaultTimeoutSeconds: TimeInterval
    private var pauseDepth = 0
    private var pendingCalls = 0
    private var transformActive = false
    private var transformWaiters: [CheckedContinuation<Void, Never>] = []

    public init(defaultTimeoutSeconds: TimeInterval = SourceCallBudget.defaultTimeoutSeconds) {
        self.defaultTimeoutSeconds = max(0.001, defaultTimeoutSeconds)
    }

    public var isPaused: Bool {
        pauseDepth > 0
    }

    public var currentPauseDepth: Int {
        pauseDepth
    }

    public var pendingCount: Int {
        pendingCalls
    }

    public var isTransformActive: Bool {
        transformActive
    }

    public var queuedTransformCount: Int {
        transformWaiters.count
    }

    /// Pauses timeout enforcement (e.g. while an interactive WebView is open).
    public func pause() {
        pauseDepth += 1
    }

    /// Resumes timeout enforcement after a matching `pause()`.
    public func resume() {
        if pauseDepth > 0 {
            pauseDepth -= 1
        }
    }

    /// Runs `operation` within the call budget, enforcing `maxPendingCalls`, optional
    /// `transformImage` serialization, and pause-aware deadline tracking.
    public func run<T: Sendable>(
        isTransformImage: Bool = false,
        timeoutSeconds: TimeInterval? = nil,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard pendingCalls < Self.maxPendingCalls else {
            throw SourceException(
                code: "busy",
                message: "Too many pending source calls (max \(Self.maxPendingCalls))"
            )
        }
        pendingCalls += 1
        defer { pendingCalls -= 1 }

        if isTransformImage {
            try await acquireTransformSlot()
        }
        defer {
            if isTransformImage {
                releaseTransformSlot()
            }
        }

        let effectiveTimeout = max(0.001, timeoutSeconds ?? defaultTimeoutSeconds)
        return try await withTimeout(effectiveTimeout, operation: operation)
    }

    // MARK: - Transform Serialization

    private func acquireTransformSlot() async throws {
        if !transformActive {
            transformActive = true
            return
        }
        guard transformWaiters.count < Self.maxQueuedTransforms else {
            throw SourceException(
                code: "busy",
                message: "Too many queued transformImage calls (max \(Self.maxQueuedTransforms))"
            )
        }
        await withCheckedContinuation { continuation in
            transformWaiters.append(continuation)
        }
    }

    private func releaseTransformSlot() {
        if !transformWaiters.isEmpty {
            let next = transformWaiters.removeFirst()
            next.resume()
        } else {
            transformActive = false
        }
    }

    // MARK: - Pause-Aware Timeout

    private func withTimeout<T: Sendable>(
        _ limit: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let state = BudgetDeadlineState(budget: self, remaining: limit)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await state.waitUntilExpired()
                throw SourceException(code: "timeout", message: "Source call timed out")
            }
            guard let result = try await group.next() else {
                throw SourceException(code: "timeout", message: "Source call timed out")
            }
            group.cancelAll()
            return result
        }
    }
}

private actor BudgetDeadlineState {
    private let budget: SourceCallBudget
    private var remaining: TimeInterval
    private let pollIntervalNanoseconds: UInt64 = 50_000_000

    init(budget: SourceCallBudget, remaining: TimeInterval) {
        self.budget = budget
        self.remaining = remaining
    }

    func waitUntilExpired() async throws {
        var lastTick = Date()
        while remaining > 0 {
            let sleepNanos = min(
                pollIntervalNanoseconds,
                UInt64(max(1_000_000, remaining * 1_000_000_000))
            )
            try await Task.sleep(nanoseconds: sleepNanos)
            try Task.checkCancellation()
            let now = Date()
            let elapsed = max(0, now.timeIntervalSince(lastTick))
            lastTick = now
            if await !budget.isPaused {
                remaining -= elapsed
            }
        }
    }
}
