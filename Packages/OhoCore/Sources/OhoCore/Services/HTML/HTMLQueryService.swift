import Foundation

/// Read-only result returned from a CSS selector query.
public struct HTMLNodeResult: Sendable, Codable, Hashable {
    public var text: String
    public var html: String?
    public var attributes: [String: String]

    public init(text: String, html: String? = nil, attributes: [String: String] = [:]) {
        self.text = text
        self.html = html
        self.attributes = attributes
    }
}

/// Specification for a single CSS selector query.
public struct HTMLQuerySpec: Sendable, Codable, Hashable {
    public static let maxLimit = 10_000

    public var selector: String
    public var includeHTML: Bool
    public var limit: Int

    public init(selector: String, includeHTML: Bool = true, limit: Int = Self.maxLimit) {
        self.selector = selector
        self.includeHTML = includeHTML
        self.limit = min(max(limit, 0), Self.maxLimit)
    }
}

/// Errors thrown by HTML query services and engines.
public enum HTMLQueryError: Error, Sendable, Equatable {
    case inputTooLarge(limitBytes: Int, actualBytes: Int)
    case invalidSelector(String)
}

/// Backend engine executing CSS selector queries against HTML text.
public protocol HTMLQueryEngine: Sendable {
    func select(html: String, spec: HTMLQuerySpec) throws -> [HTMLNodeResult]
    func query(html: String, specs: [HTMLQuerySpec]) throws -> [[HTMLNodeResult]]
}

extension HTMLQueryEngine {
    public func query(html: String, specs: [HTMLQuerySpec]) throws -> [[HTMLNodeResult]] {
        try specs.map { try select(html: html, spec: $0) }
    }
}

/// HTML query service enforcing the 8 MiB input limit and maintaining a 4-entry LRU cache.
public actor CachedHTMLQueryService {
    public static let maxHTMLBytes = 8 * 1024 * 1024
    public static let maxCacheEntries = 4

    private struct CacheEntry: Sendable {
        let html: String
        var results: [HTMLQuerySpec: [HTMLNodeResult]]
    }

    private let engine: HTMLQueryEngine
    private var entries: [CacheEntry] = []

    public init(engine: HTMLQueryEngine = BasicHTMLQueryEngine()) {
        self.engine = engine
    }

    /// Number of distinct HTML documents currently cached.
    public var cachedEntryCount: Int {
        entries.count
    }

    public func select(html: String, spec: HTMLQuerySpec) throws -> [HTMLNodeResult] {
        try validateInputSize(html)
        let normalizedSpec = HTMLQuerySpec(
            selector: spec.selector,
            includeHTML: spec.includeHTML,
            limit: spec.limit
        )

        if let index = entries.firstIndex(where: { $0.html == html }) {
            var entry = entries.remove(at: index)
            if let cached = entry.results[normalizedSpec] {
                entries.append(entry)
                return cached
            }
            let computed = try engine.select(html: html, spec: normalizedSpec)
            entry.results[normalizedSpec] = computed
            entries.append(entry)
            return computed
        }

        let computed = try engine.select(html: html, spec: normalizedSpec)
        insertCacheEntry(html: html, spec: normalizedSpec, result: computed)
        return computed
    }

    public func query(html: String, specs: [HTMLQuerySpec]) throws -> [[HTMLNodeResult]] {
        try validateInputSize(html)
        let normalizedSpecs = specs.map {
            HTMLQuerySpec(selector: $0.selector, includeHTML: $0.includeHTML, limit: $0.limit)
        }

        if let index = entries.firstIndex(where: { $0.html == html }) {
            var entry = entries.remove(at: index)
            var output: [[HTMLNodeResult]] = []
            output.reserveCapacity(normalizedSpecs.count)
            var missingIndices: [Int] = []
            var missingSpecs: [HTMLQuerySpec] = []

            for (idx, spec) in normalizedSpecs.enumerated() {
                if let cached = entry.results[spec] {
                    output.append(cached)
                } else {
                    output.append([])
                    missingIndices.append(idx)
                    missingSpecs.append(spec)
                }
            }

            if !missingSpecs.isEmpty {
                let computed = try engine.query(html: html, specs: missingSpecs)
                for (pos, spec) in missingSpecs.enumerated() {
                    let result = computed[pos]
                    entry.results[spec] = result
                    output[missingIndices[pos]] = result
                }
            }

            entries.append(entry)
            return output
        }

        let computed = try engine.query(html: html, specs: normalizedSpecs)
        var resultsMap: [HTMLQuerySpec: [HTMLNodeResult]] = [:]
        for (spec, result) in zip(normalizedSpecs, computed) {
            resultsMap[spec] = result
        }
        if entries.count >= Self.maxCacheEntries {
            entries.removeFirst()
        }
        entries.append(CacheEntry(html: html, results: resultsMap))
        return computed
    }

    public func clearCache() {
        entries.removeAll()
    }

    private func validateInputSize(_ html: String) throws {
        let byteCount = html.utf8.count
        if byteCount > Self.maxHTMLBytes {
            throw HTMLQueryError.inputTooLarge(limitBytes: Self.maxHTMLBytes, actualBytes: byteCount)
        }
    }

    private func insertCacheEntry(html: String, spec: HTMLQuerySpec, result: [HTMLNodeResult]) {
        if entries.count >= Self.maxCacheEntries {
            entries.removeFirst()
        }
        entries.append(CacheEntry(html: html, results: [spec: result]))
    }
}

