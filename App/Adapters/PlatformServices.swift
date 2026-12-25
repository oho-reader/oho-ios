import Foundation
import LocalAuthentication
import Network
import OhoCore
import Photos
import Security
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Keychain Source Secrets

/// `SourceSecretsStore` backed by the iOS Keychain (`oho.source.<id>/<key>`).
public actor KeychainSourceSecrets: SourceSecretsStore {
    private static let service = "com.oho.source.secrets"

    public init() {}

    private func account(sourceId: String, key: String) -> String {
        "oho.source.\(sourceId)/\(key)"
    }

    private func prefix(sourceId: String) -> String {
        "oho.source.\(sourceId)/"
    }

    public func get(sourceId: String, key: String) async throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account(sourceId: sourceId, key: key),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SourceException(code: "secretError", message: "Keychain read failed (\(status))")
        }
        return String(data: data, encoding: .utf8)
    }

    public func set(sourceId: String, key: String, value: String) async throws {
        let acct = account(sourceId: sourceId, key: key)
        let data = Data(value.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: acct,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw SourceException(code: "secretError", message: "Keychain write failed (\(addStatus))")
            }
        } else if updateStatus != errSecSuccess {
            throw SourceException(code: "secretError", message: "Keychain update failed (\(updateStatus))")
        }
    }

    public func remove(sourceId: String, key: String) async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account(sourceId: sourceId, key: key),
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw SourceException(code: "secretError", message: "Keychain delete failed (\(status))")
        }
    }

    public func exportSource(sourceId: String) async throws -> [String: String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return [:]
        }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw SourceException(code: "secretError", message: "Keychain export failed (\(status))")
        }
        let targetPrefix = prefix(sourceId: sourceId)
        var exported: [String: String] = [:]
        for item in items {
            guard let acct = item[kSecAttrAccount as String] as? String,
                acct.hasPrefix(targetPrefix),
                let data = item[kSecValueData as String] as? Data,
                let value = String(data: data, encoding: .utf8)
            else {
                continue
            }
            let key = String(acct.dropFirst(targetPrefix.count))
            exported[key] = value
        }
        return exported
    }

    public func removeSource(sourceId: String) async throws {
        let exported = try await exportSource(sourceId: sourceId)
        for key in exported.keys {
            try await remove(sourceId: sourceId, key: key)
        }
    }
}

// MARK: - Biometric App Privacy & Auth

/// Combined `AppPrivacyService` and `BiometricAuthService` using `LocalAuthentication`
/// and `UserDefaults` for the device-local lock flag.
public actor BiometricAppPrivacy: AppPrivacyService, BiometricAuthService {
    public static let enabledKey = "oho.privacy.appLockEnabled"
    private let defaults: UserDefaults

    public static var isPersistedEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func isEnabled() async throws -> Bool {
        defaults.bool(forKey: Self.enabledKey)
    }

    public func setEnabled(_ enabled: Bool) async throws {
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    public func reveal() async {
        // SwiftUI root privacy overlay observes AppLockRepository.isLocked.
    }

    public func canAuthenticate() async -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    public func authenticate(reason: String) async throws -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }
}

// MARK: - Network Connectivity Monitor

/// Bridges `Network.NWPathMonitor` updates into `OhoCore.NetworkConnectivity`.
public actor NetworkConnectivityMonitor {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.oho.network.monitor")
    private var current: NetworkConnectivity = .wifi
    private var hasReportedInitial = false
    private var onChange: (@Sendable (NetworkConnectivity) -> Void)?
    private var started = false

    public init() {}

    public func start(onChange: @escaping @Sendable (NetworkConnectivity) -> Void) {
        self.onChange = onChange
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let next: NetworkConnectivity
            if path.status != .satisfied {
                next = .none
            } else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                next = .wifi
            } else {
                next = .cellular
            }
            Task { await self?.update(next) }
        }
        monitor.start(queue: queue)
    }

    public func connectivity() -> NetworkConnectivity {
        current
    }

    public func stop() {
        guard started else { return }
        started = false
        hasReportedInitial = false
        onChange = nil
        monitor.cancel()
    }

    private func update(_ next: NetworkConnectivity) {
        guard !hasReportedInitial || next != current else { return }
        hasReportedInitial = true
        current = next
        onChange?(next)
    }
}

