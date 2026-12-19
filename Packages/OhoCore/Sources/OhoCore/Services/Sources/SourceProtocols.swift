import Foundation

/// Persistent per-source secret storage abstraction (e.g. Keychain on iOS).
public protocol SourceSecretsStore: Sendable {
    func get(sourceId: String, key: String) async throws -> String?
    func set(sourceId: String, key: String, value: String) async throws
    func remove(sourceId: String, key: String) async throws
    func exportSource(sourceId: String) async throws -> [String: String]
    func removeSource(sourceId: String) async throws
}

/// In-memory `SourceSecretsStore` implementation for tests and previews.
public actor InMemorySourceSecretsStore: SourceSecretsStore {
    private var storage: [String: [String: String]] = [:]

    public init(initial: [String: [String: String]] = [:]) {
        self.storage = initial
    }

    public func get(sourceId: String, key: String) async throws -> String? {
        storage[sourceId]?[key]
    }

    public func set(sourceId: String, key: String, value: String) async throws {
        var bucket = storage[sourceId] ?? [:]
        bucket[key] = value
        storage[sourceId] = bucket
    }

    public func remove(sourceId: String, key: String) async throws {
        guard var bucket = storage[sourceId] else { return }
        bucket.removeValue(forKey: key)
        if bucket.isEmpty {
            storage.removeValue(forKey: sourceId)
        } else {
            storage[sourceId] = bucket
        }
    }

    public func exportSource(sourceId: String) async throws -> [String: String] {
        storage[sourceId] ?? [:]
    }

    public func removeSource(sourceId: String) async throws {
        storage.removeValue(forKey: sourceId)
    }
}

/// Persistent per-source non-secret state storage abstraction.
public protocol SourceStateStore: Sendable {
    func get(sourceId: String, key: String) async throws -> String?
    func set(sourceId: String, key: String, value: String) async throws
    func remove(sourceId: String, key: String) async throws
    func removeSource(sourceId: String) async throws
}

/// In-memory `SourceStateStore` implementation for tests and previews.
public actor InMemorySourceStateStore: SourceStateStore {
    private var storage: [String: [String: String]] = [:]

    public init(initial: [String: [String: String]] = [:]) {
        self.storage = initial
    }

    public func get(sourceId: String, key: String) async throws -> String? {
        storage[sourceId]?[key]
    }

    public func set(sourceId: String, key: String, value: String) async throws {
        var bucket = storage[sourceId] ?? [:]
        bucket[key] = value
        storage[sourceId] = bucket
    }

    public func remove(sourceId: String, key: String) async throws {
        guard var bucket = storage[sourceId] else { return }
        bucket.removeValue(forKey: key)
        if bucket.isEmpty {
            storage.removeValue(forKey: sourceId)
        } else {
            storage[sourceId] = bucket
        }
    }

    public func removeSource(sourceId: String) async throws {
        storage.removeValue(forKey: sourceId)
    }
}

/// Options passed to `oho.webview.open`.
public struct WebViewOpenOptions: Sendable, Codable, Equatable {
    public var url: String
    public var title: String?
    public var completionScript: String?

    public init(url: String, title: String? = nil, completionScript: String? = nil) {
        self.url = url
        self.title = title
        self.completionScript = completionScript
    }
}

/// Result returned from `oho.webview.open`.
public struct WebViewOpenResult: Sendable, Codable, Equatable {
    public var url: String
    public var result: [String: JSONValue]?
    public var cookies: [StoredCookie]
    public var userAgent: String

    public init(
        url: String,
        result: [String: JSONValue]? = nil,
        cookies: [StoredCookie] = [],
        userAgent: String = ""
    ) {
        self.url = url
        self.result = result
        self.cookies = cookies
        self.userAgent = userAgent
    }
}

/// Interactive WebView session service used by `oho.webview.open`.
public protocol SourceWebViewService: Sendable {
    func open(sourceId: String, options: WebViewOpenOptions) async throws -> WebViewOpenResult
}

/// Value exchanged across the JS <-> native bridge (JSON values or raw binary buffers).
public enum SourceHostBridgeValue: Sendable, Equatable {
    case json(JSONValue)
    case bytes(Data)

    public var jsonValue: JSONValue? {
        if case .json(let value) = self { return value }
        return nil
    }

    public var bytesValue: Data? {
        if case .bytes(let data) = self { return data }
        return nil
    }
}

/// Callback invoked by a JS runtime when a source calls `oho.*`.
public typealias SourceHostHandler =
    @Sendable (
        _ method: String,
        _ args: SourceHostBridgeValue
    ) async throws -> SourceHostBridgeValue

/// Abstraction over a JavaScript runtime capable of hosting an `oho-sources` plugin.
public protocol JSRuntime: Sendable {
    func load(script: String, host: @escaping SourceHostHandler) async throws -> JSONValue
    func invoke(method: String, args: SourceHostBridgeValue) async throws -> SourceHostBridgeValue
    func close() async
    var isClosed: Bool { get async }
}

/// Factory creating isolated `JSRuntime` instances per source.
public protocol JSRuntimeFactory: Sendable {
    func start(sourceId: String) async throws -> any JSRuntime
}
