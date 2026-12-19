import Foundation
import OhoCore
import zlib

/// Raw DEFLATE (`windowBits = -MAX_WBITS`) codec backed by Apple's built-in `zlib`
/// for ZIP compression method 8.
public struct ZlibDeflateCodec: DeflateCodec, Sendable {
    private static let chunkSize = 64 * 1024

    public init() {}

    public func compress(_ data: Data) throws -> Data {
        if data.isEmpty {
            return Data()
        }

        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ZIPError.invalidArchive("zlib deflateInit2 failed with status \(initStatus)")
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: Self.chunkSize)

        let result: Int32 = data.withUnsafeBytes { rawInput in
            let inputPtr = rawInput.bindMemory(to: Bytef.self)
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inputPtr.baseAddress)
            stream.avail_in = uInt(rawInput.count)

            var status: Int32 = Z_OK
            repeat {
                buffer.withUnsafeMutableBytes { rawOutput in
                    let outPtr = rawOutput.bindMemory(to: Bytef.self)
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(rawOutput.count)
                    status = deflate(&stream, Z_FINISH)
                    let produced = rawOutput.count - Int(stream.avail_out)
                    if produced > 0, let base = rawOutput.baseAddress {
                        output.append(contentsOf: UnsafeRawBufferPointer(start: base, count: produced))
                    }
                }
            } while status == Z_OK
            return status
        }

        guard result == Z_STREAM_END else {
            throw ZIPError.invalidArchive("zlib deflate failed with status \(result)")
        }
        return output
    }

    public func decompress(_ data: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0 else {
            throw ZIPError.sizeMismatch("Negative expected size: \(expectedSize)")
        }
        if expectedSize == 0 && data.isEmpty {
            return Data()
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ZIPError.invalidArchive("zlib inflateInit2 failed with status \(initStatus)")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(expectedSize, 4 * 1024 * 1024))
        var buffer = [UInt8](repeating: 0, count: Self.chunkSize)

        let result: Int32 = data.withUnsafeBytes { rawInput in
            let inputPtr = rawInput.bindMemory(to: Bytef.self)
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inputPtr.baseAddress)
            stream.avail_in = uInt(rawInput.count)

            var status: Int32 = Z_OK
            repeat {
                var exceeded = false
                buffer.withUnsafeMutableBytes { rawOutput in
                    let outPtr = rawOutput.bindMemory(to: Bytef.self)
                    stream.next_out = outPtr.baseAddress
                    stream.avail_out = uInt(rawOutput.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    let produced = rawOutput.count - Int(stream.avail_out)
                    if produced > 0, let base = rawOutput.baseAddress {
                        if output.count + produced > expectedSize {
                            exceeded = true
                            return
                        }
                        output.append(contentsOf: UnsafeRawBufferPointer(start: base, count: produced))
                    }
                }
                if exceeded {
                    return Z_BUF_ERROR
                }
            } while status == Z_OK
            return status
        }

        guard result == Z_STREAM_END else {
            if result == Z_BUF_ERROR {
                throw ZIPError.sizeMismatch("Inflated data exceeded expected size \(expectedSize)")
            }
            throw ZIPError.invalidArchive("zlib inflate failed with status \(result)")
        }
        guard output.count == expectedSize else {
            throw ZIPError.sizeMismatch("Expected \(expectedSize) bytes, got \(output.count)")
        }
        return output
    }
}
