import Foundation
@preconcurrency import JavaScriptCore
import OhoCore

/// `JSRuntimeFactory` creating isolated `JavaScriptCore` runtimes per source.
public struct JavaScriptCoreRuntimeFactory: JSRuntimeFactory, Sendable {
    public init() {}

    public func start(sourceId: String) async throws -> any JSRuntime {
        JavaScriptCoreRuntime(sourceId: sourceId)
    }
}

/// Isolated `JavaScriptCore` runtime executing an `oho-sources` API v1 plugin.
/// All `JSVirtualMachine` / `JSContext` mutations are confined to a dedicated serial queue.
public final class JavaScriptCoreRuntime: JSRuntime, @unchecked Sendable {
    private let sourceId: String
    private let queue: DispatchQueue
    private var virtualMachine: JSVirtualMachine?
    private var context: JSContext?
    private var closed = false
    private let stateLock = NSLock()
    private var pendingInvocations: [UUID: (Result<SourceHostBridgeValue, Error>) -> Void] = [:]

    public init(sourceId: String) {
        self.sourceId = sourceId
        self.queue = DispatchQueue(label: "com.oho.js.\(sourceId).\(UUID().uuidString)")
    }

    public var isClosed: Bool {
        get async {
            stateLock.withLock { closed }
        }
    }

