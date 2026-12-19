import Foundation

/// LIFO registry for app-owned async cleanup closures.
public actor AppResources {
    public typealias Cleanup = @Sendable () async throws -> Void

    private var cleanups: [Cleanup] = []
    private var state: State = .open
    private var closingTask: Task<Void, Error>?

    private enum State {
        case open
        case closing
        case closed
    }

    public init() {}

    /// Registers a cleanup closure to be executed in LIFO order when `close()` runs.
    /// Rejects registrations once closing has started.
    public func own(_ cleanup: @escaping Cleanup) throws {
        guard state == .open else {
            throw LibraryValidationError("AppResources is already closing or closed")
        }
        cleanups.append(cleanup)
    }

    /// Runs all registered cleanups in reverse registration order, continuing even if earlier
    /// cleanups fail, and rethrows the first error encountered. Idempotent across concurrent calls.
    public func close() async throws {
        if state == .closed {
            return
        }
        if let existingTask = closingTask {
            try await existingTask.value
            return
        }

        state = .closing
        let pending = cleanups.reversed()
        cleanups.removeAll()

        let task = Task<Void, Error> {
            var firstError: (any Error)?
            for cleanup in pending {
                do {
                    try await cleanup()
                } catch {
                    if firstError == nil {
                        firstError = error
                    }
                }
            }
            if let firstError {
                throw firstError
            }
        }

        closingTask = task
        do {
            try await task.value
            state = .closed
            closingTask = nil
        } catch {
            state = .closed
            closingTask = nil
            throw error
        }
    }
}
