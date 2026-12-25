import Foundation

/// Parsed semantic version supporting 2-part (`0.10`) and 3-part (`0.0.1`) forms
/// with optional leading `v`/`V`, prerelease identifiers, and build metadata.
public struct AppVersion: Sendable, Equatable, Hashable, Comparable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public init(major: Int, minor: Int, patch: Int = 0, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public static func stripPrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    public static func parse(_ raw: String) -> AppVersion? {
        let normalized = stripPrefix(raw)
        guard
            let groups = SourceConstraints.firstRegexGroups(
                normalized,
                pattern:
                    #"^(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z.-]+)?$"#
            ),
            groups.count >= 3,
            let major = Int(groups[1]),
            let minor = Int(groups[2])
        else {
            return nil
        }

        let patch: Int
        if groups.count > 3, !groups[3].isEmpty {
            guard let parsedPatch = Int(groups[3]) else { return nil }
            patch = parsedPatch
        } else {
            patch = 0
        }

        let pre: [String]
        if groups.count > 4, !groups[4].isEmpty {
            pre = groups[4].split(separator: ".").map(String.init)
        } else {
            pre = []
        }

        return AppVersion(major: major, minor: minor, patch: patch, prerelease: pre)
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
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

    public static func isNewer(_ remote: String, than current: String) -> Bool {
        guard let remoteVer = parse(remote), let currentVer = parse(current) else {
            return false
        }
        return remoteVer > currentVer
    }
}

public struct AppUpdateInfo: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { latestVersion }
    public let currentVersion: String
    public let latestVersion: String
    public let tagName: String
    public let releaseURL: URL
    public let releaseNotes: String?

    public init(
        currentVersion: String,
        latestVersion: String,
        tagName: String,
        releaseURL: URL,
        releaseNotes: String? = nil
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.tagName = tagName
        self.releaseURL = releaseURL
        self.releaseNotes = releaseNotes
    }
}

public enum AppUpdateCheckResult: Sendable, Equatable {
    case updateAvailable(AppUpdateInfo)
    case upToDate(currentVersion: String, latestVersion: String?)
}

public enum AppUpdateError: Error, LocalizedError, Sendable, Equatable {
    case invalidResponse(String)
    case httpError(Int)
    case invalidRedirect(String)
    case tooManyRedirects

    public var errorDescription: String? {
        switch self {
        case .invalidResponse(let message):
            return "检查更新失败：\(message)"
        case .httpError(let statusCode):
            return "检查更新失败（HTTP \(statusCode)）"
        case .invalidRedirect(let location):
            return "检查更新失败：无效的重定向地址 \(location)"
        case .tooManyRedirects:
            return "检查更新失败：重定向次数过多"
        }
    }
}

/// Checks GitHub Releases for newer versions of Oho iOS.
public actor AppUpdateService {
    public static let defaultLatestReleaseAPIURL = URL(
        string: "https://api.github.com/repos/windytiany/oho-ios/releases/latest"
    )!
    public static let defaultLatestReleasePageURL = URL(
        string: "https://github.com/windytiany/oho-ios/releases/latest"
    )!
    public static let maxResponseBytes = 1024 * 1024

    public let httpTransport: any HTTPTransport
    public let latestReleaseAPIURL: URL
    public let latestReleasePageURL: URL
    public let log: AppLog?

    public init(
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        latestReleaseAPIURL: URL = AppUpdateService.defaultLatestReleaseAPIURL,
        latestReleasePageURL: URL = AppUpdateService.defaultLatestReleasePageURL,
        log: AppLog? = nil
    ) {
        self.httpTransport = httpTransport
        self.latestReleaseAPIURL = latestReleaseAPIURL
        self.latestReleasePageURL = latestReleasePageURL
        self.log = log
    }

    public func checkForUpdates(currentVersion: String) async throws -> AppUpdateCheckResult {
        let normalizedCurrent = AppVersion.stripPrefix(currentVersion)
        do {
            let response = try await fetchLatestRelease(userAgentVersion: normalizedCurrent)
            if response.statusCode == 404 {
                return .upToDate(currentVersion: normalizedCurrent, latestVersion: nil)
            }
            guard (200...299).contains(response.statusCode) else {
                throw AppUpdateError.httpError(response.statusCode)
            }
            let parsed = try JSONValue.parse(data: response.body)
            guard let object = parsed.objectValue,
                let rawTag = object["tag_name"]?.stringValue
            else {
                throw AppUpdateError.invalidResponse("响应缺少版本号信息")
            }
            let tagName = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tagName.isEmpty, AppVersion.parse(tagName) != nil else {
                throw AppUpdateError.invalidResponse("无法解析最新版本号：\(tagName)")
            }

            let latestVersion = AppVersion.stripPrefix(tagName)
            let rawNotes = object["body"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let releaseNotes = (rawNotes?.isEmpty == false) ? rawNotes : nil

            if AppVersion.isNewer(tagName, than: normalizedCurrent) {
                let info = AppUpdateInfo(
                    currentVersion: normalizedCurrent,
                    latestVersion: latestVersion,
                    tagName: tagName,
                    releaseURL: latestReleasePageURL,
                    releaseNotes: releaseNotes
                )
                return .updateAvailable(info)
            }
            return .upToDate(currentVersion: normalizedCurrent, latestVersion: latestVersion)
        } catch {
            await log?.warning(
                tag: "update",
                message: "App update check failed",
                error: "\(error)"
            )
            throw error
        }
    }

    private func fetchLatestRelease(userAgentVersion: String) async throws -> HTTPResponseData {
        var currentURL = latestReleaseAPIURL
        let maxRedirects = 5
        for _ in 0...maxRedirects {
            let request = HTTPRequestOptions(
                url: currentURL,
                method: "GET",
                headers: [
                    "Accept": "application/vnd.github+json",
                    "User-Agent": "Oho-iOS/\(userAgentVersion)",
                ],
                timeoutSeconds: 15,
                maxResponseBytes: Self.maxResponseBytes
            )
            let response = try await httpTransport.send(request)
            if (300...399).contains(response.statusCode),
                let location = response.headerValues(for: "location").first
            {
                guard let nextURL = URL(string: location, relativeTo: currentURL)?.absoluteURL,
                    let scheme = nextURL.scheme?.lowercased(),
                    scheme == "https" || scheme == "http"
                else {
                    throw AppUpdateError.invalidRedirect(location)
                }
                currentURL = nextURL
                continue
            }
            return response
        }
        throw AppUpdateError.tooManyRedirects
    }
}