    public func load(script: String, host: @escaping SourceHostHandler) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(
                        throwing: SourceException(code: "runtimeClosed", message: "JS runtime was deallocated")
                    )
                    return
                }
                if self.stateLock.withLock({ self.closed }) {
                    continuation.resume(
                        throwing: SourceException(code: "runtimeClosed", message: "JS runtime is closed")
                    )
                    return
                }

                let vm = JSVirtualMachine()
                guard let ctx = JSContext(virtualMachine: vm) else {
                    continuation.resume(
                        throwing: SourceException(code: "runtimeError", message: "Failed to create JSContext")
                    )
                    return
                }

                ctx.exceptionHandler = { _, exception in
                    // Errors are captured explicitly during evaluation and Promise rejection.
                    _ = exception
                }

                self.installHostBridge(in: ctx, handler: host)

                // Inject Oho API v1 bootstrap script.
                ctx.evaluateScript(SourceBootstrapJS.script, withSourceURL: URL(string: "oho://bootstrap.js"))
                if let error = Self.consumeException(in: ctx) {
                    continuation.resume(throwing: error)
                    return
                }

                // Execute source plugin script.
                ctx.evaluateScript(script, withSourceURL: URL(string: "oho://sources/\(self.sourceId).js"))
                if let error = Self.consumeException(in: ctx) {
                    continuation.resume(throwing: error)
                    return
                }

                // Validate and extract source descriptor via __ohoLoad().
                guard let loadFn = ctx.objectForKeyedSubscript("__ohoLoad"),
                    let resultValue = loadFn.call(withArguments: [])
                else {
                    let error =
                        Self.consumeException(in: ctx)
                        ?? SourceException(code: "invalidPlugin", message: "Missing __ohoLoad function")
                    continuation.resume(throwing: error)
                    return
                }
                if let error = Self.consumeException(in: ctx) {
                    continuation.resume(throwing: error)
                    return
                }

                self.virtualMachine = vm
                self.context = ctx

                let descriptor = Self.jsValueToJSON(resultValue)
                continuation.resume(returning: descriptor)
            }
        }
    }

    public func invoke(method: String, args: SourceHostBridgeValue) async throws -> SourceHostBridgeValue {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(
                        throwing: SourceException(code: "runtimeClosed", message: "JS runtime was deallocated")
                    )
                    return
                }
                guard !self.stateLock.withLock({ self.closed }), let ctx = self.context else {
                    continuation.resume(
                        throwing: SourceException(code: "runtimeClosed", message: "JS runtime is closed")
                    )
                    return
                }
                guard let invokeFn = ctx.objectForKeyedSubscript("__ohoInvoke") else {
                    continuation.resume(
                        throwing: SourceException(code: "runtimeError", message: "Missing __ohoInvoke")
                    )
                    return
                }

                let jsArgs = Self.bridgeValueToJS(args, in: ctx)
                guard let promise = invokeFn.call(withArguments: [method, jsArgs]) else {
                    let error =
                        Self.consumeException(in: ctx)
                        ?? SourceException(code: "scriptError", message: "Failed to invoke \(method)")
                    continuation.resume(throwing: error)
                    return
                }
                if let error = Self.consumeException(in: ctx) {
                    continuation.resume(throwing: error)
                    return
                }

                let invocationId = UUID()
                var resumed = false
                let resumeOnce: (Result<SourceHostBridgeValue, Error>) -> Void = { [weak self] outcome in
                    guard !resumed else { return }
                    resumed = true
                    self?.pendingInvocations.removeValue(forKey: invocationId)
                    continuation.resume(with: outcome)
                }
                self.pendingInvocations[invocationId] = resumeOnce

                let onFulfilled: @convention(block) (JSValue) -> Void = { envelope in
                    let ok = envelope.forProperty("ok")?.toBool() ?? false
                    if ok {
                        let rawValue = envelope.forProperty("value") ?? JSValue(nullIn: ctx)
                        let bridgeValue = Self.jsValueToBridge(rawValue)
                        resumeOnce(.success(bridgeValue))
                    } else {
                        let errObj = envelope.forProperty("error")
                        let code = errObj?.forProperty("code")?.toString() ?? "scriptError"
                        let message = errObj?.forProperty("message")?.toString() ?? "Plugin failed"
                        let stack = errObj?.forProperty("stack")?.toString()
                        resumeOnce(.failure(SourceException(code: code, message: message, stack: stack)))
                    }
                }

                let onRejected: @convention(block) (JSValue) -> Void = { reason in
                    let message = reason.toString() ?? "Unhandled Promise rejection"
                    resumeOnce(.failure(SourceException(code: "scriptError", message: message)))
                }

                if promise.hasProperty("then") {
                    promise.invokeMethod(
                        "then",
                        withArguments: [
                            JSValue(object: onFulfilled, in: ctx) as Any,
                            JSValue(object: onRejected, in: ctx) as Any,
                        ])
                } else {
                    onFulfilled(promise)
                }
            }
        }
    }

    public func close() async {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.stateLock.withLock { self.closed = true }
                let pending = Array(self.pendingInvocations.values)
                self.pendingInvocations.removeAll()
                for complete in pending {
                    complete(.failure(SourceException(code: "runtimeClosed", message: "JS runtime closed")))
                }
                self.context?.setObject(nil, forKeyedSubscript: "__ohoHost" as NSString)
                self.context = nil
                self.virtualMachine = nil
                continuation.resume()
            }
        }
    }

    // MARK: - Host Bridge

    private final class UncheckedJSValueBox: @unchecked Sendable {
        let value: JSValue
        init(_ value: JSValue) {
            self.value = value
        }
    }

    private func installHostBridge(in ctx: JSContext, handler: @escaping SourceHostHandler) {
        let queue = self.queue
        let hostBlock: @convention(block) (JSValue, JSValue) -> JSValue = { [weak self] methodVal, argsVal in
            let method = methodVal.toString() ?? ""
            let bridgeArgs = Self.jsValueToBridge(argsVal)
            guard let promiseCtor = ctx.objectForKeyedSubscript("Promise") else {
                return JSValue(undefinedIn: ctx)
            }
            let runtime = self

            let executor: @convention(block) (JSValue, JSValue) -> Void = { resolve, _ in
                let resolveBox = UncheckedJSValueBox(resolve)
                Task { [weak runtime] in
                    let envelope: Result<SourceHostBridgeValue, Error>
                    do {
                        let response = try await handler(method, bridgeArgs)
                        envelope = .success(response)
                    } catch {
                        envelope = .failure(error)
                    }

                    queue.async { [weak runtime] in
                        guard let runtime,
                            !runtime.stateLock.withLock({ runtime.closed }),
                            let activeContext = runtime.context
                        else {
                            return
                        }
                        let responseObject = JSValue(newObjectIn: activeContext)
                        switch envelope {
                        case .success(let value):
                            responseObject?.setObject(true, forKeyedSubscript: "ok" as NSString)
                            responseObject?.setObject(
                                Self.bridgeValueToJS(value, in: activeContext),
                                forKeyedSubscript: "value" as NSString
                            )
                        case .failure(let error):
                            let sourceError: SourceException
                            if let existing = error as? SourceException {
                                sourceError = existing
                            } else {
                                sourceError = SourceException(code: "hostError", message: "\(error)")
                            }
                            let errDict: [String: String] = [
                                "code": sourceError.code,
                                "message": sourceError.message,
                            ]
                            responseObject?.setObject(false, forKeyedSubscript: "ok" as NSString)
                            responseObject?.setObject(errDict, forKeyedSubscript: "error" as NSString)
                        }
                        resolveBox.value.call(withArguments: [responseObject as Any])
                    }
                }
            }

            return promiseCtor.construct(withArguments: [JSValue(object: executor, in: ctx) as Any])
                ?? JSValue(undefinedIn: ctx)
        }

        ctx.setObject(hostBlock, forKeyedSubscript: "__ohoHost" as NSString)
    }

    // MARK: - Error Helpers

    private static func consumeException(in ctx: JSContext) -> SourceException? {
        guard let exception = ctx.exception else { return nil }
        ctx.exception = nil
        let code =
            exception.forProperty("code")?.isString == true
            ? (exception.forProperty("code")?.toString() ?? "scriptError")
            : "scriptError"
        let message =
            exception.forProperty("message")?.isString == true
            ? (exception.forProperty("message")?.toString() ?? "Script error")
            : (exception.toString() ?? "Script error")
        let stack =
            exception.forProperty("stack")?.isString == true
            ? exception.forProperty("stack")?.toString()
            : nil
        return SourceException(code: code, message: message, stack: stack)
    }

    // MARK: - Value Marshaling (Uint8Array <-> Data & JSONValue)

    private static func bridgeValueToJS(_ value: SourceHostBridgeValue, in ctx: JSContext) -> JSValue {
        switch value {
        case .json(let json):
            return jsonToJSValue(json, in: ctx)
        case .bytes(let data):
            return dataToUint8Array(data, in: ctx)
        }
    }

    private static func jsValueToBridge(_ value: JSValue?) -> SourceHostBridgeValue {
        guard let value else { return .json(.null) }
        if let bytes = tryExtractUint8Array(value) {
            return .bytes(bytes)
        }
        return .json(jsValueToJSON(value))
    }

    private static func dataToUint8Array(_ data: Data, in ctx: JSContext) -> JSValue {
        guard let ctor = ctx.objectForKeyedSubscript("Uint8Array"),
            let array = ctor.construct(withArguments: [data.count])
        else {
            return JSValue(object: [UInt8](data).map { Int($0) }, in: ctx)
        }
        let ctxRef = ctx.jsGlobalContextRef
        let objRef = JSValueToObject(ctxRef, array.jsValueRef, nil)
        if let objRef, !data.isEmpty {
            data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                if let ptr = JSObjectGetTypedArrayBytesPtr(ctxRef, objRef, nil) {
                    memcpy(ptr, base, raw.count)
                }
            }
        }
        return array
    }

    private static func tryExtractUint8Array(_ value: JSValue) -> Data? {
        guard let ctx = value.context else { return nil }
        let ctxRef = ctx.jsGlobalContextRef
        let type = JSValueGetTypedArrayType(ctxRef, value.jsValueRef, nil)
        guard type == kJSTypedArrayTypeUint8Array else { return nil }
        guard let objRef = JSValueToObject(ctxRef, value.jsValueRef, nil),
            let ptr = JSObjectGetTypedArrayBytesPtr(ctxRef, objRef, nil)
        else {
            return Data()
        }
        let byteLength = JSObjectGetTypedArrayByteLength(ctxRef, objRef, nil)
        let byteOffset = JSObjectGetTypedArrayByteOffset(ctxRef, objRef, nil)
        return Data(bytes: ptr.advanced(by: byteOffset), count: byteLength)
    }

    private static func jsonToJSValue(_ value: JSONValue, in ctx: JSContext) -> JSValue {
        switch value {
        case .null:
            return JSValue(nullIn: ctx)
        case .bool(let flag):
            return JSValue(bool: flag, in: ctx)
        case .int(let number):
            return JSValue(double: Double(number), in: ctx)
        case .double(let number):
            return JSValue(double: number, in: ctx)
        case .string(let text):
            return JSValue(object: text, in: ctx)
        case .array(let items):
            let array = JSValue(newArrayIn: ctx)!
            for (index, item) in items.enumerated() {
                array.setObject(jsonToJSValue(item, in: ctx), atIndexedSubscript: index)
            }
            return array
        case .object(let dict):
            if dict.count == 1, let base64 = dict["__ohoBytes__"]?.stringValue, let data = Data(base64Encoded: base64) {
                return dataToUint8Array(data, in: ctx)
            }
            let object = JSValue(newObjectIn: ctx)!
            for (key, val) in dict {
                object.setObject(jsonToJSValue(val, in: ctx), forKeyedSubscript: key as NSString)
            }
            return object
        }
    }

    private static func jsValueToJSON(_ value: JSValue?) -> JSONValue {
        guard let value else { return .null }
        if value.isNull || value.isUndefined {
            return .null
        }
        if let bytes = tryExtractUint8Array(value) {
            return .object(["__ohoBytes__": .string(bytes.base64EncodedString())])
        }
        if value.isBoolean {
            return .bool(value.toBool())
        }
        if value.isNumber {
            let number = value.toDouble()
            if number.isFinite, floor(number) == number,
                number >= Double(Int64.min), number <= Double(Int64.max)
            {
                return .int(Int64(number))
            }
            return .double(number)
        }
        if value.isString {
            return .string(value.toString() ?? "")
        }
        if value.isArray {
            let length = Int(value.forProperty("length")?.toInt32() ?? 0)
            var result: [JSONValue] = []
            result.reserveCapacity(max(0, length))
            for index in 0..<max(0, length) {
                result.append(jsValueToJSON(value.atIndex(index)))
            }
            return .array(result)
        }
        if value.isObject, let ctx = value.context,
            let keysVal = ctx.objectForKeyedSubscript("Object")?.invokeMethod("keys", withArguments: [value])
        {
            let count = Int(keysVal.forProperty("length")?.toInt32() ?? 0)
            var result: [String: JSONValue] = [:]
            for index in 0..<max(0, count) {
                if let key = keysVal.atIndex(index)?.toString() {
                    result[key] = jsValueToJSON(value.forProperty(key))
                }
            }
            return .object(result)
        }
        return .null
    }
}
