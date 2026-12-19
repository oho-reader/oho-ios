import Foundation

/// Pixel dimensions of an encoded image.
public struct ImageDimensions: Sendable, Codable, Hashable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// A single pixel rectangle copy operation for `oho.image.compose`.
public struct ImageComposePiece: Sendable, Codable, Hashable {
    public var sx: Int
    public var sy: Int
    public var width: Int
    public var height: Int
    public var dx: Int
    public var dy: Int

    public init(sx: Int, sy: Int, width: Int, height: Int, dx: Int, dy: Int) {
        self.sx = sx
        self.sy = sy
        self.width = width
        self.height = height
        self.dx = dx
        self.dy = dy
    }
}

/// Request payload for `ImageHostService.compose(_:)`.
public struct ImageComposeRequest: Sendable, Codable, Hashable {
    public var bytes: Data
    public var width: Int
    public var height: Int
    public var pieces: [ImageComposePiece]
    public var format: String
    public var quality: Int

    public init(
        bytes: Data,
        width: Int,
        height: Int,
        pieces: [ImageComposePiece],
        format: String = "jpeg",
        quality: Int = 90
    ) {
        self.bytes = bytes
        self.width = width
        self.height = height
        self.pieces = pieces
        self.format = format
        self.quality = quality
    }
}

/// Recognized encoded image formats.
public enum ImageFormat: String, Sendable {
    case jpeg
    case png
    case webp
    case gif
    case bmp
    case avif
    case jxl
    case unknown
}

/// Limits enforced by `oho.image` host operations.
public enum ImageHostLimits {
    public static let maxBytes: Int = 32 * 1024 * 1024
    public static let maxPixels: Int64 = 24 * 1024 * 1024
    public static let maxSide: Int = 32_768
    public static let maxPieces: Int = 4_096
    public static let maxCopiedPixels: Int64 = 48 * 1024 * 1024
}

/// Validation errors for `oho.image` requests.
public enum ImageHostError: Error, Sendable, Equatable {
    case inputTooLarge(limitBytes: Int, actualBytes: Int)
    case unsupportedFormat
    case invalidDimensions(width: Int, height: Int)
    case imageTooLarge(pixels: Int64, limitPixels: Int64)
    case sideTooLarge(side: Int, limitSide: Int)
    case invalidPieceCount(count: Int)
    case invalidPieceBounds(index: Int)
    case copiedAreaTooLarge(pixels: Int64, limitPixels: Int64)
    case invalidFormat(String)
    case invalidQuality(Int)
    case outputTooLarge(limitBytes: Int, actualBytes: Int)
    case busy
}

