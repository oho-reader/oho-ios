import Foundation
import OhoCore
import SwiftSoup

/// Full CSS selector engine backed by `SwiftSoup`.
public struct SwiftSoupHTMLQueryService: HTMLQueryEngine, Sendable {
    public init() {}

    public func select(html: String, spec: HTMLQuerySpec) throws -> [HTMLNodeResult] {
        let document: Document
        do {
            document = try SwiftSoup.parse(html)
        } catch {
            throw HTMLQueryError.invalidSelector("Failed to parse HTML: \(error)")
        }
        return try select(in: document, spec: spec)
    }

    public func query(html: String, specs: [HTMLQuerySpec]) throws -> [[HTMLNodeResult]] {
        let document: Document
        do {
            document = try SwiftSoup.parse(html)
        } catch {
            throw HTMLQueryError.invalidSelector("Failed to parse HTML: \(error)")
        }
        return try specs.map { try select(in: document, spec: $0) }
    }

    private func select(in document: Document, spec: HTMLQuerySpec) throws -> [HTMLNodeResult] {
        let selector = spec.selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selector.isEmpty else {
            throw HTMLQueryError.invalidSelector(spec.selector)
        }
        let clampedLimit = min(max(spec.limit, 0), HTMLQuerySpec.maxLimit)
        guard clampedLimit > 0 else { return [] }

        let elements: Elements
        do {
            elements = try document.select(selector)
        } catch {
            throw HTMLQueryError.invalidSelector(spec.selector)
        }

        var results: [HTMLNodeResult] = []
        let count = min(elements.size(), clampedLimit)
        results.reserveCapacity(count)

        for index in 0..<count {
            let element = elements.get(index)
            let text = (try? element.text()) ?? ""
            let outerHTML = spec.includeHTML ? (try? element.outerHtml()) : nil
            var attrs: [String: String] = [:]
            if let rawAttrs = element.getAttributes() {
                for attr in rawAttrs {
                    attrs[attr.getKey()] = attr.getValue()
                }
            }
            results.append(HTMLNodeResult(text: text, html: outerHTML, attributes: attrs))
        }
        return results
    }
}
