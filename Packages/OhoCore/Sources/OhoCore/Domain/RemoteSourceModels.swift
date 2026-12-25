import Foundation

public struct SourceRepositoryConfig: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var id: String { url }
    public let url: String
    public let name: String
    public let description: String?
    public let homepage: String?
    public let addedAt: Int64

    public init(
        url: String,
        name: String,
        description: String? = nil,
        homepage: String? = nil,
        addedAt: Int64
    ) {
        self.url = url
        self.name = name
        self.description = description
        self.homepage = homepage
        self.addedAt = addedAt
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "url": .string(url),
            "name": .string(name),
            "addedAt": .int(addedAt),
        ]
        if let description {
            result["description"] = .string(description)
        }
        if let homepage {
            result["homepage"] = .string(homepage)
        }
        return result
    }

    public static func fromJSON(_ obj: [String: JSONValue]) throws -> SourceRepositoryConfig {
        guard let rawUrl = obj["url"]?.stringValue, !rawUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            rawUrl.count <= 2048
        else {
            throw SourceException(code: "invalidIndex", message: "无效的漫画源仓库地址")
        }
        let normalizedUrl = try RemoteSourceValidation.validateRepositoryIndexURL(rawUrl).absoluteString
        guard let rawName = obj["name"]?.stringValue else {
            throw SourceException(code: "invalidIndex", message: "无效的漫画源仓库名称")
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 256 else {
            throw SourceException(code: "invalidIndex", message: "无效的漫画源仓库名称")
        }
        let description: String?
        if let rawDesc = obj["description"], !rawDesc.isNull {
            guard let text = rawDesc.stringValue, text.count <= 2048 else {
                throw SourceException(code: "invalidIndex", message: "无效的漫画源仓库描述")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            description = trimmed.isEmpty ? nil : trimmed
        } else {
            description = nil
        }
        let homepage: String?
        if let rawHome = obj["homepage"], !rawHome.isNull {
            guard let text = rawHome.stringValue, text.count <= 2048 else {
                throw SourceException(code: "invalidIndex", message: "无效的漫画源仓库主页")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            homepage = trimmed.isEmpty ? nil : trimmed
        } else {
            homepage = nil
        }
        guard let addedAt = obj["addedAt"]?.int64Value, addedAt >= 0 else {
            throw SourceException(code: "invalidIndex", message: "无效的漫画源仓库时间")
        }
        return SourceRepositoryConfig(
            url: normalizedUrl,
            name: name,
            description: description,
            homepage: homepage,
            addedAt: addedAt
        )
    }
}

public struct RemoteSourceEntry: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let repositoryUrl: String
    public let id: String
    public let name: String
    public let version: String
    public let apiVersion: Int
    public let description: String?
    public let author: String?
    public let path: String
    public let size: Int
    public let sha256: String

    public init(
        repositoryUrl: String,
        id: String,
        name: String,
        version: String,
        apiVersion: Int,
        description: String? = nil,
        author: String? = nil,
        path: String,
        size: Int,
        sha256: String
    ) {
        self.repositoryUrl = repositoryUrl
        self.id = id
        self.name = name
        self.version = version
        self.apiVersion = apiVersion
        self.description = description
        self.author = author
        self.path = path
        self.size = size
        self.sha256 = sha256
    }

    public var isCompatible: Bool {
        apiVersion == SourceManifest.apiVersion
    }
}

public struct RemoteSourceIndex: Sendable, Codable, Equatable, Hashable {
    public static let supportedFormatVersion = 1
    public static let maxIndexBytes = 2 * 1024 * 1024

    public let formatVersion: Int
    public let url: String
    public let name: String
    public let description: String?
    public let homepage: String?
    public let sources: [RemoteSourceEntry]

    public init(
        formatVersion: Int,
        url: String,
        name: String,
        description: String? = nil,
        homepage: String? = nil,
        sources: [RemoteSourceEntry]
    ) {
        self.formatVersion = formatVersion
        self.url = url
        self.name = name
        self.description = description
        self.homepage = homepage
        self.sources = sources
    }
}

public enum RemoteSourceStatus: String, Sendable, Equatable, Hashable {
    case notInstalled
    case installed
    case updatable
    case incompatible
}

public enum RemoteSourceValidation {
    public static func isLocalDebugHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "localhost" || lower == "127.0.0.1"
    }

    /// Validates a repository index URL. Only HTTPS (and localhost HTTP for debug)
    /// is permitted, with no user info or fragment. Never auto-completes paths.
    public static func validateRepositoryIndexURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048 else {
            throw SourceException(code: "invalidUrl", message: "请输入有效的仓库地址")
        }
        guard let components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            let host = components.host?.lowercased(),
            !host.isEmpty,
            let url = components.url
        else {
            throw SourceException(code: "invalidUrl", message: "仓库地址格式无效")
        }
        let allowedHttp = scheme == "http" && isLocalDebugHost(host)
        guard scheme == "https" || allowedHttp else {
            throw SourceException(code: "invalidUrl", message: "仅支持 HTTPS 仓库地址")
        }
        if components.user != nil || components.password != nil || components.fragment != nil {
            throw SourceException(code: "invalidUrl", message: "仓库地址不能包含认证信息或片段")
        }
        return url
    }

    /// Resolves a relative POSIX `.js` path against `indexURL`, enforcing no path
    /// traversal and identical origin (scheme, host, port).
    public static func resolveRemoteScriptURL(indexURL: URL, relativePath: String) throws -> URL {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            !trimmed.hasPrefix("/"),
            !trimmed.contains("\\"),
            !trimmed.contains("://"),
            !trimmed.contains("?"),
            !trimmed.contains("#"),
            trimmed.lowercased().hasSuffix(".js")
        else {
            throw SourceException(code: "invalidIndex", message: "无效的漫画源相对路径")
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            throw SourceException(code: "invalidIndex", message: "漫画源路径包含不允许的段")
        }
        guard let resolved = URL(string: trimmed, relativeTo: indexURL)?.absoluteURL else {
            throw SourceException(code: "invalidIndex", message: "无法解析漫画源脚本地址")
        }
        guard
            resolved.scheme?.lowercased() == indexURL.scheme?.lowercased(),
            resolved.host?.lowercased() == indexURL.host?.lowercased(),
            effectivePort(of: resolved) == effectivePort(of: indexURL)
        else {
            throw SourceException(code: "invalidIndex", message: "漫画源脚本必须与仓库索引同源")
        }
        return resolved
    }

    private static func effectivePort(of url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    private struct SemVer: Comparable {
        let major: Int
        let minor: Int
        let patch: Int
        let prerelease: [String]

        static func parse(_ raw: String) -> SemVer? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard
                let groups = SourceConstraints.firstRegexGroups(
                    trimmed,
                    pattern: #"^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z.-]+)?$"#
                ),
                groups.count >= 4,
                let major = Int(groups[1]),
                let minor = Int(groups[2]),
                let patch = Int(groups[3])
            else {
                return nil
            }
            let pre: [String]
            if groups.count > 4, !groups[4].isEmpty {
                pre = groups[4].split(separator: ".").map(String.init)
            } else {
                pre = []
            }
            return SemVer(major: major, minor: minor, patch: patch, prerelease: pre)
        }

        static func < (lhs: SemVer, rhs: SemVer) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
            if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
            if lhs.prerelease.isEmpty { return false }
            if rhs.prerelease.isEmpty { return true }
            let count = min(lhs.prerelease.count, rhs.prerelease.count)
            for idx in 0..<count {
                let a = lhs.prerelease[idx]
                let b = rhs.prerelease[idx]
                if a == b { continue }
                if let aNum = Int(a), let bNum = Int(b) {
                    return aNum < bNum
                }
                if Int(a) != nil { return true }
                if Int(b) != nil { return false }
                return a < b
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }

    public static func compareSemver(_ a: String, _ b: String) -> Int? {
        guard let parsedA = SemVer.parse(a), let parsedB = SemVer.parse(b) else {
            return nil
        }
        if parsedA < parsedB { return -1 }
        if parsedB < parsedA { return 1 }
        return 0
    }

    public static func isNewerVersion(_ remote: String, than installed: String) -> Bool {
        guard let cmp = compareSemver(remote, installed) else { return false }
        return cmp > 0
    }
}
