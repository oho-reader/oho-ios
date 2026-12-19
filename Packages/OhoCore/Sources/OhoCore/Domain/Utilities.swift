import Foundation

/// Case-insensitive natural sort handling arbitrary-length digit runs with deterministic tie-breakers.
public enum NaturalCompare {
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let leftChunks = splitChunks(lhs.lowercased())
        let rightChunks = splitChunks(rhs.lowercased())
        let count = min(leftChunks.count, rightChunks.count)

        for index in 0..<count {
            let left = leftChunks[index]
            let right = rightChunks[index]
            let result: ComparisonResult
            if left.isDigits && right.isDigits {
                result = compareDigits(left.text, right.text)
            } else {
                result = compareLexicographically(left.text, right.text)
            }
            if result != .orderedSame {
                return result
            }
        }

        if leftChunks.count != rightChunks.count {
            return leftChunks.count < rightChunks.count ? .orderedAscending : .orderedDescending
        }
        return compareLexicographically(lhs, rhs)
    }

    private struct Chunk {
        let text: Substring
        let isDigits: Bool
    }

    private static func splitChunks(_ input: String) -> [Chunk] {
        var chunks: [Chunk] = []
        var index = input.startIndex
        while index < input.endIndex {
            let isDigit = isASCIIDigit(input[index])
            var end = input.index(after: index)
            while end < input.endIndex && isASCIIDigit(input[end]) == isDigit {
                end = input.index(after: end)
            }
            chunks.append(Chunk(text: input[index..<end], isDigits: isDigit))
            index = end
        }
        return chunks
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        return scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func compareDigits(_ lhs: Substring, _ rhs: Substring) -> ComparisonResult {
        let leftTrimmed = trimLeadingZeros(lhs)
        let rightTrimmed = trimLeadingZeros(rhs)
        if leftTrimmed.count != rightTrimmed.count {
            return leftTrimmed.count < rightTrimmed.count ? .orderedAscending : .orderedDescending
        }
        var lIndex = leftTrimmed.startIndex
        var rIndex = rightTrimmed.startIndex
        while lIndex < leftTrimmed.endIndex && rIndex < rightTrimmed.endIndex {
            let lChar = leftTrimmed[lIndex]
            let rChar = rightTrimmed[rIndex]
            if lChar != rChar {
                return lChar < rChar ? .orderedAscending : .orderedDescending
            }
            lIndex = leftTrimmed.index(after: lIndex)
            rIndex = rightTrimmed.index(after: rIndex)
        }
        return .orderedSame
    }

    private static func trimLeadingZeros(_ digits: Substring) -> Substring {
        var index = digits.startIndex
        let lastIndex = digits.index(before: digits.endIndex)
        while index < lastIndex && digits[index] == "0" {
            index = digits.index(after: index)
        }
        return digits[index...]
    }

    private static func compareLexicographically<S: StringProtocol>(_ lhs: S, _ rhs: S) -> ComparisonResult {
        let leftScalars = lhs.utf16
        let rightScalars = rhs.utf16
        var lIndex = leftScalars.startIndex
        var rIndex = rightScalars.startIndex
        while lIndex < leftScalars.endIndex && rIndex < rightScalars.endIndex {
            let lValue = leftScalars[lIndex]
            let rValue = rightScalars[rIndex]
            if lValue != rValue {
                return lValue < rValue ? .orderedAscending : .orderedDescending
            }
            lIndex = leftScalars.index(after: lIndex)
            rIndex = rightScalars.index(after: rIndex)
        }
        if leftScalars.count != rightScalars.count {
            return leftScalars.count < rightScalars.count ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }
}

public struct CookieHeaderError: Error, Sendable, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String = "Invalid Cookie header") {
        self.description = description
    }
}

/// Parses a Cookie request header without losing `=` padding or duplicate names.
/// Never includes raw cookie data in errors.
public enum HTTPCookies {
    public static func parseCookieHeader(_ header: String?) throws -> [(name: String, value: String)] {
        guard let header, !header.isEmpty else {
            return []
        }
        var result: [(name: String, value: String)] = []
        for part in header.split(separator: ";", omittingEmptySubsequences: false) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }
            guard let separator = trimmed.firstIndex(of: "="), separator > trimmed.startIndex else {
                throw CookieHeaderError("Invalid Cookie header")
            }
            let name = trimmed[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                throw CookieHeaderError("Invalid Cookie header")
            }
            let valueStart = trimmed.index(after: separator)
            let value = String(trimmed[valueStart...])
            result.append((name: name, value: value))
        }
        return result
    }
}
