import Foundation

@testable import OhoCore

// MARK: - Shared HTTP & JS Runtime Test Doubles

final class StubHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (HTTPRequestOptions) async throws -> HTTPResponseData
    private var recordedRequests: [HTTPRequestOptions] = []

    init(_ handler: @escaping @Sendable (HTTPRequestOptions) async throws -> HTTPResponseData) {
        self.handler = handler
    }

    func send(_ request: HTTPRequestOptions) async throws -> HTTPResponseData {
        let currentHandler = lock.withLock {
            recordedRequests.append(request)
            return handler
        }
        return try await currentHandler(request)
    }

    var requests: [HTTPRequestOptions] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }
}

actor ScriptedJSRuntime: JSRuntime {
    typealias InvokeHandler = @Sendable (String, JSONValue) async throws -> JSONValue

    private let descriptor: JSONValue
    private let invokeHandler: InvokeHandler

    init(descriptor: JSONValue, invokeHandler: @escaping InvokeHandler) {
        self.descriptor = descriptor
        self.invokeHandler = invokeHandler
    }

    func load(script: String, host: @escaping SourceHostHandler) async throws -> JSONValue {
        descriptor
    }

    func invoke(method: String, args: SourceHostBridgeValue) async throws -> SourceHostBridgeValue {
        let payload = args.jsonValue ?? .null
        let result = try await invokeHandler(method, payload)
        return .json(result)
    }

    var isClosed = false

    func close() async {
        isClosed = true
    }
}

actor ScriptedJSRuntimeFactory: JSRuntimeFactory {
    private let descriptors: [String: JSONValue]
    private let handlers: [String: ScriptedJSRuntime.InvokeHandler]

    init(
        descriptors: [String: JSONValue],
        handlers: [String: ScriptedJSRuntime.InvokeHandler]
    ) {
        self.descriptors = descriptors
        self.handlers = handlers
    }

    func start(sourceId: String) async throws -> any JSRuntime {
        guard let descriptor = descriptors[sourceId],
            let handler = handlers[sourceId]
        else {
            throw SourceException(code: "notFound", message: "No mock runtime for \(sourceId)")
        }
        return ScriptedJSRuntime(descriptor: descriptor, invokeHandler: handler)
    }
}

// MARK: - Shared Privacy & Biometric Test Doubles

actor MockAppPrivacyService: AppPrivacyService {
    var enabled: Bool
    var revealCount = 0

    init(enabled: Bool = false) {
        self.enabled = enabled
    }

    func isEnabled() async throws -> Bool {
        enabled
    }

    func setEnabled(_ enabled: Bool) async throws {
        self.enabled = enabled
    }

    func reveal() async {
        revealCount += 1
    }
}

actor MockBiometricAuthService: BiometricAuthService {
    var available = true
    var nextResult = true
    var shouldThrow = false
    var reasons: [String] = []

    func canAuthenticate() async -> Bool {
        available
    }

    func authenticate(reason: String) async throws -> Bool {
        reasons.append(reason)
        if shouldThrow {
            throw LibraryValidationError("Auth failed")
        }
        return nextResult
    }

    func setNextResult(_ value: Bool) {
        nextResult = value
    }

    func setShouldThrow(_ value: Bool) {
        shouldThrow = value
    }
}