/// Pure-Swift lightweight HTML parser and CSS selector engine supporting tag, `#id`, `.class`,
/// `[attr]`, `[attr="val"]`, descendant (` `), child (`>`), and comma (`,`) selectors.
public struct BasicHTMLQueryEngine: HTMLQueryEngine, Sendable {
    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr",
    ]
    private static let rawTextElements: Set<String> = ["script", "style"]

    public init() {}

    public func select(html: String, spec: HTMLQuerySpec) throws -> [HTMLNodeResult] {
        let trimmed = spec.selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HTMLQueryError.invalidSelector(spec.selector)
        }

        let groups = try SelectorParser.parse(trimmed)
        let clampedLimit = min(max(spec.limit, 0), HTMLQuerySpec.maxLimit)
        if clampedLimit == 0 {
            return []
        }

        let tree = DOMBuilder.parse(html)
        var matchedIndices: [Int] = []
        var seen = Set<Int>()

        for index in 1..<tree.nodes.count {
            guard case .element = tree.nodes[index].kind else { continue }
            for group in groups {
                if Self.matchesChain(group, nodeIndex: index, in: tree) {
                    if seen.insert(index).inserted {
                        matchedIndices.append(index)
                    }
                    break
                }
            }
            if matchedIndices.count >= clampedLimit {
                break
            }
        }

        return matchedIndices.map { index in
            let node = tree.nodes[index]
            let text = tree.textContent(of: index)
            let outerHTML = spec.includeHTML ? tree.outerHTML(of: index) : nil
            return HTMLNodeResult(text: text, html: outerHTML, attributes: node.attributes)
        }
    }

    // MARK: - Selector Matching

    private static func matchesChain(
        _ chain: [SelectorStep],
        nodeIndex: Int,
        in tree: DOMTree
    ) -> Bool {
        guard let last = chain.last else { return false }
        guard matchesCompound(last.compound, nodeIndex: nodeIndex, in: tree) else {
            return false
        }
        return matchesPrevious(chain, stepIndex: chain.count - 1, currentNode: nodeIndex, in: tree)
    }

    private static func matchesPrevious(
        _ chain: [SelectorStep],
        stepIndex: Int,
        currentNode: Int,
        in tree: DOMTree
    ) -> Bool {
        if stepIndex == 0 {
            return true
        }
        let combinator = chain[stepIndex].combinatorToPrevious
        let prevStep = chain[stepIndex - 1]
        guard var ancestor = tree.nodes[currentNode].parent else {
            return false
        }

        switch combinator {
        case .child:
            guard ancestor != 0,
                matchesCompound(prevStep.compound, nodeIndex: ancestor, in: tree)
            else {
                return false
            }
            return matchesPrevious(chain, stepIndex: stepIndex - 1, currentNode: ancestor, in: tree)
        case .descendant:
            while ancestor != 0 {
                if matchesCompound(prevStep.compound, nodeIndex: ancestor, in: tree),
                    matchesPrevious(chain, stepIndex: stepIndex - 1, currentNode: ancestor, in: tree)
                {
                    return true
                }
                guard let nextParent = tree.nodes[ancestor].parent else { break }
                ancestor = nextParent
            }
            return false
        case .none:
            return false
        }
    }

    private static func matchesCompound(
        _ compound: CompoundSelector,
        nodeIndex: Int,
        in tree: DOMTree
    ) -> Bool {
        let node = tree.nodes[nodeIndex]
        guard case .element(let tag) = node.kind else { return false }

        if let requiredTag = compound.tag, requiredTag != "*", requiredTag != tag {
            return false
        }
        if let requiredID = compound.id, node.attributes["id"] != requiredID {
            return false
        }
        if !compound.classes.isEmpty {
            let classAttr = node.attributes["class"] ?? ""
            let nodeClasses = Set(classAttr.split { $0.isWhitespace }.map(String.init))
            for requiredClass in compound.classes where !nodeClasses.contains(requiredClass) {
                return false
            }
        }
        for attr in compound.attributes {
            guard let actual = node.attributes[attr.name] else {
                return false
            }
            if let expected = attr.value, actual != expected {
                return false
            }
        }
        return true
    }

    // MARK: - Selector Model & Parser

    private enum Combinator: Sendable {
        case none
        case descendant
        case child
    }

    private struct AttributeSelector: Sendable {
        let name: String
        let value: String?
    }

    private struct CompoundSelector: Sendable {
        var tag: String?
        var id: String?
        var classes: [String] = []
        var attributes: [AttributeSelector] = []
    }

    private struct SelectorStep: Sendable {
        let combinatorToPrevious: Combinator
        let compound: CompoundSelector
    }

    private enum SelectorParser {
        static func parse(_ raw: String) throws -> [[SelectorStep]] {
            let groups = splitTopLevel(raw, separator: ",")
            var parsed: [[SelectorStep]] = []
            for group in groups {
                let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw HTMLQueryError.invalidSelector(raw)
                }
                parsed.append(try parseChain(trimmed, fullSelector: raw))
            }
            guard !parsed.isEmpty else {
                throw HTMLQueryError.invalidSelector(raw)
            }
            return parsed
        }

        private static func splitTopLevel(_ input: String, separator: Character) -> [String] {
            var parts: [String] = []
            var current = ""
            var inBracket = false
            var quote: Character?

            for ch in input {
                if let q = quote {
                    current.append(ch)
                    if ch == q { quote = nil }
                    continue
                }
                if ch == "\"" || ch == "'" {
                    quote = ch
                    current.append(ch)
                    continue
                }
                if ch == "[" {
                    inBracket = true
                    current.append(ch)
                    continue
                }
                if ch == "]" {
                    inBracket = false
                    current.append(ch)
                    continue
                }
                if ch == separator && !inBracket {
                    parts.append(current)
                    current = ""
                } else {
                    current.append(ch)
                }
            }
            parts.append(current)
            return parts
        }

        private static func parseChain(_ input: String, fullSelector: String) throws -> [SelectorStep] {
            let chars = Array(input)
            var idx = 0
            var steps: [SelectorStep] = []
            var pendingCombinator: Combinator = .none

            while idx < chars.count {
                var sawSpace = false
                while idx < chars.count && chars[idx].isWhitespace {
                    sawSpace = true
                    idx += 1
                }
                if idx >= chars.count { break }

                if chars[idx] == ">" {
                    pendingCombinator = .child
                    idx += 1
                    while idx < chars.count && chars[idx].isWhitespace {
                        idx += 1
                    }
                    if idx >= chars.count {
                        throw HTMLQueryError.invalidSelector(fullSelector)
                    }
                } else if !steps.isEmpty && sawSpace && pendingCombinator == .none {
                    pendingCombinator = .descendant
                }

                let compound = try parseCompound(chars, index: &idx, fullSelector: fullSelector)
                steps.append(SelectorStep(combinatorToPrevious: pendingCombinator, compound: compound))
                pendingCombinator = .none
            }

            guard !steps.isEmpty else {
                throw HTMLQueryError.invalidSelector(fullSelector)
            }
            return steps
        }

        private static func parseCompound(
            _ chars: [Character],
            index idx: inout Int,
            fullSelector: String
        ) throws -> CompoundSelector {
            var compound = CompoundSelector()
            var consumedAny = false

            while idx < chars.count {
                let ch = chars[idx]
                if ch.isWhitespace || ch == ">" {
                    break
                }
                if ch == "#" {
                    idx += 1
                    let name = readIdentifier(chars, index: &idx)
                    guard !name.isEmpty else { throw HTMLQueryError.invalidSelector(fullSelector) }
                    compound.id = name
                    consumedAny = true
                } else if ch == "." {
                    idx += 1
                    let name = readIdentifier(chars, index: &idx)
                    guard !name.isEmpty else { throw HTMLQueryError.invalidSelector(fullSelector) }
                    compound.classes.append(name)
                    consumedAny = true
                } else if ch == "[" {
                    idx += 1
                    let attr = try parseAttribute(chars, index: &idx, fullSelector: fullSelector)
                    compound.attributes.append(attr)
                    consumedAny = true
                } else if ch == "*" {
                    compound.tag = "*"
                    idx += 1
                    consumedAny = true
                } else {
                    let tag = readIdentifier(chars, index: &idx)
                    guard !tag.isEmpty else { throw HTMLQueryError.invalidSelector(fullSelector) }
                    compound.tag = tag.lowercased()
                    consumedAny = true
                }
            }

            guard consumedAny else {
                throw HTMLQueryError.invalidSelector(fullSelector)
            }
            return compound
        }

        private static func parseAttribute(
            _ chars: [Character],
            index idx: inout Int,
            fullSelector: String
        ) throws -> AttributeSelector {
            skipSpaces(chars, index: &idx)
            let name = readIdentifier(chars, index: &idx).lowercased()
            guard !name.isEmpty else { throw HTMLQueryError.invalidSelector(fullSelector) }
            skipSpaces(chars, index: &idx)

            var value: String?
            if idx < chars.count && chars[idx] == "=" {
                idx += 1
                skipSpaces(chars, index: &idx)
                if idx < chars.count && (chars[idx] == "\"" || chars[idx] == "'") {
                    let quote = chars[idx]
                    idx += 1
                    var buf = ""
                    while idx < chars.count && chars[idx] != quote {
                        buf.append(chars[idx])
                        idx += 1
                    }
                    guard idx < chars.count else { throw HTMLQueryError.invalidSelector(fullSelector) }
                    idx += 1
                    value = buf
                } else {
                    var buf = ""
                    while idx < chars.count && chars[idx] != "]" && !chars[idx].isWhitespace {
                        buf.append(chars[idx])
                        idx += 1
                    }
                    value = buf
                }
                skipSpaces(chars, index: &idx)
            }

            guard idx < chars.count && chars[idx] == "]" else {
                throw HTMLQueryError.invalidSelector(fullSelector)
            }
            idx += 1
            return AttributeSelector(name: name, value: value)
        }

        private static func skipSpaces(_ chars: [Character], index idx: inout Int) {
            while idx < chars.count && chars[idx].isWhitespace {
                idx += 1
            }
        }

        private static func readIdentifier(_ chars: [Character], index idx: inout Int) -> String {
            var buf = ""
            while idx < chars.count {
                let ch = chars[idx]
                if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ":" {
                    buf.append(ch)
                    idx += 1
                } else {
                    break
                }
            }
            return buf
        }
    }

    // MARK: - Lightweight Arena DOM

    private enum NodeKind: Sendable {
        case document
        case element(tag: String)
        case text(String)
    }

    private struct DOMNode: Sendable {
        let kind: NodeKind
        let parent: Int?
        var attributes: [String: String] = [:]
        var children: [Int] = []
    }

    private struct DOMTree: Sendable {
        var nodes: [DOMNode] = [DOMNode(kind: .document, parent: nil)]

        func textContent(of nodeIndex: Int) -> String {
            var result = ""
            appendText(of: nodeIndex, into: &result)
            return result
        }

        private func appendText(of nodeIndex: Int, into output: inout String) {
            let node = nodes[nodeIndex]
            switch node.kind {
            case .text(let value):
                output.append(value)
            case .document, .element:
                for child in node.children {
                    appendText(of: child, into: &output)
                }
            }
        }

        func outerHTML(of nodeIndex: Int) -> String {
            var result = ""
            appendHTML(of: nodeIndex, into: &result)
            return result
        }

        private func appendHTML(of nodeIndex: Int, into output: inout String) {
            let node = nodes[nodeIndex]
            switch node.kind {
            case .document:
                for child in node.children {
                    appendHTML(of: child, into: &output)
                }
            case .text(let value):
                output.append(value)
            case .element(let tag):
                output.append("<\(tag)")
                for (key, val) in node.attributes.sorted(by: { $0.key < $1.key }) {
                    let escaped = val.replacingOccurrences(of: "\"", with: "&quot;")
                    output.append(" \(key)=\"\(escaped)\"")
                }
                if voidElements.contains(tag) {
                    output.append(">")
                    return
                }
                output.append(">")
                for child in node.children {
                    appendHTML(of: child, into: &output)
                }
                output.append("</\(tag)>")
            }
        }
    }

    private enum DOMBuilder {
        static func parse(_ html: String) -> DOMTree {
            var tree = DOMTree()
            var stack: [Int] = [0]
            let scalars = Array(html.unicodeScalars)
            var idx = 0

            while idx < scalars.count {
                if scalars[idx] == "<" {
                    if startsWith(scalars, at: idx, "<!--") {
                        idx += 4
                        while idx < scalars.count && !startsWith(scalars, at: idx, "-->") {
                            idx += 1
                        }
                        idx = min(idx + 3, scalars.count)
                        continue
                    }
                    if startsWith(scalars, at: idx, "<!") || startsWith(scalars, at: idx, "<?") {
                        while idx < scalars.count && scalars[idx] != ">" {
                            idx += 1
                        }
                        if idx < scalars.count { idx += 1 }
                        continue
                    }
                    if idx + 1 < scalars.count && scalars[idx + 1] == "/" {
                        idx += 2
                        let closingTag = readTagName(scalars, index: &idx).lowercased()
                        while idx < scalars.count && scalars[idx] != ">" {
                            idx += 1
                        }
                        if idx < scalars.count { idx += 1 }
                        unwindStack(&stack, forClosingTag: closingTag, in: tree)
                        continue
                    }
                    if idx + 1 < scalars.count && isTagStart(scalars[idx + 1]) {
                        idx += 1
                        let tagName = readTagName(scalars, index: &idx).lowercased()
                        let (attrs, selfClosing) = readAttributes(scalars, index: &idx)
                        let parent = stack.last ?? 0
                        let newIndex = tree.nodes.count
                        tree.nodes.append(
                            DOMNode(kind: .element(tag: tagName), parent: parent, attributes: attrs)
                        )
                        tree.nodes[parent].children.append(newIndex)

                        if !selfClosing && !voidElements.contains(tagName) {
                            if rawTextElements.contains(tagName) {
                                let rawText = readRawText(scalars, index: &idx, endTag: tagName)
                                if !rawText.isEmpty {
                                    let textIndex = tree.nodes.count
                                    tree.nodes.append(DOMNode(kind: .text(rawText), parent: newIndex))
                                    tree.nodes[newIndex].children.append(textIndex)
                                }
                            } else {
                                stack.append(newIndex)
                            }
                        }
                        continue
                    }
                }

                let start = idx
                while idx < scalars.count && scalars[idx] != "<" {
                    idx += 1
                }
                if idx > start {
                    let raw = String(String.UnicodeScalarView(scalars[start..<idx]))
                    let decoded = decodeEntities(raw)
                    let parent = stack.last ?? 0
                    let textIndex = tree.nodes.count
                    tree.nodes.append(DOMNode(kind: .text(decoded), parent: parent))
                    tree.nodes[parent].children.append(textIndex)
                } else {
                    // Lone '<' that wasn't a valid tag
                    let parent = stack.last ?? 0
                    let textIndex = tree.nodes.count
                    tree.nodes.append(DOMNode(kind: .text("<"), parent: parent))
                    tree.nodes[parent].children.append(textIndex)
                    idx += 1
                }
            }

            return tree
        }

        private static func unwindStack(_ stack: inout [Int], forClosingTag tag: String, in tree: DOMTree) {
            for pos in stride(from: stack.count - 1, through: 1, by: -1) {
                if case .element(let openTag) = tree.nodes[stack[pos]].kind, openTag == tag {
                    stack.removeSubrange(pos..<stack.count)
                    return
                }
            }
        }

        private static func readRawText(
            _ scalars: [Unicode.Scalar],
            index idx: inout Int,
            endTag: String
        ) -> String {
            let needle = "</\(endTag)"
            let start = idx
            while idx < scalars.count {
                if startsWithCaseInsensitive(scalars, at: idx, needle) {
                    let content = String(String.UnicodeScalarView(scalars[start..<idx]))
                    while idx < scalars.count && scalars[idx] != ">" {
                        idx += 1
                    }
                    if idx < scalars.count { idx += 1 }
                    return content
                }
                idx += 1
            }
            return String(String.UnicodeScalarView(scalars[start..<idx]))
        }

        private static func readAttributes(
            _ scalars: [Unicode.Scalar],
            index idx: inout Int
        ) -> ([String: String], Bool) {
            var attrs: [String: String] = [:]
            var selfClosing = false

            while idx < scalars.count {
                skipWhitespace(scalars, index: &idx)
                if idx >= scalars.count { break }
                if scalars[idx] == ">" {
                    idx += 1
                    break
                }
                if scalars[idx] == "/" {
                    idx += 1
                    if idx < scalars.count && scalars[idx] == ">" {
                        selfClosing = true
                        idx += 1
                        break
                    }
                    continue
                }

                let name = readAttrName(scalars, index: &idx).lowercased()
                guard !name.isEmpty else {
                    idx += 1
                    continue
                }
                skipWhitespace(scalars, index: &idx)
                var value = ""
                if idx < scalars.count && scalars[idx] == "=" {
                    idx += 1
                    skipWhitespace(scalars, index: &idx)
                    if idx < scalars.count && (scalars[idx] == "\"" || scalars[idx] == "'") {
                        let quote = scalars[idx]
                        idx += 1
                        let start = idx
                        while idx < scalars.count && scalars[idx] != quote {
                            idx += 1
                        }
                        value = decodeEntities(String(String.UnicodeScalarView(scalars[start..<idx])))
                        if idx < scalars.count { idx += 1 }
                    } else {
                        let start = idx
                        while idx < scalars.count && !isWhitespace(scalars[idx]) && scalars[idx] != ">" {
                            idx += 1
                        }
                        value = decodeEntities(String(String.UnicodeScalarView(scalars[start..<idx])))
                    }
                }
                if attrs[name] == nil {
                    attrs[name] = value
                }
            }

            return (attrs, selfClosing)
        }

        private static func readTagName(_ scalars: [Unicode.Scalar], index idx: inout Int) -> String {
            let start = idx
            while idx < scalars.count {
                let s = scalars[idx]
                if isWhitespace(s) || s == ">" || s == "/" {
                    break
                }
                idx += 1
            }
            return String(String.UnicodeScalarView(scalars[start..<idx]))
        }

        private static func readAttrName(_ scalars: [Unicode.Scalar], index idx: inout Int) -> String {
            let start = idx
            while idx < scalars.count {
                let s = scalars[idx]
                if isWhitespace(s) || s == "=" || s == ">" || s == "/" {
                    break
                }
                idx += 1
            }
            return String(String.UnicodeScalarView(scalars[start..<idx]))
        }

        private static func skipWhitespace(_ scalars: [Unicode.Scalar], index idx: inout Int) {
            while idx < scalars.count && isWhitespace(scalars[idx]) {
                idx += 1
            }
        }

        private static func isWhitespace(_ s: Unicode.Scalar) -> Bool {
            s == " " || s == "\t" || s == "\n" || s == "\r"
        }

        private static func isTagStart(_ s: Unicode.Scalar) -> Bool {
            (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
        }

        private static func startsWith(_ scalars: [Unicode.Scalar], at pos: Int, _ prefix: String) -> Bool {
            let target = Array(prefix.unicodeScalars)
            guard pos + target.count <= scalars.count else { return false }
            for i in 0..<target.count where scalars[pos + i] != target[i] {
                return false
            }
            return true
        }

        private static func startsWithCaseInsensitive(
            _ scalars: [Unicode.Scalar],
            at pos: Int,
            _ prefix: String
        ) -> Bool {
            let target = Array(prefix.lowercased().unicodeScalars)
            guard pos + target.count <= scalars.count else { return false }
            for i in 0..<target.count {
                let a = scalars[pos + i].value
                let lowerA = (a >= 65 && a <= 90) ? a + 32 : a
                if lowerA != target[i].value {
                    return false
                }
            }
            return true
        }

        private static func decodeEntities(_ text: String) -> String {
            guard text.contains("&") else { return text }
            var output = ""
            output.reserveCapacity(text.count)
            let chars = Array(text)
            var idx = 0

            while idx < chars.count {
                if chars[idx] == "&", let semi = findSemicolon(chars, from: idx + 1, maxDistance: 10) {
                    let entity = String(chars[(idx + 1)..<semi])
                    if let decoded = decodeSingleEntity(entity) {
                        output.append(decoded)
                        idx = semi + 1
                        continue
                    }
                }
                output.append(chars[idx])
                idx += 1
            }
            return output
        }

        private static func findSemicolon(_ chars: [Character], from start: Int, maxDistance: Int) -> Int? {
            let limit = min(start + maxDistance, chars.count)
            for i in start..<limit where chars[i] == ";" {
                return i
            }
            return nil
        }

        private static func decodeSingleEntity(_ entity: String) -> String? {
            switch entity {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos", "#39": return "'"
            case "nbsp": return "\u{00A0}"
            default:
                if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                    let code = UInt32(entity.dropFirst(2), radix: 16),
                    let scalar = Unicode.Scalar(code)
                {
                    return String(scalar)
                }
                if entity.hasPrefix("#"),
                    let code = UInt32(entity.dropFirst(1), radix: 10),
                    let scalar = Unicode.Scalar(code)
                {
                    return String(scalar)
                }
                return nil
            }
        }
    }
}
