import Foundation

/// Errors thrown when parsing `ComicInfo.xml` metadata.
public enum ComicInfoError: Error, Sendable, Equatable {
    case sizeLimitExceeded
    case forbiddenDTDOrEntity
    case invalidEncoding
    case invalidXML(String)
}

/// Pure-Swift representation of `ComicInfo.xml` fields.
public struct ComicInfoData: Sendable, Equatable {
    public var title: String?
    public var summary: String?
    public var writer: String?
    public var penciller: String?
    public var genre: String?
    public var tags: String?
    public var series: String?
    public var number: String?
    public var volume: String?
    public var web: String?

    public init(
        title: String? = nil,
        summary: String? = nil,
        writer: String? = nil,
        penciller: String? = nil,
        genre: String? = nil,
        tags: String? = nil,
        series: String? = nil,
        number: String? = nil,
        volume: String? = nil,
        web: String? = nil
    ) {
        self.title = title
        self.summary = summary
        self.writer = writer
        self.penciller = penciller
        self.genre = genre
        self.tags = tags
        self.series = series
        self.number = number
        self.volume = volume
        self.web = web
    }
}

/// Pure-Swift `ComicInfo.xml` parser and serializer.
/// Rejects payloads larger than 1 MiB and any `<!DOCTYPE` / `<!ENTITY` declarations.
public enum ComicInfoXML: Sendable {
    public static let maxBytes = 1024 * 1024

    public static func parse(_ data: Data) throws -> ComicInfoData {
        guard data.count <= maxBytes else {
            throw ComicInfoError.sizeLimitExceeded
        }
        let text = try decodeText(data)
        let upper = text.uppercased()
        if containsForbiddenDeclaration(upper) {
            throw ComicInfoError.forbiddenDTDOrEntity
        }
        guard let rootContent = extractElementBody(from: text, tagName: "comicinfo") else {
            throw ComicInfoError.invalidXML("Missing <ComicInfo> root element")
        }

        let fields = parseDirectChildren(rootContent)
        return ComicInfoData(
            title: fields["title"],
            summary: fields["summary"],
            writer: fields["writer"],
            penciller: fields["penciller"],
            genre: fields["genre"],
            tags: fields["tags"],
            series: fields["series"],
            number: fields["number"],
            volume: fields["volume"],
            web: fields["web"]
        )
    }

    public static func serialize(_ info: ComicInfoData) -> Data {
        var lines = [
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>",
            "<ComicInfo>",
        ]
        func appendField(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            lines.append("  <\(name)>\(escapeXML(value))</\(name)>")
        }
        appendField("Title", info.title)
        appendField("Series", info.series)
        appendField("Number", info.number)
        appendField("Volume", info.volume)
        appendField("Summary", info.summary)
        appendField("Writer", info.writer)
        appendField("Penciller", info.penciller)
        appendField("Genre", info.genre)
        appendField("Tags", info.tags)
        appendField("Web", info.web)
        lines.append("</ComicInfo>")
        return Data(lines.joined(separator: "\n").utf8)
    }

    // MARK: - Decoding

