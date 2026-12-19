import Foundation

public enum SourceConstraints {
    public static func sourceObject(_ value: JSONValue?, label: String) throws -> [String: JSONValue] {
        guard case .object(let map) = value else {
            throw SourceException(code: "invalidData", message: "\(label) must be an object")
        }
        return map
    }

    public static func sourceString(_ value: JSONValue?, label: String) throws -> String {
        guard case .string(let text) = value,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw SourceException(code: "invalidData", message: "\(label) must be a non-empty string")
        }
        return text
    }

    public static func sourceList(_ value: JSONValue?, label: String) throws -> [JSONValue] {
        guard case .array(let items) = value else {
            throw SourceException(code: "invalidData", message: "\(label) must be an array")
        }
        return items
    }

    public static func validateNonnegative(_ value: JSONValue?, label: String) throws {
        guard case .int(let number) = value, number >= 0 else {
            throw SourceException(code: "invalidData", message: "\(label) must be a nonnegative integer")
        }
    }

    public static func validatePositive(_ value: JSONValue?, label: String) throws {
        guard case .int(let number) = value, number > 0 else {
            throw SourceException(code: "invalidData", message: "\(label) must be positive")
        }
    }

    /// Shared, offline parsing for source-declared server address settings.
    /// Never silently discard credentials, queries, fragments or deployment paths.
    public static func normalizeSourceAddress(_ value: String, allowPath: Bool = false) throws -> String {
        let invalid = SourceException(code: "invalidData", message: "请输入有效的 HTTP(S) 服务器地址")
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty || matchesRegex(input, pattern: #"[\s\\\x00-\x1f\x7f]"#) {
            throw invalid
        }
        let urlString = input.contains("://") ? input : "https://\(input)"
        guard
            let groups = firstRegexGroups(
                urlString,
                pattern: #"^https?://([^/?#]+)(/[^?#]*)?$"#,
                caseInsensitive: true
            )
        else {
            throw invalid
        }
        let authority = groups[1]
        if authority.contains("@") {
            throw invalid
        }
        if !matchesRegex(
            authority,
            pattern: #"^(\[[0-9a-f:.]+\]|[a-z0-9.-]+)(:\d+)?$"#,
            caseInsensitive: true
        ) {
            throw invalid
        }
        guard let components = URLComponents(string: urlString),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let rawHost = components.host,
            !rawHost.isEmpty
        else {
            throw invalid
        }
        if let port = components.port, port < 1 || port > 65535 {
            throw invalid
        }
        let hostLower = rawHost.lowercased()
        let isBracketedIPv6 = authority.hasPrefix("[")
        if !isBracketedIPv6 && !hostLower.contains(":") {
            let trimmedHost = hostLower.hasSuffix(".") ? String(hostLower.dropLast()) : hostLower
            if trimmedHost.isEmpty || trimmedHost.count > 253 {
                throw invalid
            }
            let labels = trimmedHost.split(separator: ".", omittingEmptySubsequences: false)
            for label in labels {
                if label.isEmpty || label.count > 63
                    || !matchesRegex(
                        String(label),
                        pattern: #"^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$"#,
                        caseInsensitive: true
                    )
                {
                    throw invalid
                }
            }
            if matchesRegex(trimmedHost, pattern: #"^[0-9.]+$"#) {
                let parts = trimmedHost.split(separator: ".", omittingEmptySubsequences: false)
                if parts.count != 4 || parts.contains(where: { (Int($0) ?? 256) > 255 }) {
                    throw invalid
                }
            }
        }
        // Check before URL can normalize away traversal segments.
        let rawPath = groups.count > 2 ? groups[2] : ""
        let path = trimTrailingSlashes(rawPath)
        if matchesRegex(path, pattern: #"(?:^|/)\.{1,2}(?:/|$)|%2e|%2f|%5c"#, caseInsensitive: true) {
            throw invalid
        }
        if !allowPath && !path.isEmpty {
            throw SourceException(code: "invalidData", message: "服务器地址不能包含部署路径")
        }
        let hostFormatted = isBracketedIPv6 && !hostLower.hasPrefix("[") ? "[\(hostLower)]" : hostLower
        var origin = "\(scheme)://\(hostFormatted)"
        if let port = components.port {
            let isDefault = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
            if !isDefault {
                origin += ":\(port)"
            }
        }
        return "\(origin)\(path)"
    }

    public static func normalizeSourceSetting(
        _ setting: [String: JSONValue],
        value: JSONValue?
    ) throws -> JSONValue? {
        guard let address = setting["address"], !address.isNull, let value, !value.isNull else {
            return value
        }
        guard case .string(let text) = value else {
            throw SourceException(code: "invalidData", message: "Expected text")
        }
        let allowPath = address["allowPath"]?.boolValue == true
        return .string(try normalizeSourceAddress(text, allowPath: allowPath))
    }

    public static func validateSettingDeclarations(
        _ value: JSONValue?,
        allowMultiselect: Bool = false
    ) throws {
        let items = try sourceList(value, label: "settings")
        var keys: Set<String> = []
        var allowedTypes: Set<String> = ["dropdown", "button", "textfield", "switch", "text"]
        if allowMultiselect {
            allowedTypes.insert("multiselect")
        }
        var settings: [[String: JSONValue]] = []

        for item in items {
            let setting = try sourceObject(item, label: "setting")
            settings.append(setting)
            let key = try sourceString(setting["key"], label: "setting.key")
            if key.count > 128 {
                throw SourceException(code: "invalidData", message: "Setting key too long")
            }
            if !keys.insert(key).inserted {
                throw SourceException(code: "invalidData", message: "Duplicate setting key")
            }
            _ = try sourceString(setting["label"], label: "setting.label")
            guard let type = setting["type"]?.stringValue, allowedTypes.contains(type) else {
                throw SourceException(code: "invalidData", message: "Unknown setting type")
            }
            for flag in ["secret", "enabled"] {
                if let rawFlag = setting[flag], !rawFlag.isNull, rawFlag.boolValue == nil {
                    throw SourceException(code: "invalidData", message: "\(flag) must be boolean")
                }
            }
            if setting["secret"]?.boolValue == true && type != "textfield" {
                throw SourceException(code: "invalidData", message: "Only textfield can be secret")
            }
            if let rawAddress = setting["address"], !rawAddress.isNull {
                let address = try sourceObject(rawAddress, label: "setting.address")
                let invalidKeys = address.keys.contains { $0 != "allowPath" }
                let invalidAllowPath = address["allowPath"].map { !$0.isNull && $0.boolValue == nil } ?? false
                if type != "textfield" || setting["secret"]?.boolValue == true || invalidKeys || invalidAllowPath {
                    throw SourceException(code: "invalidData", message: "Invalid server address declaration")
                }
                if let initial = setting["default"], !initial.isNull, initial.stringValue != "" {
                    _ = try normalizeSourceSetting(setting, value: initial)
                }
            }
            let role = setting["role"]?.stringValue
            if let role {
                if type != "button" || (role != "login" && role != "logout") {
                    throw SourceException(code: "invalidData", message: "Invalid action role")
                }
            } else if let rawRole = setting["role"], !rawRole.isNull {
                throw SourceException(code: "invalidData", message: "Invalid action role")
            }
            if let rawLoggedIn = setting["loggedIn"], !rawLoggedIn.isNull {
                if role != "login" || rawLoggedIn.boolValue == nil {
                    throw SourceException(code: "invalidData", message: "Invalid login state")
                }
            }
            if role == "login" && setting["loggedIn"]?.boolValue == nil {
                throw SourceException(code: "invalidData", message: "Login must declare loggedIn")
            }
            if let registerUrl = setting["registerUrl"] {
                if role != "login" {
                    throw SourceException(code: "invalidData", message: "Only login can declare registerUrl")
                }
                try validateSourceUrl(registerUrl)
            }
            if setting["form"] != nil && role != "login" {
                throw SourceException(code: "invalidData", message: "Only login can declare a form")
            }
            if let actionLabel = setting["actionLabel"] {
                if type != "button" || role != nil {
                    throw SourceException(code: "invalidData", message: "Invalid actionLabel")
                }
                _ = try sourceString(actionLabel, label: "setting.actionLabel")
            }
            if let rawIcon = setting["icon"] {
                let allowedIcons: Set<String> = ["refresh", "check", "login", "logout", "play"]
                guard type == "button", let icon = rawIcon.stringValue, allowedIcons.contains(icon) else {
                    throw SourceException(code: "invalidData", message: "Invalid action icon")
                }
            }
            if type == "dropdown" || type == "multiselect" {
                var values: Set<String> = []
                for rawOption in try sourceList(setting["options"], label: "options") {
                    let option = try sourceObject(rawOption, label: "option")
                    let id = try sourceString(option["value"], label: "option.value")
                    if !values.insert(id).inserted {
                        throw SourceException(code: "invalidData", message: "Duplicate option value")
                    }
                    _ = try sourceString(option["label"], label: "option.label")
                }
                if values.isEmpty {
                    throw SourceException(code: "invalidData", message: "Invalid dropdown default or empty options")
                }
                if let defaultValue = setting["default"] {
                    let validDefault: Bool
                    if type == "multiselect" {
                        if let list = defaultValue.arrayValue {
                            let strings = list.compactMap(\.stringValue)
                            validDefault =
                                strings.count == list.count && Set(strings).count == strings.count
                                && strings.allSatisfy { values.contains($0) }
                        } else {
                            validDefault = false
                        }
                    } else {
                        validDefault = defaultValue.stringValue.map { values.contains($0) } ?? false
                    }
                    if !validDefault {
                        throw SourceException(code: "invalidData", message: "Invalid dropdown default or empty options")
                    }
                }
            }
            if let defaultValue = setting["default"], !defaultValue.isNull {
                if (type == "textfield" && defaultValue.stringValue == nil)
                    || (type == "switch" && defaultValue.boolValue == nil)
                {
                    throw SourceException(code: "invalidData", message: "Invalid setting default")
                }
            }
        }

        let logins = settings.filter { $0["role"]?.stringValue == "login" }
        let hasLogout = settings.contains { $0["role"]?.stringValue == "logout" }
        if logins.count > 1 || (hasLogout && logins.isEmpty) {
            throw SourceException(code: "invalidData", message: "Invalid account actions")
        }
        let formAllowedTypes: Set<String> = ["textfield", "button", "text"]
        for login in logins {
            let form = try sourceList(login["form"] ?? .array([]), label: "login.form")
            var used: Set<String> = []
            for raw in form {
                let key = try sourceString(raw, label: "login.form key")
                let matches = settings.filter { $0["key"]?.stringValue == key }
                guard used.insert(key).inserted,
                    matches.count == 1,
                    matches[0]["role"] == nil || matches[0]["role"]?.isNull == true,
                    let matchType = matches[0]["type"]?.stringValue,
                    formAllowedTypes.contains(matchType)
                else {
                    throw SourceException(code: "invalidData", message: "Invalid login form item")
                }
            }
        }
    }

    public static func validateSourceFilters(_ value: JSONValue?) throws {
        try validateSettingDeclarations(value, allowMultiselect: true)
        let items = try sourceList(value, label: "filters")
        for item in items {
            let map = try sourceObject(item, label: "filter")
            guard let type = map["type"]?.stringValue, type == "dropdown" || type == "multiselect" else {
                throw SourceException(code: "invalidData", message: "Filters must be dropdown or multiselect")
            }
        }
    }

    public static func validateComicMetadata(_ data: [String: JSONValue]) throws {
        if let subtitle = data["detailSubtitle"], !subtitle.isNull {
            _ = try sourceString(subtitle, label: "detailSubtitle")
        }
        if let likesCount = data["likesCount"], !likesCount.isNull {
            try validateNonnegative(likesCount, label: "likesCount")
        }
        for key in ["isLiked", "canUnlike"] {
            if let flag = data[key], !flag.isNull, flag.boolValue == nil {
                throw SourceException(code: "invalidData", message: "\(key) must be a boolean")
            }
        }
        if let commentCount = data["commentCount"], !commentCount.isNull {
            try validateNonnegative(commentCount, label: "commentCount")
        }
        if let observed = data["observed"], !observed.isNull, observed.boolValue == nil {
            throw SourceException(code: "invalidData", message: "observed must be a boolean")
        }
        if let readingMode = data["readingMode"], !readingMode.isNull {
            guard let mode = readingMode.stringValue, mode == "gallery" || mode == "chapters" else {
                throw SourceException(code: "invalidData", message: "Invalid comic readingMode")
            }
        }
    }

    public static func validateComicRating(_ rating: [String: JSONValue]) throws {
        guard let value = rating["value"]?.doubleValue,
            let max = rating["max"]?.doubleValue,
            value.isFinite,
            max.isFinite,
            max > 0,
            value >= 0,
            value <= max
        else {
            throw SourceException(code: "invalidData", message: "Invalid rating range")
        }
        if let count = rating["count"] {
            try validateNonnegative(count, label: "rating.count")
        }
    }

    public static func validateSourceJson(_ value: JSONValue) throws {
        do {
            try value.validate()
        } catch {
            throw SourceException(code: "invalidData", message: "Expected finite JSON value")
        }
    }

    public static func validateSourceUrl(_ value: JSONValue?) throws {
        let raw = try sourceString(value, label: "url")
        guard let components = URLComponents(string: raw),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = components.host,
            !host.isEmpty,
            components.user == nil,
            components.password == nil
        else {
            throw SourceException(
                code: "invalidData",
                message: "Expected an HTTP(S) URL without credentials"
            )
        }
    }

    /// Dates must carry an explicit timezone (`Z` or `±HH:MM`).
    public static func validateSourceDate(_ value: JSONValue?) throws {
        guard case .string(let text) = value,
            matchesRegex(text, pattern: #"^\d{4}-\d{2}-\d{2}T.*(?:Z|[+-]\d{2}:\d{2})$"#),
            parseISODate(text) != nil
        else {
            throw SourceException(code: "invalidData", message: "Expected ISO date-time with timezone")
        }
    }

    public static func parseISODate(_ value: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: value) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }

    public static func matchesRegex(
        _ input: String,
        pattern: String,
        caseInsensitive: Bool = false
    ) -> Bool {
        var options: NSRegularExpression.Options = []
        if caseInsensitive {
            options.insert(.caseInsensitive)
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return false
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.firstMatch(in: input, options: [], range: range) != nil
    }

    public static func firstRegexGroups(
        _ input: String,
        pattern: String,
        caseInsensitive: Bool = false
    ) -> [String]? {
        var options: NSRegularExpression.Options = []
        if caseInsensitive {
            options.insert(.caseInsensitive)
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = regex.firstMatch(in: input, options: [], range: range) else {
            return nil
        }
        var groups: [String] = []
        groups.reserveCapacity(match.numberOfRanges)
        for index in 0..<match.numberOfRanges {
            let groupRange = match.range(at: index)
            if groupRange.location == NSNotFound {
                groups.append("")
            } else if let swiftRange = Range(groupRange, in: input) {
                groups.append(String(input[swiftRange]))
            } else {
                groups.append("")
            }
        }
        return groups
    }

    private static func trimTrailingSlashes(_ value: String) -> String {
        var end = value.endIndex
        while end > value.startIndex {
            let prev = value.index(before: end)
            if value[prev] == "/" {
                end = prev
            } else {
                break
            }
        }
        return String(value[..<end])
    }
}