// MARK: - UserDefaults Preferences Store

/// `PreferencesStore` backed by `UserDefaults`.
public actor UserDefaultsPreferencesStore: PreferencesStore {
    private struct Observer {
        let filter: Set<PrefKey>?
        let continuation: AsyncStream<Set<PrefKey>>.Continuation
    }

    private let defaults: UserDefaults
    private var observers: [UUID: Observer] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func storageKey(_ key: PrefKey) -> String {
        "oho.pref.\(key.rawValue)"
    }

    public func getString(_ key: PrefKey) async -> String? {
        defaults.string(forKey: storageKey(key))
    }

    public func setString(_ key: PrefKey, _ value: String) async throws {
        guard key.valueType == .string || key.valueType == .jsonMap else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        if key.valueType == .jsonMap {
            let parsed = try JSONValue.parse(string: value)
            guard parsed.objectValue != nil else {
                throw PreferencesError.invalidValue(key: key, message: "JSON value must be an object")
            }
        } else {
            try key.validateString(value)
        }
        defaults.set(value, forKey: storageKey(key))
        notify([key])
    }

    public func getBool(_ key: PrefKey) async -> Bool? {
        let rawKey = storageKey(key)
        guard defaults.object(forKey: rawKey) != nil else { return nil }
        return defaults.bool(forKey: rawKey)
    }

    public func setBool(_ key: PrefKey, _ value: Bool) async throws {
        guard key.valueType == .boolean else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        defaults.set(value, forKey: storageKey(key))
        notify([key])
    }

    public func getStringList(_ key: PrefKey) async -> [String]? {
        defaults.stringArray(forKey: storageKey(key))
    }

    public func setStringList(_ key: PrefKey, _ value: [String]) async throws {
        guard key.valueType == .stringList else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        try key.validateStringList(value)
        defaults.set(value, forKey: storageKey(key))
        notify([key])
    }

    public func getJSONMap(_ key: PrefKey) async -> [String: JSONValue]? {
        guard let raw = defaults.string(forKey: storageKey(key)),
            let parsed = try? JSONValue.parse(string: raw)
        else {
            return nil
        }
        return parsed.objectValue
    }

    public func setJSONMap(_ key: PrefKey, _ value: [String: JSONValue]) async throws {
        guard key.valueType == .jsonMap else {
            throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
        }
        let encoded = try JSONValue.object(value).encodeString()
        defaults.set(encoded, forKey: storageKey(key))
        notify([key])
    }

    public func remove(_ key: PrefKey) async throws {
        defaults.removeObject(forKey: storageKey(key))
        notify([key])
    }

    public func exportBackup() async -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for key in PrefKey.backupKeys {
            let rawKey = storageKey(key)
            switch key.valueType {
            case .string, .jsonMap:
                if let str = defaults.string(forKey: rawKey) {
                    result[key.rawValue] = .string(str)
                }
            case .boolean:
                if defaults.object(forKey: rawKey) != nil {
                    result[key.rawValue] = .bool(defaults.bool(forKey: rawKey))
                }
            case .stringList:
                if let list = defaults.stringArray(forKey: rawKey) {
                    result[key.rawValue] = .array(list.map { .string($0) })
                }
            }
        }
        return result
    }

    public func importBackup(_ values: [String: JSONValue]) async throws {
        // Pre-validate every entry before mutating UserDefaults (atomic validation).
        var validated: [(PrefKey, JSONValue)] = []
        validated.reserveCapacity(values.count)
        var providedKeys: Set<PrefKey> = []
        for (name, value) in values {
            guard let key = PrefKey(rawValue: name), key.isBackedUp else {
                throw PreferencesError.disallowedBackupKey(name)
            }
            if !value.isNull {
                switch key.valueType {
                case .string, .jsonMap:
                    guard value.stringValue != nil else {
                        throw PreferencesError.typeMismatch(key: key, expected: key.valueType)
                    }
                case .boolean:
                    guard value.boolValue != nil else {
                        throw PreferencesError.typeMismatch(key: key, expected: .boolean)
                    }
                case .stringList:
                    guard let list = value.arrayValue, list.allSatisfy({ $0.stringValue != nil }) else {
                        throw PreferencesError.typeMismatch(key: key, expected: .stringList)
                    }
                }
            }
            providedKeys.insert(key)
            validated.append((key, value))
        }

        var changed: Set<PrefKey> = []
        // Clear omitted backup-eligible keys to match Flutter `PreferencesStore.restoreBackup`.
        for key in PrefKey.allCases where key.isBackedUp && !providedKeys.contains(key) {
            if defaults.object(forKey: storageKey(key)) != nil {
                defaults.removeObject(forKey: storageKey(key))
                changed.insert(key)
            }
        }

        for (key, value) in validated {
            if value.isNull {
                defaults.removeObject(forKey: storageKey(key))
                changed.insert(key)
                continue
            }
            switch key.valueType {
            case .string, .jsonMap:
                if let str = value.stringValue {
                    defaults.set(str, forKey: storageKey(key))
                }
            case .boolean:
                if let flag = value.boolValue {
                    defaults.set(flag, forKey: storageKey(key))
                }
            case .stringList:
                if let list = value.arrayValue {
                    defaults.set(list.compactMap(\.stringValue), forKey: storageKey(key))
                }
            }
            changed.insert(key)
        }
        notify(changed)
    }

    public func changes(for keys: Set<PrefKey>?) async -> AsyncStream<Set<PrefKey>> {
        let id = UUID()
        return AsyncStream { continuation in
            observers[id] = Observer(filter: keys, continuation: continuation)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func notify(_ changed: Set<PrefKey>) {
        guard !changed.isEmpty else { return }
        for observer in observers.values {
            if let filter = observer.filter {
                let matched = filter.intersection(changed)
                if !matched.isEmpty {
                    observer.continuation.yield(matched)
                }
            } else {
                observer.continuation.yield(changed)
            }
        }
    }
}

// MARK: - Photos Gallery Saver

/// Saves decoded comic images to the iOS Photos library.
public enum PhotosGallerySaver: Sendable {
    public enum SaveError: Error, Sendable, Equatable {
        case permissionDenied
        case invalidImageData
        case saveFailed(String)
    }

    public static func saveImage(data: Data) async throws {
        guard UIImage(data: data) != nil else {
            throw SaveError.invalidImageData
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SaveError.permissionDenied
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges(
                {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                },
                completionHandler: { success, error in
                    if success {
                        continuation.resume()
                    } else {
                        continuation.resume(
                            throwing: SaveError.saveFailed("\(error?.localizedDescription ?? "Unknown")"))
                    }
                })
        }
    }
}

// MARK: - WKWebView Source Session

/// Active WebView request surfaced to SwiftUI so the user can interact with a source page.
public struct ActiveSourceWebViewRequest: Identifiable, Sendable {
    public let id: UUID
    public let sourceId: String
    public let options: WebViewOpenOptions

    public init(id: UUID = UUID(), sourceId: String, options: WebViewOpenOptions) {
        self.id = id
        self.sourceId = sourceId
        self.options = options
    }
}

/// Coordinates presenting an ephemeral `WKWebView` (`WKWebsiteDataStore.nonPersistent()`),
/// polling `completionScript`, extracting cookies & UA, and wiping session data on close.
@MainActor
public final class WKWebViewSourceSession: ObservableObject, SourceWebViewService {
    @Published public private(set) var activeRequest: ActiveSourceWebViewRequest?
    private var continuation: CheckedContinuation<WebViewOpenResult, Error>?

    public init() {}

    public nonisolated func open(sourceId: String, options: WebViewOpenOptions) async throws -> WebViewOpenResult {
        try await MainActor.run {
            self
        }.present(sourceId: sourceId, options: options)
    }

    private func present(sourceId: String, options: WebViewOpenOptions) async throws -> WebViewOpenResult {
        guard continuation == nil else {
            throw SourceException(code: "busy", message: "Another WebView session is already active")
        }
        let request = ActiveSourceWebViewRequest(sourceId: sourceId, options: options)
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            self.activeRequest = request
        }
    }

    /// Creates a non-persistent `WKWebViewConfiguration` for ephemeral source sessions.
    public static func makeEphemeralConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        return config
    }

    /// Extracts cookies from an ephemeral `WKWebView`'s data store as `OhoCore.StoredCookie`.
    public static func extractCookies(from webView: WKWebView) async -> [StoredCookie] {
        let rawCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        return rawCookies.map { cookie in
            StoredCookie(
                name: cookie.name,
                value: cookie.value,
                domain: cookie.domain,
                path: cookie.path,
                isSecure: cookie.isSecure,
                isHTTPOnly: cookie.isHTTPOnly,
                expiresAt: cookie.expiresDate
            )
        }
    }

    /// Completes the active WebView session and wipes non-persistent data.
    public func complete(webView: WKWebView?, result: [String: JSONValue]? = nil) async {
        guard let pending = continuation else {
            activeRequest = nil
            return
        }
        // Claim continuation immediately before any await so cancel() can never double-resume it.
        continuation = nil
        let fallbackURL = activeRequest?.options.url ?? ""
        let cookies: [StoredCookie]
        let userAgent: String
        let currentURL: String
        if let webView {
            cookies = await Self.extractCookies(from: webView)
            userAgent = (try? await webView.evaluateJavaScript("navigator.userAgent")) as? String ?? ""
            currentURL = webView.url?.absoluteString ?? fallbackURL
        } else {
            cookies = []
            userAgent = ""
            currentURL = fallbackURL
        }
        let payload = WebViewOpenResult(url: currentURL, result: result, cookies: cookies, userAgent: userAgent)
        activeRequest = nil
        pending.resume(returning: payload)
        if let webView {
            Task { await Self.wipe(webView: webView) }
        }
    }

    /// Cancels the active WebView session and wipes non-persistent data.
    public func cancel(webView: WKWebView? = nil) async {
        let pending = continuation
        continuation = nil
        activeRequest = nil
        pending?.resume(throwing: SourceException(code: "cancelled", message: "WebView closed by user"))
        if let webView {
            Task { await Self.wipe(webView: webView) }
        }
    }

    private static func wipe(webView: WKWebView) async {
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let store = webView.configuration.websiteDataStore
        await withCheckedContinuation { continuation in
            store.removeData(ofTypes: dataTypes, modifiedSince: .distantPast) {
                continuation.resume()
            }
        }
    }
}

// MARK: - Document Picker IO

/// Helpers for reading security-scoped URLs and exporting files to temporary URLs.
public enum DocumentPickerIO: Sendable {
    public static func readSecurityScopedData(from url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        var coordinatorError: NSError?
        var readResult: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            readResult = Result { try Data(contentsOf: coordinatedURL) }
        }
        if let coordinatorError {
            throw coordinatorError
        }
        return try (readResult ?? Result { try Data(contentsOf: url) }).get()
    }

    public static func writeTemporaryExport(data: Data, filename: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oho-exports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(filename)
        try data.write(to: target, options: .atomic)
        return target
    }
}
