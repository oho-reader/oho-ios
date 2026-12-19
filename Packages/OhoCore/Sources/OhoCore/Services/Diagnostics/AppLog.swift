import Foundation

/// Stateless credential redactor matching `oho`'s targeted log sanitization rules.
public enum LogRedactor: Sendable {
    public static let marker = "[REDACTED]"

    private static let sensitiveHeaders: Set<String> = [
        "authorization",
        "proxy-authorization",
        "cookie",
        "set-cookie",
        "x-api-key",
        "x-auth-token",
        "x-csrf-token",
        "x-xsrf-token",
    ]

    private static let sensitiveFields: Set<String> = [
        "password",
        "passwd",
        "pwd",
        "passphrase",
        "apikey",
        "apisecret",
        "accesstoken",
        "refreshtoken",
        "idtoken",
        "authtoken",
        "bearertoken",
        "token",
        "clientsecret",
        "privatekey",
        "secret",
        "secrets",
        "secretaccesskey",
        "authorization",
        "proxyauthorization",
        "cookie",
        "cookies",
        "setcookie",
        "credential",
        "credentials",
        "jwt",
    ]

    private static let sensitiveURLParams: Set<String> = [
        "password",
        "passwd",
        "apikey",
        "accesstoken",
        "refreshtoken",
        "clientsecret",
        "token",
        "secret",
    ]

    private static func normalizeKey(_ key: String) -> String {
        String(
            key.lowercased().unicodeScalars.filter {
                let v = $0.value
                return (v >= 0x30 && v <= 0x39) || (v >= 0x61 && v <= 0x7A)
            })
    }

    public static func isSensitiveHeader(_ name: String) -> Bool {
        sensitiveHeaders.contains(name.lowercased())
    }

    public static func isSensitiveField(_ key: String) -> Bool {
        let normalized = normalizeKey(key)
        if sensitiveFields.contains(normalized) { return true }
        let markers = [
            "password", "passwd", "passphrase", "apikey", "apisecret",
            "clientsecret", "privatekey", "accesstoken", "refreshtoken",
            "secretkey", "authtoken", "bearertoken",
        ]
        return markers.contains { normalized.contains($0) }
    }

    public static func redactURL(_ value: String) -> String {
        guard var components = URLComponents(string: value) else { return value }
        if components.user != nil || components.password != nil {
            components.user = nil
            components.password = nil
        }
        if let queryItems = components.queryItems {
            components.queryItems = queryItems.map { item in
                if sensitiveURLParams.contains(normalizeKey(item.name)) {
                    return URLQueryItem(name: item.name, value: marker)
                }
                return item
            }
        }
        return components.string ?? value
    }

    public static func redactText(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        var result = value

        // PEM private key blocks.
        result = replaceRegex(
            in: result,
            pattern: #"-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----[\s\S]*?-----END (?:[A-Z]+ )?PRIVATE KEY-----"#,
            options: [],
            template: marker
        )

        // Bearer / Basic authorization tokens.
        result = replaceRegex(
            in: result,
            pattern: #"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+"#,
            options: [.caseInsensitive],
            template: "$1 \(marker)"
        )

        // Header fields with sensitive names (bounded to token/value, preserving trailing text/URLs).
        result = replaceRegex(
            in: result,
            pattern:
                #"\b(authorization|proxy-authorization|cookie|set-cookie|x-api-key|x-auth-token)\s*:\s*(?:(?:Bearer|Basic)\s+)?[^\s\r\n]+"#,
            options: [.caseInsensitive],
            template: "$1: \(marker)"
        )

        // Protect URLs while redacting inline key=value secrets.
        var placeholders: [(token: String, url: String)] = []
        if let urlRegex = try? NSRegularExpression(pattern: #"https?://[^\s<>"']+"#, options: [.caseInsensitive]) {
            let ns = result as NSString
            let matches = urlRegex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: result)
                for (idx, match) in matches.enumerated().reversed() {
                    let rawURL = ns.substring(with: match.range)
                    let token = "\u{0001}URL\(idx)\u{0002}"
                    placeholders.append((token, redactURL(rawURL)))
                    mutable.replaceCharacters(in: match.range, with: token)
                }
                result = mutable as String
            }
        }

        // Inline credential assignments.
        result = replaceRegex(
            in: result,
            pattern:
                #"(["']?)(password|passwd|passphrase|api_key|apiKey|access_token|accessToken|refresh_token|refreshToken|client_secret|clientSecret|private_key|privateKey|secret|token)\1\s*[:=]\s*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,;&}\]\r\n]+)"#,
            options: [.caseInsensitive],
            template: "$1$2$1: \"\(marker)\""
        )

        for placeholder in placeholders {
            result = result.replacingOccurrences(of: placeholder.token, with: placeholder.url)
        }
        return result
    }

    public static func redactFields(_ fields: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in fields {
            if isSensitiveField(key) {
                result[key] = marker
            } else if key == "url" || key == "finalUrl" {
                result[key] = redactURL(value)
            } else {
                result[key] = redactText(value)
            }
        }
        return result
    }

    private static func replaceRegex(
        in input: String,
        pattern: String,
        options: NSRegularExpression.Options,
        template: String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return input
        }
        let range = NSRange(location: 0, length: (input as NSString).length)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }
}

