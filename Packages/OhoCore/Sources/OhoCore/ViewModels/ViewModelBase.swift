import Foundation

/// Actor-owned multicast stream helper for pushing `State` snapshots to UI observers.
public struct StateBroadcaster<State: Sendable> {
    private var continuations: [UUID: AsyncStream<State>.Continuation] = [:]

    public init() {}

    public mutating func stream(initial: State) -> AsyncStream<State> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.yield(initial)
            continuations[id] = continuation
        }
    }

    public mutating func publish(_ state: State) {
        var terminated: [UUID] = []
        for (id, continuation) in continuations {
            if case .terminated = continuation.yield(state) {
                terminated.append(id)
            }
        }
        for id in terminated {
            continuations.removeValue(forKey: id)
        }
    }
}

/// Reusable pagination state supporting page-number, cursor, and seek lists.
public struct PaginationCursorState: Sendable, Equatable {
    public var page: Int
    public var nextCursor: String?
    public var prevCursor: String?
    public var totalPages: Int?
    public var hasMore: Bool
    public var isLoading: Bool
    public var isLoadingMore: Bool
    public var error: String?
    public var pagination: String
    public var position: String?
    public var seek: ComicSeekCapabilities?

    public init(
        page: Int = 1,
        nextCursor: String? = nil,
        prevCursor: String? = nil,
        totalPages: Int? = nil,
        hasMore: Bool = false,
        isLoading: Bool = false,
        isLoadingMore: Bool = false,
        error: String? = nil,
        pagination: String = "page",
        position: String? = nil,
        seek: ComicSeekCapabilities? = nil
    ) {
        self.page = page
        self.nextCursor = nextCursor
        self.prevCursor = prevCursor
        self.totalPages = totalPages
        self.hasMore = hasMore
        self.isLoading = isLoading
        self.isLoadingMore = isLoadingMore
        self.error = error
        self.pagination = pagination
        self.position = position
        self.seek = seek
    }

    public mutating func reset() {
        page = 1
        nextCursor = nil
        prevCursor = nil
        totalPages = nil
        hasMore = false
        isLoading = false
        isLoadingMore = false
        error = nil
        position = nil
        seek = nil
    }

    public mutating func beginLoad(reset: Bool = true) {
        error = nil
        if reset {
            isLoading = true
            isLoadingMore = false
        } else {
            isLoadingMore = true
        }
    }

    public mutating func finishLoad(
        page: Int,
        nextCursor: String? = nil,
        prevCursor: String? = nil,
        totalPages: Int? = nil,
        hasMore: Bool? = nil,
        pagination: String? = nil,
        position: String? = nil,
        seek: ComicSeekCapabilities? = nil
    ) {
        self.page = page
        self.nextCursor = nextCursor
        self.prevCursor = prevCursor
        self.totalPages = totalPages
        if let pagination {
            self.pagination = pagination
        }
        self.position = position
        self.seek = seek
        if let hasMore {
            self.hasMore = hasMore
        } else if let totalPages {
            self.hasMore = page < totalPages
        } else {
            self.hasMore = nextCursor != nil
        }
        self.isLoading = false
        self.isLoadingMore = false
        self.error = nil
    }

    public mutating func fail(_ message: String) {
        isLoading = false
        isLoadingMore = false
        error = message
    }
}

/// Reusable multi-selection state for library and management screens.
public struct SelectionState<ID: Hashable & Sendable>: Sendable, Equatable {
    public var isActive: Bool
    public var selected: Set<ID>

    public init(isActive: Bool = false, selected: Set<ID> = []) {
        self.isActive = isActive
        self.selected = selected
    }

    public var count: Int {
        selected.count
    }

    public var isEmpty: Bool {
        selected.isEmpty
    }

    public func contains(_ id: ID) -> Bool {
        selected.contains(id)
    }

    public mutating func toggle(_ id: ID) {
        isActive = true
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    public mutating func selectAll(_ ids: some Sequence<ID>) {
        isActive = true
        selected.formUnion(ids)
    }

    public mutating func clear() {
        selected.removeAll()
        isActive = false
    }

    public mutating func invert(among ids: some Sequence<ID>) {
        isActive = true
        for id in ids {
            if selected.contains(id) {
                selected.remove(id)
            } else {
                selected.insert(id)
            }
        }
    }
}
