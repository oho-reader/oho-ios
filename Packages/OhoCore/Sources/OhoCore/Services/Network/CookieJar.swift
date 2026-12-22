import Foundation

/// A single HTTP cookie stored in a source-isolated `CookieJar`.
public struct StoredCookie: Sendable, Codable, Hashable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var isSecure: Bool
    public var isHTTPOnly: Bool
    public var expiresAt: Date?

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        isSecure: Bool = false,
        isHTTPOnly: Bool = false,
        expiresAt: Date? = nil
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
        self.expiresAt = expiresAt
    }
}

/// Errors thrown by `CookieJar` operations.
public enum CookieJarError: Error, Sendable, Equatable {
    case invalidURL
    case invalidCookieName
    case domainMismatch(cookieDomain: String, requestHost: String)
}

/// Per-source persistent JSON cookie store with RFC 6265-style domain, path,
/// secure-scheme, and expiry enforcement.
public actor CookieJar {
    private let fileURL: URL?
    private var storedCookies: [StoredCookie]

    public init(fileURL: URL? = nil, initialCookies: [StoredCookie] = []) {
        self.fileURL = fileURL
        if let fileURL, initialCookies.isEmpty,
            let data = try? Data(contentsOf: fileURL),
            let decoded = try? JSONDecoder().decode([StoredCookie].self, from: data)
        {
            self.storedCookies = decoded.map(Self.normalize)
        } else {
            self.storedCookies = initialCookies.map(Self.normalize)
        }
    }

    /// Returns all non-expired cookies matching `url`, ordered by longest path first.
    public func cookies(for url: URL, now: Date = Date()) -> [StoredCookie] {
        guard let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host?.lowercased(),
            !host.isEmpty
        else {
            return []
        }

        pruneExpired(now: now)
        let isHTTPS = scheme == "https"
        let requestPath = url.path.isEmpty ? "/" : url.path

        return
            storedCookies
            .filter { cookie in
                if cookie.isSecure && !isHTTPS {
                    return false
                }
                guard Self.domainMatches(requestHost: host, cookieDomain: cookie.domain) else {
                    return false
                }
                return Self.pathMatches(requestPath: requestPath, cookiePath: cookie.path)
            }
            .sorted { lhs, rhs in
                if lhs.path.count != rhs.path.count {
                    return lhs.path.count > rhs.path.count
                }
                return lhs.name < rhs.name
            }
    }

    /// Formats the `Cookie` request header for `url`, or `nil` if no cookies match.
    public func cookieHeader(for url: URL, now: Date = Date()) -> String? {
        let matching = cookies(for: url, now: now)
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// Stores cookies for `url`, rejecting any cookie whose domain does not match `url`'s host
    /// or one of its parent domains.
    public func setCookies(_ cookies: [StoredCookie], for url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host?.lowercased(),
            !host.isEmpty
        else {
            throw CookieJarError.invalidURL
        }

        var validated: [StoredCookie] = []
        validated.reserveCapacity(cookies.count)

        for cookie in cookies {
            let trimmedName = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw CookieJarError.invalidCookieName
            }

            let rawDomain = cookie.domain.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedDomain = rawDomain.isEmpty ? host : Self.normalizeDomain(rawDomain)
            guard Self.domainMatches(requestHost: host, cookieDomain: normalizedDomain) else {
                throw CookieJarError.domainMismatch(cookieDomain: normalizedDomain, requestHost: host)
            }

            let normalizedPath = Self.normalizePath(cookie.path)
            validated.append(
                StoredCookie(
                    name: trimmedName,
                    value: cookie.value,
                    domain: normalizedDomain,
                    path: normalizedPath,
                    isSecure: cookie.isSecure,
                    isHTTPOnly: cookie.isHTTPOnly,
                    expiresAt: cookie.expiresAt
                )
            )
        }

        for cookie in validated {
            upsert(cookie)
        }
        persist()
    }

    /// Parses and stores `Set-Cookie` response headers for `url`.
    /// Headers with mismatched domains are silently ignored.
    public func storeResponseHeaders(_ setCookieHeaders: [String], for url: URL, now: Date = Date()) {
        guard let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host?.lowercased(),
            !host.isEmpty
        else {
            return
        }

        let defaultPath = Self.defaultPath(for: url)
        var changed = false

        for rawHeader in setCookieHeaders {
            for header in Self.splitCombinedSetCookieHeader(rawHeader) {
                guard let parsed = Self.parseSetCookie(header, host: host, defaultPath: defaultPath, now: now) else {
                    continue
                }
                guard Self.domainMatches(requestHost: host, cookieDomain: parsed.domain) else {
                    continue
                }
                if let expiresAt = parsed.expiresAt, expiresAt <= now {
                    removeCookie(name: parsed.name, domain: parsed.domain, path: parsed.path)
                } else {
                    upsert(parsed)
                }
                changed = true
            }
        }

        if changed {
            persist()
        }
    }

    /// Removes all stored cookies.
    public func clear() {
        storedCookies.removeAll()
        persist()
    }

    /// Exports all currently stored cookies.
    public func exportCookies() -> [StoredCookie] {
        storedCookies
    }

    /// Imports cookies into the jar, upserting by `(name, domain, path)`.
    public func importCookies(_ cookies: [StoredCookie]) {
        for cookie in cookies {
            upsert(Self.normalize(cookie))
        }
        persist()
    }

    // MARK: - Helpers

    private func pruneExpired(now: Date) {
        let before = storedCookies.count
        storedCookies.removeAll { cookie in
            if let expiresAt = cookie.expiresAt {
                return expiresAt <= now
            }
            return false
        }
        if storedCookies.count != before {
            persist()
        }
    }

    private func upsert(_ cookie: StoredCookie) {
        if let index = storedCookies.firstIndex(where: {
            $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
        }) {
            storedCookies[index] = cookie
        } else {
            storedCookies.append(cookie)
        }
    }

    private func removeCookie(name: String, domain: String, path: String) {
        storedCookies.removeAll {
            $0.name == name && $0.domain == domain && $0.path == path
        }
    }

    private func persist() {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(storedCookies) {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }

    private static func normalize(_ cookie: StoredCookie) -> StoredCookie {
        StoredCookie(
            name: cookie.name.trimmingCharacters(in: .whitespacesAndNewlines),
            value: cookie.value,
            domain: normalizeDomain(cookie.domain),
            path: normalizePath(cookie.path),
            isSecure: cookie.isSecure,
            isHTTPOnly: cookie.isHTTPOnly,
            expiresAt: cookie.expiresAt
        )
    }

    private static func normalizeDomain(_ raw: String) -> String {
        var domain = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while domain.hasPrefix(".") {
            domain.removeFirst()
        }
        return domain
    }

    private static func normalizePath(_ raw: String) -> String {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty || !path.hasPrefix("/") {
            return "/"
        }
        return path
    }

    static func domainMatches(requestHost: String, cookieDomain: String) -> Bool {
        let host = normalizeDomain(requestHost)
        let domain = normalizeDomain(cookieDomain)
        guard !host.isEmpty, !domain.isEmpty else { return false }
        if host == domain {
            return true
        }
        if isIPAddress(host) {
            return false
        }
        return host.hasSuffix("." + domain)
    }

    static func pathMatches(requestPath: String, cookiePath: String) -> Bool {
        if requestPath == cookiePath {
            return true
        }
        if requestPath.hasPrefix(cookiePath) {
            if cookiePath.hasSuffix("/") {
                return true
            }
            let nextIndex = requestPath.index(requestPath.startIndex, offsetBy: cookiePath.count)
            return requestPath[nextIndex] == "/"
        }
        return false
    }

    private static func defaultPath(for url: URL) -> String {
        let path = url.path
        if path.isEmpty || !path.hasPrefix("/") {
            return "/"
        }
        guard let lastSlash = path.lastIndex(of: "/"), lastSlash != path.startIndex else {
            return "/"
        }
        return String(path[..<lastSlash])
    }

    private static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") {
            return true
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part), num >= 0 && num <= 255 else { return false }
            return !part.isEmpty
        }
    }

    /// Splits a comma-joined `Set-Cookie` header (as produced by `HTTPURLResponse.allHeaderFields`)
    /// into individual `Set-Cookie` strings without splitting commas inside `Expires=Day, DD ...`.
    static func splitCombinedSetCookieHeader(_ header: String) -> [String] {
        let chunks = header.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard chunks.count > 1 else { return [header] }

        var results: [String] = []
        var current = chunks[0]

        for chunk in chunks.dropFirst() {
            let endsWithExpiresWeekday: Bool = {
                let lastSegment = current.split(separator: ";").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let lower = lastSegment.lowercased()
                guard lower.hasPrefix("expires=") else { return false }
                let value = lower.dropFirst("expires=".count).trimmingCharacters(in: .whitespacesAndNewlines)
                return !value.isEmpty && !value.contains(" ")
            }()

            let startsNewCookie: Bool = {
                guard !endsWithExpiresWeekday else { return false }
                let firstPart = chunk.split(separator: ";", maxSplits: 1).first ?? ""
                guard let eqIdx = firstPart.firstIndex(of: "=") else { return false }
                let name = firstPart[..<eqIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                return !name.isEmpty && !name.contains(" ")
            }()

            if startsNewCookie {
                results.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                current += "," + chunk
            }
        }
        results.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        return results
    }

    private static func parseSetCookie(
        _ header: String,
        host: String,
        defaultPath: String,
        now: Date
    ) -> StoredCookie? {
        let parts = header.split(separator: ";", omittingEmptySubsequences: false)
        guard let first = parts.first else { return nil }
        guard let eqIndex = first.firstIndex(of: "=") else { return nil }

        let name = first[..<eqIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let value = first[first.index(after: eqIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)

        var domain = host
        var path = defaultPath
        var isSecure = false
        var isHTTPOnly = false
        var maxAgeDate: Date?
        var expiresDate: Date?

        for rawAttr in parts.dropFirst() {
            let attr = rawAttr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !attr.isEmpty else { continue }
            if let attrEq = attr.firstIndex(of: "=") {
                let key = attr[..<attrEq].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let val = attr[attr.index(after: attrEq)...].trimmingCharacters(in: .whitespacesAndNewlines)
                switch key {
                case "domain":
                    let normalized = normalizeDomain(val)
                    if !normalized.isEmpty {
                        domain = normalized
                    }
                case "path":
                    if val.hasPrefix("/") {
                        path = val
                    } else {
                        path = defaultPath
                    }
                case "max-age":
                    if let seconds = Int64(val) {
                        maxAgeDate = seconds <= 0 ? Date.distantPast : now.addingTimeInterval(TimeInterval(seconds))
                    }
                case "expires":
                    expiresDate = parseCookieDate(val)
                default:
                    break
                }
            } else {
                switch attr.lowercased() {
                case "secure":
                    isSecure = true
                case "httponly":
                    isHTTPOnly = true
                default:
                    break
                }
            }
        }

        return StoredCookie(
            name: name,
            value: value,
            domain: domain,
            path: path,
            isSecure: isSecure,
            isHTTPOnly: isHTTPOnly,
            expiresAt: maxAgeDate ?? expiresDate
        )
    }

    private static func parseCookieDate(_ string: String) -> Date? {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, dd-MMM-yyyy HH:mm:ss zzz",
            "EEE, dd MMM yy HH:mm:ss zzz",
            "EEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
            "yyyy-MM-dd'T'HH:mm:ssXXXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: string) {
                return date
            }
        }
        return nil
    }
}