/// Pure-Swift image format sniffer and header dimension reader.
public enum ImageSniffer {
    /// Detects the image format from magic bytes without decoding pixels.
    public static func detect(_ data: Data) -> ImageFormat {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 2 else { return .unknown }

        // JPEG: FF D8 FF
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return .jpeg
        }
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if bytes.count >= 8
            && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47
            && bytes[4] == 0x0D && bytes[5] == 0x0A && bytes[6] == 0x1A && bytes[7] == 0x0A
        {
            return .png
        }
        // GIF: GIF87a / GIF89a
        if bytes.count >= 6
            && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38
            && (bytes[4] == 0x37 || bytes[4] == 0x39) && bytes[5] == 0x61
        {
            return .gif
        }
        // BMP: BM
        if bytes[0] == 0x42 && bytes[1] == 0x4D {
            return .bmp
        }
        // WebP: RIFF....WEBP
        if bytes.count >= 12
            && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50
        {
            return .webp
        }
        // JXL codestream: FF 0A
        if bytes[0] == 0xFF && bytes[1] == 0x0A {
            return .jxl
        }
        // JXL container: 00 00 00 0C 4A 58 4C 20 0D 0A 87 0A
        if bytes.count >= 12
            && bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0x00 && bytes[3] == 0x0C
            && bytes[4] == 0x4A && bytes[5] == 0x58 && bytes[6] == 0x4C && bytes[7] == 0x20
            && bytes[8] == 0x0D && bytes[9] == 0x0A && bytes[10] == 0x87 && bytes[11] == 0x0A
        {
            return .jxl
        }
        // AVIF: ....ftyp(avif|avis|mif1|msf1)
        if bytes.count >= 12
            && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70
        {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)
            if brand == "avif" || brand == "avis" || brand == "mif1" || brand == "msf1" {
                return .avif
            }
        }

        return .unknown
    }

    /// Reads image dimensions directly from PNG, GIF, JPEG, or WebP headers.
    public static func readDimensions(_ data: Data) -> ImageDimensions? {
        switch detect(data) {
        case .png:
            return readPNGDimensions(data)
        case .gif:
            return readGIFDimensions(data)
        case .jpeg:
            return readJPEGDimensions(data)
        case .webp:
            return readWebPDimensions(data)
        default:
            return nil
        }
    }

    private static func readPNGDimensions(_ data: Data) -> ImageDimensions? {
        guard data.count >= 24 else { return nil }
        let bytes = [UInt8](data.prefix(24))
        // Verify IHDR chunk type at offset 12..15
        guard bytes[12] == 0x49 && bytes[13] == 0x48 && bytes[14] == 0x44 && bytes[15] == 0x52 else {
            return nil
        }
        let width = Int(readUInt32BE(bytes, at: 16))
        let height = Int(readUInt32BE(bytes, at: 20))
        guard width > 0 && height > 0 else { return nil }
        return ImageDimensions(width: width, height: height)
    }

    private static func readGIFDimensions(_ data: Data) -> ImageDimensions? {
        guard data.count >= 10 else { return nil }
        let bytes = [UInt8](data.prefix(10))
        let width = Int(readUInt16LE(bytes, at: 6))
        let height = Int(readUInt16LE(bytes, at: 8))
        guard width > 0 && height > 0 else { return nil }
        return ImageDimensions(width: width, height: height)
    }

    private static func readJPEGDimensions(_ data: Data) -> ImageDimensions? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        var idx = 2

        while idx + 1 < bytes.count {
            guard bytes[idx] == 0xFF else {
                idx += 1
                continue
            }
            while idx < bytes.count && bytes[idx] == 0xFF {
                idx += 1
            }
            guard idx < bytes.count else { break }
            let marker = bytes[idx]
            idx += 1

            if marker == 0xD8 || marker == 0xD9 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
                continue
            }
            guard idx + 1 < bytes.count else { break }
            let segmentLength = Int(readUInt16BE(bytes, at: idx))
            guard segmentLength >= 2 && idx + segmentLength <= bytes.count else { break }

            // Start Of Frame markers (baseline, extended, progressive, etc.)
            let isSOF =
                (marker >= 0xC0 && marker <= 0xC3)
                || (marker >= 0xC5 && marker <= 0xC7)
                || (marker >= 0xC9 && marker <= 0xCB)
                || (marker >= 0xCD && marker <= 0xCF)
            if isSOF && segmentLength >= 7 {
                let height = Int(readUInt16BE(bytes, at: idx + 3))
                let width = Int(readUInt16BE(bytes, at: idx + 5))
                guard width > 0 && height > 0 else { return nil }
                return ImageDimensions(width: width, height: height)
            }

            idx += segmentLength
        }
        return nil
    }

    private static func readWebPDimensions(_ data: Data) -> ImageDimensions? {
        guard data.count >= 30 else { return nil }
        let bytes = [UInt8](data.prefix(32))
        let chunkType = String(bytes: bytes[12..<16], encoding: .ascii)

        switch chunkType {
        case "VP8 ":
            guard bytes[23] == 0x9D && bytes[24] == 0x01 && bytes[25] == 0x2A else { return nil }
            let width = Int(readUInt16LE(bytes, at: 26) & 0x3FFF)
            let height = Int(readUInt16LE(bytes, at: 28) & 0x3FFF)
            guard width > 0 && height > 0 else { return nil }
            return ImageDimensions(width: width, height: height)
        case "VP8L":
            guard bytes[20] == 0x2F else { return nil }
            let bits = readUInt32LE(bytes, at: 21)
            let width = Int(bits & 0x3FFF) + 1
            let height = Int((bits >> 14) & 0x3FFF) + 1
            return ImageDimensions(width: width, height: height)
        case "VP8X":
            let width = Int(readUInt24LE(bytes, at: 24)) + 1
            let height = Int(readUInt24LE(bytes, at: 27)) + 1
            return ImageDimensions(width: width, height: height)
        default:
            return nil
        }
    }

    private static func readUInt16BE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt24LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16)
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

