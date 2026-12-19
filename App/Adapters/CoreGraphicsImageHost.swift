import CoreGraphics
import Foundation
import ImageIO
import OhoCore
import UniformTypeIdentifiers

private actor ImageHostConcurrencyLimiter {
    static let shared = ImageHostConcurrencyLimiter()
    private let maxConcurrent = 4
    private var active = 0

    func acquire() throws {
        guard active < maxConcurrent else {
            throw ImageHostError.busy
        }
        active += 1
    }

    func release() {
        active = max(0, active - 1)
    }
}

/// Native `ImageIO` + `CoreGraphics` implementation of `ImageHostService` for `oho.image`.
public struct CoreGraphicsImageHost: ImageHostService, Sendable {
    public static let maxEncodedOutputBytes = 32 * 1024 * 1024

    public init() {}

    public func info(bytes: Data) async throws -> ImageDimensions {
        try await ImageHostConcurrencyLimiter.shared.acquire()
        defer {
            Task { await ImageHostConcurrencyLimiter.shared.release() }
        }
        try ImageHostValidator.validateBytes(bytes)
        let format = ImageSniffer.detect(bytes)
        guard format == .jpeg || format == .png || format == .webp else {
            throw ImageHostError.unsupportedFormat
        }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
            CGImageSourceGetCount(source) == 1,
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int
        else {
            if let fallback = ImageSniffer.readDimensions(bytes) {
                try ImageHostValidator.validateDimensions(fallback)
                return fallback
            }
            throw ImageHostError.unsupportedFormat
        }
        let dimensions = ImageDimensions(width: width, height: height)
        try ImageHostValidator.validateDimensions(dimensions)
        return dimensions
    }

    public func compose(_ request: ImageComposeRequest) async throws -> Data {
        try await ImageHostConcurrencyLimiter.shared.acquire()
        defer {
            Task { await ImageHostConcurrencyLimiter.shared.release() }
        }
        try ImageHostValidator.validateBytes(request.bytes)
        let detectedFormat = ImageSniffer.detect(request.bytes)
        guard detectedFormat == .jpeg || detectedFormat == .png || detectedFormat == .webp else {
            throw ImageHostError.unsupportedFormat
        }
        guard let imageSource = CGImageSourceCreateWithData(request.bytes as CFData, nil),
            CGImageSourceGetCount(imageSource) == 1,
            let sourceImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
        else {
            throw ImageHostError.unsupportedFormat
        }

        let sourceDimensions = ImageDimensions(width: sourceImage.width, height: sourceImage.height)
        try ImageHostValidator.validateComposeRequest(request, sourceDimensions: sourceDimensions)

        let format = request.format.lowercased()
        let isPNG = format == "png"
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: CGBitmapInfo =
            isPNG
            ? CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            : CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)

        guard
            let context = CGContext(
                data: nil,
                width: request.width,
                height: request.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            )
        else {
            throw ImageHostError.invalidDimensions(width: request.width, height: request.height)
        }

        if isPNG {
            context.clear(CGRect(x: 0, y: 0, width: request.width, height: request.height))
        } else {
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: request.width, height: request.height))
        }

        let dstHeight = CGFloat(request.height)
        for (index, piece) in request.pieces.enumerated() {
            let cropRect = CGRect(x: piece.sx, y: piece.sy, width: piece.width, height: piece.height)
            guard let cropped = sourceImage.cropping(to: cropRect) else {
                throw ImageHostError.invalidPieceBounds(index: index)
            }
            // CoreGraphics origin is bottom-left; flip y to match top-left pixel coordinates.
            let drawRect = CGRect(
                x: CGFloat(piece.dx),
                y: dstHeight - CGFloat(piece.dy) - CGFloat(piece.height),
                width: CGFloat(piece.width),
                height: CGFloat(piece.height)
            )
            context.draw(cropped, in: drawRect)
        }

        guard let outputImage = context.makeImage() else {
            throw ImageHostError.unsupportedFormat
        }

        let outputData = NSMutableData()
        let utType = isPNG ? UTType.png.identifier : UTType.jpeg.identifier
        guard let destination = CGImageDestinationCreateWithData(outputData, utType as CFString, 1, nil) else {
            throw ImageHostError.invalidFormat(request.format)
        }

        var options: [CFString: Any] = [:]
        if !isPNG {
            options[kCGImageDestinationLossyCompressionQuality] = Double(request.quality) / 100.0
        }
        CGImageDestinationAddImage(destination, outputImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageHostError.unsupportedFormat
        }

        let data = outputData as Data
        if data.count > Self.maxEncodedOutputBytes {
            throw ImageHostError.outputTooLarge(limitBytes: Self.maxEncodedOutputBytes, actualBytes: data.count)
        }
        return data
    }
}
