import Foundation

// MARK: - CRC-32

/// IEEE 802.3 CRC-32 checksum used by ZIP archives.
public enum CRC32: Sendable {
    private static let table: [UInt32] = {
        var entries = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB8_8320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            entries[i] = c
        }
        return entries
    }()

    public static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - Deflate Codec Seam

/// Pluggable raw-DEFLATE codec so Apple targets can inject `zlib` while
/// cross-platform pure-Swift builds support stored (`0`) entries with zero deps.
public protocol DeflateCodec: Sendable {
    func compress(_ data: Data) throws -> Data
    func decompress(_ data: Data, expectedSize: Int) throws -> Data
}

// MARK: - Errors & Entry Model

/// Errors thrown while reading or writing ZIP archives.
public enum ZIPError: Error, Sendable, Equatable {
    case invalidArchive(String)
    case unsupportedCompression(UInt16)
    case missingDeflateCodec
    case encryptedEntry(String)
    case symlinkEntry(String)
    case invalidPath(String)
    case crcMismatch(String)
    case sizeMismatch(String)
    case limitExceeded(String)
}

/// Decoded entry extracted from a ZIP archive.
public struct ZIPEntry: Sendable, Equatable {
    public let path: String
    public let data: Data
    public let crc32: UInt32
    public let compressionMethod: UInt16

    public init(path: String, data: Data, crc32: UInt32, compressionMethod: UInt16) {
        self.path = path
        self.data = data
        self.crc32 = crc32
        self.compressionMethod = compressionMethod
    }
}

// MARK: - ZIP Reader & Writer

/// Pure-Swift ZIP archive reader and writer.
/// Enforces path-traversal protection, symlink rejection, encrypted-entry
/// rejection, CRC-32 verification, and zip-bomb entry/size limits.
public enum ZIPArchive: Sendable {
    private static let localFileSignature: UInt32 = 0x0403_4B50
    private static let centralDirSignature: UInt32 = 0x0201_4B50
    private static let endOfCentralDirSignature: UInt32 = 0x0605_4B50
    private static let utf8Flag: UInt16 = 0x0800
    private static let encryptedFlag: UInt16 = 0x0001
    private static let storeMethod: UInt16 = 0
    private static let deflateMethod: UInt16 = 8

    public static func write(
        entries: [(path: String, data: Data)],
        codec: DeflateCodec? = nil
    ) throws -> Data {
        var archive = Data()
        var centralDir = Data()

        for entry in entries {
            try validatePath(entry.path)
            let nameBytes = Data(entry.path.utf8)
            guard nameBytes.count <= Int(UInt16.max) else {
                throw ZIPError.invalidPath("Entry path exceeds ZIP limit: \(entry.path)")
            }
            let crc = CRC32.checksum(entry.data)
            let method: UInt16
            let payload: Data
            if let codec, !entry.data.isEmpty {
                let compressed = try codec.compress(entry.data)
                if compressed.count < entry.data.count {
                    method = deflateMethod
                    payload = compressed
                } else {
                    method = storeMethod
                    payload = entry.data
                }
            } else {
                method = storeMethod
                payload = entry.data
            }

            let localOffset = UInt32(archive.count)
            let versionNeeded: UInt16 = method == deflateMethod ? 20 : 10

            // Local file header
            appendLE32(&archive, localFileSignature)
            appendLE16(&archive, versionNeeded)
            appendLE16(&archive, utf8Flag)
            appendLE16(&archive, method)
            appendLE16(&archive, 0)  // mod time
            appendLE16(&archive, 0)  // mod date
            appendLE32(&archive, crc)
            appendLE32(&archive, UInt32(payload.count))
            appendLE32(&archive, UInt32(entry.data.count))
            appendLE16(&archive, UInt16(nameBytes.count))
            appendLE16(&archive, 0)  // extra length
            archive.append(nameBytes)
            archive.append(payload)

            // Central directory header
            appendLE32(&centralDir, centralDirSignature)
            appendLE16(&centralDir, (3 << 8) | versionNeeded)  // Unix + version
            appendLE16(&centralDir, versionNeeded)
            appendLE16(&centralDir, utf8Flag)
            appendLE16(&centralDir, method)
            appendLE16(&centralDir, 0)  // mod time
            appendLE16(&centralDir, 0)  // mod date
            appendLE32(&centralDir, crc)
            appendLE32(&centralDir, UInt32(payload.count))
            appendLE32(&centralDir, UInt32(entry.data.count))
            appendLE16(&centralDir, UInt16(nameBytes.count))
            appendLE16(&centralDir, 0)  // extra length
            appendLE16(&centralDir, 0)  // comment length
            appendLE16(&centralDir, 0)  // disk number start
            appendLE16(&centralDir, 0)  // internal attrs
            appendLE32(&centralDir, 0o100644 << 16)  // regular file mode
            appendLE32(&centralDir, localOffset)
            centralDir.append(nameBytes)
        }

        let centralOffset = UInt32(archive.count)
        let centralSize = UInt32(centralDir.count)
        archive.append(centralDir)

        // End of central directory record
        appendLE32(&archive, endOfCentralDirSignature)
        appendLE16(&archive, 0)  // disk number
        appendLE16(&archive, 0)  // central dir disk
        appendLE16(&archive, UInt16(entries.count))
        appendLE16(&archive, UInt16(entries.count))
        appendLE32(&archive, centralSize)
        appendLE32(&archive, centralOffset)
        appendLE16(&archive, 0)  // comment length

        return archive
    }