/// Platform-provided image inspection and composition service (`oho.image`).
public protocol ImageHostService: Sendable {
    func info(bytes: Data) async throws -> ImageDimensions
    func compose(_ request: ImageComposeRequest) async throws -> Data
}

/// Shared validator enforcing `oho.image` byte, dimension, piece, and copied-area limits.
public enum ImageHostValidator {
    public static func validateBytes(_ bytes: Data) throws {
        if bytes.count > ImageHostLimits.maxBytes {
            throw ImageHostError.inputTooLarge(
                limitBytes: ImageHostLimits.maxBytes,
                actualBytes: bytes.count
            )
        }
    }

    public static func validateDimensions(_ dimensions: ImageDimensions) throws {
        guard dimensions.width > 0 && dimensions.height > 0 else {
            throw ImageHostError.invalidDimensions(width: dimensions.width, height: dimensions.height)
        }
        if dimensions.width > ImageHostLimits.maxSide {
            throw ImageHostError.sideTooLarge(side: dimensions.width, limitSide: ImageHostLimits.maxSide)
        }
        if dimensions.height > ImageHostLimits.maxSide {
            throw ImageHostError.sideTooLarge(side: dimensions.height, limitSide: ImageHostLimits.maxSide)
        }
        let pixels = Int64(dimensions.width) * Int64(dimensions.height)
        if pixels > ImageHostLimits.maxPixels {
            throw ImageHostError.imageTooLarge(pixels: pixels, limitPixels: ImageHostLimits.maxPixels)
        }
    }

    public static func validateComposeRequest(
        _ request: ImageComposeRequest,
        sourceDimensions: ImageDimensions? = nil
    ) throws {
        try validateBytes(request.bytes)

        let format = request.format.lowercased()
        guard format == "jpeg" || format == "png" else {
            throw ImageHostError.invalidFormat(request.format)
        }
        guard (1...100).contains(request.quality) else {
            throw ImageHostError.invalidQuality(request.quality)
        }

        try validateDimensions(ImageDimensions(width: request.width, height: request.height))

        guard !request.pieces.isEmpty && request.pieces.count <= ImageHostLimits.maxPieces else {
            throw ImageHostError.invalidPieceCount(count: request.pieces.count)
        }

        let resolvedSource = sourceDimensions ?? ImageSniffer.readDimensions(request.bytes)
        if let resolvedSource {
            try validateDimensions(resolvedSource)
        }

        var totalCopiedPixels: Int64 = 0
        for (index, piece) in request.pieces.enumerated() {
            guard piece.sx >= 0, piece.sy >= 0, piece.dx >= 0, piece.dy >= 0,
                piece.width > 0, piece.height > 0
            else {
                throw ImageHostError.invalidPieceBounds(index: index)
            }
            guard piece.dx + piece.width <= request.width,
                piece.dy + piece.height <= request.height
            else {
                throw ImageHostError.invalidPieceBounds(index: index)
            }
            if let src = resolvedSource {
                guard piece.sx + piece.width <= src.width,
                    piece.sy + piece.height <= src.height
                else {
                    throw ImageHostError.invalidPieceBounds(index: index)
                }
            }
            totalCopiedPixels += Int64(piece.width) * Int64(piece.height)
            if totalCopiedPixels > ImageHostLimits.maxCopiedPixels {
                throw ImageHostError.copiedAreaTooLarge(
                    pixels: totalCopiedPixels,
                    limitPixels: ImageHostLimits.maxCopiedPixels
                )
            }
        }
    }
}