    private static func decodeText(_ data: Data) throws -> String {
        let bytes = [UInt8](data)
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            guard let text = String(data: Data(bytes.dropFirst(3)), encoding: .utf8) else {
                throw ComicInfoError.invalidEncoding
            }
            return text
        }
        if bytes.count >= 2 {
            let isLE =
                (bytes[0] == 0xFF && bytes[1] == 0xFE)
                || (bytes[0] == 0x3C && bytes[1] == 0x00)
            let isBE =
                (bytes[0] == 0xFE && bytes[1] == 0xFF)
                || (bytes[0] == 0x00 && bytes[1] == 0x3C)
            if isLE || isBE {
                guard bytes.count.isMultiple(of: 2) else {
                    throw ComicInfoError.invalidEncoding
                }
                let hasBOM = bytes[0] == 0xFF || bytes[0] == 0xFE
                let payload = hasBOM ? Data(bytes.dropFirst(2)) : data
                let encoding: String.Encoding = isLE ? .utf16LittleEndian : .utf16BigEndian
                guard let text = String(data: payload, encoding: encoding) else {
                    throw ComicInfoError.invalidEncoding
                }
                return text
            }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ComicInfoError.invalidEncoding
        }
        return text
    }

    private static func containsForbiddenDeclaration(_ upperText: String) -> Bool {
        var index = upperText.startIndex
        while let bangRange = upperText.range(of: "<!", range: index..<upperText.endIndex) {
            var cursor = bangRange.upperBound
            while cursor < upperText.endIndex, upperText[cursor].isWhitespace {
                cursor = upperText.index(after: cursor)
            }
            let remainder = upperText[cursor...]
            if remainder.hasPrefix("DOCTYPE") || remainder.hasPrefix("ENTITY") {
                return true
            }
            index = bangRange.upperBound
        }
        return false
    }

    // MARK: - Minimal Safe XML Extraction

    private static func extractElementBody(from text: String, tagName: String) -> String? {
        var cursor = text.startIndex
        while cursor < text.endIndex {
            guard let openLT = text[cursor...].firstIndex(of: "<") else { break }
            let afterLT = text.index(after: openLT)
            if afterLT >= text.endIndex { break }

            // Skip XML declaration, processing instructions, and comments
            if text[afterLT] == "?" {
                guard let close = text.range(of: "?>", range: afterLT..<text.endIndex) else {
                    return nil
                }
                cursor = close.upperBound
                continue
            }
            if text[afterLT...].hasPrefix("!--") {
                guard let close = text.range(of: "-->", range: afterLT..<text.endIndex) else {
                    return nil
                }
                cursor = close.upperBound
                continue
            }

            guard let closeGT = text[afterLT...].firstIndex(of: ">") else { return nil }
            let tagContent = text[afterLT..<closeGT].trimmingCharacters(in: .whitespacesAndNewlines)
            let isSelfClosing = tagContent.hasSuffix("/")
            let rawName = tagContent.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first
            let localName = rawName.map { stripNamespace(String($0)).lowercased() } ?? ""

            if localName == tagName {
                if isSelfClosing { return "" }
                let bodyStart = text.index(after: closeGT)
                guard let endRange = findClosingTag(in: text, from: bodyStart, localName: tagName) else {
                    return nil
                }
                return String(text[bodyStart..<endRange.lowerBound])
            }
            cursor = text.index(after: closeGT)
        }
        return nil
    }

    private static func parseDirectChildren(_ body: String) -> [String: String] {
        var result = [String: String]()
        var cursor = body.startIndex

        while cursor < body.endIndex {
            guard let openLT = body[cursor...].firstIndex(of: "<") else { break }
            let afterLT = body.index(after: openLT)
            if afterLT >= body.endIndex { break }

            if body[afterLT] == "/" {
                guard let gt = body[afterLT...].firstIndex(of: ">") else { break }
                cursor = body.index(after: gt)
                continue
            }
            if body[afterLT...].hasPrefix("!--") {
                guard let close = body.range(of: "-->", range: afterLT..<body.endIndex) else { break }
                cursor = close.upperBound
                continue
            }
            guard let closeGT = body[afterLT...].firstIndex(of: ">") else { break }
            let header = body[afterLT..<closeGT].trimmingCharacters(in: .whitespacesAndNewlines)
            let isSelfClosing = header.hasSuffix("/")
            let rawName = header.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first
            let localName = rawName.map { stripNamespace(String($0)).lowercased() } ?? ""
            let nextIndex = body.index(after: closeGT)

            if isSelfClosing || localName.isEmpty {
                cursor = nextIndex
                continue
            }
            guard let endRange = findClosingTag(in: body, from: nextIndex, localName: localName) else {
                cursor = nextIndex
                continue
            }
            let rawValue = String(body[nextIndex..<endRange.lowerBound])
            let trimmed = unescapeXML(rawValue).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, result[localName] == nil {
                result[localName] = trimmed
            }
            cursor = endRange.upperBound
        }
        return result
    }

    private static func findClosingTag(
        in text: String,
        from start: String.Index,
        localName: String
    ) -> Range<String.Index>? {
        var cursor = start
        while let openEnd = text.range(of: "</", range: cursor..<text.endIndex) {
            guard let closeGT = text[openEnd.upperBound...].firstIndex(of: ">") else {
                return nil
            }
            let rawName = text[openEnd.upperBound..<closeGT]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if stripNamespace(rawName).lowercased() == localName {
                return openEnd.lowerBound..<text.index(after: closeGT)
            }
            cursor = text.index(after: closeGT)
        }
        return nil
    }

    private static func stripNamespace(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }

    private static func escapeXML(_ value: String) -> String {
        var result = String()
        result.reserveCapacity(value.count)
        for char in value {
            switch char {
            case "&": result.append("&amp;")
            case "<": result.append("&lt;")
            case ">": result.append("&gt;")
            case "\"": result.append("&quot;")
            case "'": result.append("&apos;")
            default: result.append(char)
            }
        }
        return result
    }

    private static func unescapeXML(_ value: String) -> String {
        var result = String()
        result.reserveCapacity(value.count)
        var cursor = value.startIndex
        while cursor < value.endIndex {
            if value[cursor] == "&",
                let semi = value[cursor...].firstIndex(of: ";")
            {
                let entityStart = value.index(after: cursor)
                let entity = String(value[entityStart..<semi])
                if let replacement = decodeEntity(entity) {
                    result.append(replacement)
                    cursor = value.index(after: semi)
                    continue
                }
            }
            result.append(value[cursor])
            cursor = value.index(after: cursor)
        }
        return result
    }

    private static func decodeEntity(_ entity: String) -> String? {
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                if let code = UInt32(entity.dropFirst(2), radix: 16),
                    let scalar = UnicodeScalar(code)
                {
                    return String(scalar)
                }
            } else if entity.hasPrefix("#") {
                if let code = UInt32(entity.dropFirst(1), radix: 10),
                    let scalar = UnicodeScalar(code)
                {
                    return String(scalar)
                }
            }
            return nil
        }
    }
}