    public static func read(
        _ data: Data,
        codec: DeflateCodec? = nil,
        maxTotalUncompressedBytes: Int = 2 * 1024 * 1024 * 1024,
        maxEntries: Int = 10_000
    ) throws -> [ZIPEntry] {
        let bytes = [UInt8](data)
        let eocdOffset = try findEndOfCentralDirectory(bytes)

        let totalEntries = Int(readLE16(bytes, eocdOffset + 10))
        if totalEntries > maxEntries {
            throw ZIPError.limitExceeded("Entry count \(totalEntries) exceeds limit \(maxEntries)")
        }

        let centralSize = Int(readLE32(bytes, eocdOffset + 12))
        let centralOffset = Int(readLE32(bytes, eocdOffset + 16))
        guard centralOffset >= 0,
            centralSize >= 0,
            centralOffset + centralSize <= bytes.count
        else {
            throw ZIPError.invalidArchive("Central directory bounds are invalid")
        }

        var cursor = centralOffset
        var entries = [ZIPEntry]()
        entries.reserveCapacity(totalEntries)
        var totalUncompressed = 0

        for _ in 0..<totalEntries {
            guard cursor + 46 <= bytes.count,
                readLE32(bytes, cursor) == centralDirSignature
            else {
                throw ZIPError.invalidArchive("Invalid central directory header")
            }

            let flags = readLE16(bytes, cursor + 8)
            let method = readLE16(bytes, cursor + 10)
            let expectedCRC = readLE32(bytes, cursor + 16)
            let compressedSize = Int(readLE32(bytes, cursor + 20))
            let uncompressedSize = Int(readLE32(bytes, cursor + 24))
            let nameLen = Int(readLE16(bytes, cursor + 28))
            let extraLen = Int(readLE16(bytes, cursor + 30))
            let commentLen = Int(readLE16(bytes, cursor + 32))
            let externalAttrs = readLE32(bytes, cursor + 38)
            let localOffset = Int(readLE32(bytes, cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd + extraLen + commentLen <= bytes.count else {
                throw ZIPError.invalidArchive("Central directory entry truncated")
            }

            let nameData = Data(bytes[nameStart..<nameEnd])
            guard let path = String(data: nameData, encoding: .utf8) else {
                throw ZIPError.invalidPath("Entry path is not valid UTF-8")
            }
            try validatePath(path)

            if (flags & encryptedFlag) != 0 {
                throw ZIPError.encryptedEntry(path)
            }
            let unixMode = (externalAttrs >> 16) & 0xF000
            if unixMode == 0xA000 {
                throw ZIPError.symlinkEntry(path)
            }

            if totalUncompressed > maxTotalUncompressedBytes - uncompressedSize {
                throw ZIPError.limitExceeded("Total uncompressed size exceeds limit")
            }
            totalUncompressed += uncompressedSize

            guard localOffset + 30 <= bytes.count,
                readLE32(bytes, localOffset) == localFileSignature
            else {
                throw ZIPError.invalidArchive("Invalid local file header for \(path)")
            }
            let localFlags = readLE16(bytes, localOffset + 6)
            if (localFlags & encryptedFlag) != 0 {
                throw ZIPError.encryptedEntry(path)
            }
            let localNameLen = Int(readLE16(bytes, localOffset + 26))
            let localExtraLen = Int(readLE16(bytes, localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataEnd <= bytes.count else {
                throw ZIPError.invalidArchive("Local file data truncated for \(path)")
            }

            let rawPayload = Data(bytes[dataStart..<dataEnd])
            let decoded: Data
            switch method {
            case storeMethod:
                decoded = rawPayload
            case deflateMethod:
                guard let codec else {
                    throw ZIPError.missingDeflateCodec
                }
                decoded = try codec.decompress(rawPayload, expectedSize: uncompressedSize)
            default:
                throw ZIPError.unsupportedCompression(method)
            }

            guard decoded.count == uncompressedSize else {
                throw ZIPError.sizeMismatch(path)
            }
            let actualCRC = CRC32.checksum(decoded)
            guard actualCRC == expectedCRC else {
                throw ZIPError.crcMismatch(path)
            }

            entries.append(
                ZIPEntry(
                    path: path,
                    data: decoded,
                    crc32: actualCRC,
                    compressionMethod: method
                )
            )
            cursor = nameEnd + extraLen + commentLen
        }

        return entries
    }

    private static func validatePath(_ path: String) throws {
        if path.isEmpty || path.contains("\0") {
            throw ZIPError.invalidPath(path)
        }
        if path.hasPrefix("/") || path.hasPrefix("\\") {
            throw ZIPError.invalidPath(path)
        }
        if path.contains("\\") {
            throw ZIPError.invalidPath(path)
        }
        // Reject Windows drive-letter prefixes such as "C:/..."
        if path.count >= 2 {
            let chars = Array(path)
            if chars[1] == ":", chars[0].isLetter {
                throw ZIPError.invalidPath(path)
            }
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments where segment == ".." {
            throw ZIPError.invalidPath(path)
        }
    }

    private static func findEndOfCentralDirectory(_ bytes: [UInt8]) throws -> Int {
        guard bytes.count >= 22 else {
            throw ZIPError.invalidArchive("Archive too short")
        }
        let minOffset = max(0, bytes.count - 65_557)
        for offset in stride(from: bytes.count - 22, through: minOffset, by: -1) {
            if readLE32(bytes, offset) == endOfCentralDirSignature {
                let commentLen = Int(readLE16(bytes, offset + 20))
                if offset + 22 + commentLen == bytes.count {
                    return offset
                }
            }
        }
        throw ZIPError.invalidArchive("End of central directory not found")
    }

    @inline(__always)
    private static func readLE16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    @inline(__always)
    private static func readLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    @inline(__always)
    private static func appendLE16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    @inline(__always)
    private static func appendLE32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