/// Rotating JSONL diagnostic logger with in-memory ring buffer fallback and credential redaction.
public actor AppLog {
    public static let maxFileBytes = 2 * 1024 * 1024
    public static let maxFiles = 5
    public static let retentionSeconds: TimeInterval = 7 * 24 * 60 * 60
    public static let maxRecordBytes = 64 * 1024
    public static let maxRecentEntries = 256
    private static let maxMemoryBytes = 4 * 1024 * 1024
    private static let maxTextChars = 8192

    private struct StoredRecord {
        let entry: LogEntry
        let line: String
        let bytes: Int
    }

    private let directory: URL?
    private let sessionId: String
    private var _isVerbose: Bool
    private var recent: [StoredRecord] = []
    private var recentBytes = 0
    private var recentErrorSignatures: Set<String> = []
    private var sequence = 0
    private var fileSequence = 0
    private var activeFileURL: URL?
    private var activeFileBytes = 0
    private var storageAvailable: Bool
    private let nowProvider: @Sendable () -> Date

    public init(
        directory: URL? = nil,
        isVerbose: Bool = false,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self._isVerbose = isVerbose
        self.nowProvider = now
        self.sessionId = Self.randomHex()
        self.storageAvailable = false

        if let directory {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                self.storageAvailable = true
                Self.pruneOldFiles(in: directory, now: now())
            } catch {
                self.storageAvailable = false
            }
        }
    }

    public var isVerbose: Bool {
        _isVerbose
    }

    public func setVerbose(_ value: Bool) {
        _isVerbose = value
    }

    public func debug(
        tag: String,
        message: String,
        sourceId: String? = nil,
        fields: [String: String] = [:]
    ) {
        log(.debug, tag: tag, message: message, sourceId: sourceId, fields: fields)
    }

    public func info(
        tag: String,
        message: String,
        sourceId: String? = nil,
        fields: [String: String] = [:]
    ) {
        log(.info, tag: tag, message: message, sourceId: sourceId, fields: fields)
    }

    public func warning(
        tag: String,
        message: String,
        sourceId: String? = nil,
        fields: [String: String] = [:],
        error: String? = nil,
        stack: String? = nil
    ) {
        log(.warning, tag: tag, message: message, sourceId: sourceId, fields: fields, error: error, stack: stack)
    }

    public func error(
        tag: String,
        message: String,
        sourceId: String? = nil,
        fields: [String: String] = [:],
        error: String? = nil,
        stack: String? = nil,
        deduplicate: Bool = true
    ) {
        log(
            .error,
            tag: tag,
            message: message,
            sourceId: sourceId,
            fields: fields,
            error: error,
            stack: stack,
            deduplicate: deduplicate
        )
    }

    public func log(
        _ level: LogLevel,
        tag: String,
        message: String,
        sourceId: String? = nil,
        fields: [String: String] = [:],
        error: String? = nil,
        stack: String? = nil,
        deduplicate: Bool = true
    ) {
        if level == .debug && !_isVerbose {
            return
        }

        let cleanMessage = Self.truncate(LogRedactor.redactText(message), limit: Self.maxTextChars)
        let cleanError = error.map { Self.truncate(LogRedactor.redactText($0), limit: Self.maxTextChars) }
        let cleanStack = stack.map { Self.truncate(LogRedactor.redactText($0), limit: Self.maxTextChars) }

        if deduplicate && level == .error, let cleanError {
            let signature = "\(tag)|\(sourceId ?? "")|\(cleanError)"
            if recentErrorSignatures.contains(signature) {
                return
            }
            recentErrorSignatures.insert(signature)
            if recentErrorSignatures.count > 256 {
                recentErrorSignatures.removeAll()
                recentErrorSignatures.insert(signature)
            }
        }

        let redactedFields = LogRedactor.redactFields(fields)
        var jsonFields: [String: JSONValue] = [:]
        for (k, v) in redactedFields {
            jsonFields[k] = .string(Self.truncate(v, limit: Self.maxTextChars))
        }

        sequence += 1
        let now = nowProvider()
        let id = "\(sessionId)-\(sequence)"
        let normalizedSource = (sourceId?.isEmpty == false) ? sourceId : nil
        var entry = LogEntry(
            id: id,
            time: now,
            level: level,
            tag: tag,
            message: cleanMessage,
            sourceId: normalizedSource,
            fields: jsonFields,
            error: cleanError,
            stack: cleanStack
        )

        var line = Self.encodeJSONLine(entry)
        var byteCount = line.utf8.count
        if byteCount > Self.maxRecordBytes {
            entry = LogEntry(
                id: id,
                time: now,
                level: level,
                tag: tag,
                message: Self.truncate(cleanMessage, limit: 1024),
                sourceId: normalizedSource,
                fields: jsonFields.isEmpty ? [:] : ["_omitted": .string("Record exceeded 64 KiB")],
                error: cleanError.map { Self.truncate($0, limit: 2048) },
                stack: cleanStack.map { Self.truncate($0, limit: 4096) }
            )
            line = Self.encodeJSONLine(entry)
            byteCount = line.utf8.count
        }

        recent.append(StoredRecord(entry: entry, line: line, bytes: byteCount))
        recentBytes += byteCount
        while recent.count > Self.maxRecentEntries || recentBytes > Self.maxMemoryBytes {
            let removed = recent.removeFirst()
            recentBytes -= removed.bytes
        }

        if let directory, storageAvailable {
            appendLine(line, byteCount: byteCount, now: now, in: directory)
        }
    }

    public func snapshot() -> DiagnosticsHistory {
        if let directory, storageAvailable {
            let persisted = readPersistedEntries(in: directory)
            if !persisted.isEmpty {
                return DiagnosticsHistory(persisted, storageAvailable: true)
            }
        }
        return DiagnosticsHistory(recent.map(\.entry), storageAvailable: storageAvailable)
    }

    public func clear() {
        recent.removeAll()
        recentBytes = 0
        recentErrorSignatures.removeAll()
        activeFileURL = nil
        activeFileBytes = 0
        if let directory {
            for file in Self.logFiles(in: directory) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    public func exportText(filter: LogFilter? = nil, appVersion: String = "1.0.0") -> String {
        let history = snapshot()
        let entries = filter.map { f in history.entries.filter { f.matches($0) } } ?? history.entries
        var lines: [String] = [
            "Oho Diagnostics Export",
            "App Version: \(appVersion)",
            "Exported At: \(Self.isoFormatter().string(from: nowProvider()))",
            "Entries: \(entries.count)",
            "Storage Available: \(history.storageAvailable ? "yes" : "no")",
            "",
        ]
        for entry in entries {
            lines.append(entry.text)
        }
        return lines.joined(separator: "\n")
    }

    public func flush() {
        // Writes happen synchronously inside the actor for deterministic persistence.
    }

    // MARK: - File Rotation

    private func appendLine(_ line: String, byteCount: Int, now: Date, in directory: URL) {
        guard let data = line.data(using: .utf8) else { return }
        if activeFileURL == nil || activeFileBytes + byteCount > Self.maxFileBytes {
            rotateFile(now: now, in: directory)
        }
        guard let url = activeFileURL else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
            activeFileBytes += byteCount
        } catch {
            storageAvailable = false
        }
    }

    private func rotateFile(now: Date, in directory: URL) {
        fileSequence += 1
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let name = "oho-v4-\(ms)-\(sessionId)-\(fileSequence).jsonl"
        activeFileURL = directory.appendingPathComponent(name)
        activeFileBytes = 0
        Self.pruneOldFiles(in: directory, now: now)
    }

    private func readPersistedEntries(in directory: URL) -> [LogEntry] {
        let files = Self.logFiles(in: directory).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var entries: [LogEntry] = []
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                if let entry = Self.decodeJSONLine(String(line)) {
                    entries.append(entry)
                }
            }
        }
        return entries
    }

    private static func logFiles(in directory: URL) -> [URL] {
        guard
            let items = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        return items.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix("oho-v4-") && name.hasSuffix(".jsonl")
        }
    }

    private static func pruneOldFiles(in directory: URL, now: Date) {
        let cutoff = now.addingTimeInterval(-retentionSeconds)
        var surviving: [URL] = []
        for file in logFiles(in: directory) {
            let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = attrs?.contentModificationDate, modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            } else {
                surviving.append(file)
            }
        }
        surviving.sort { $0.lastPathComponent > $1.lastPathComponent }
        if surviving.count > maxFiles {
            for obsolete in surviving.dropFirst(maxFiles) {
                try? FileManager.default.removeItem(at: obsolete)
            }
        }
    }

    // MARK: - JSONL Codec

    private static func encodeJSONLine(_ entry: LogEntry) -> String {
        var map: [String: JSONValue] = [
            "id": .string(entry.id),
            "time": .string(isoFormatter().string(from: entry.time)),
            "level": .string(entry.level.label.lowercased()),
            "tag": .string(entry.tag),
            "message": .string(entry.message),
        ]
        if let sourceId = entry.sourceId {
            map["source"] = .string(sourceId)
        }
        if !entry.fields.isEmpty {
            map["fields"] = .object(entry.fields)
        }
        if let error = entry.error {
            map["error"] = .string(error)
        }
        if let stack = entry.stack {
            map["stack"] = .string(stack)
        }
        let encoded = (try? JSONValue.object(map).encodeString()) ?? "{}"
        return "\(encoded)\n"
    }

    private static func decodeJSONLine(_ line: String) -> LogEntry? {
        guard let parsed = try? JSONValue.parse(string: line),
            let map = parsed.objectValue,
            let id = map["id"]?.stringValue,
            let rawTime = map["time"]?.stringValue,
            let time = SourceConstraints.parseISODate(rawTime),
            let rawLevel = map["level"]?.stringValue,
            let tag = map["tag"]?.stringValue,
            let message = map["message"]?.stringValue
        else {
            return nil
        }
        let level: LogLevel
        switch rawLevel.lowercased() {
        case "debug": level = .debug
        case "info": level = .info
        case "warning", "warn": level = .warning
        case "error": level = .error
        default: level = .info
        }
        return LogEntry(
            id: id,
            time: time,
            level: level,
            tag: tag,
            message: message,
            sourceId: map["source"]?.stringValue,
            fields: map["fields"]?.objectValue ?? [:],
            error: map["error"]?.stringValue,
            stack: map["stack"]?.stringValue
        )
    }

    private static func isoFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let prefix = text.prefix(limit)
        return "\(prefix)…"
    }

    private static func randomHex() -> String {
        var rng = SystemRandomNumberGenerator()
        let value = rng.next()
        return String(format: "%08x", UInt32(truncatingIfNeeded: value))
    }
}
