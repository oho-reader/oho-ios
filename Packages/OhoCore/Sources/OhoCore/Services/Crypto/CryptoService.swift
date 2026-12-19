import Foundation

/// Errors thrown by pure-Swift cryptographic and encoding helpers.
public enum CryptoError: Error, Sendable, Equatable {
    case invalidData(String)
    case invalidKeyLength(Int)
    case invalidBlockLength(Int)
    case invalidPadding
    case invalidNonceLength(Int)
    case invalidTagLength(Int)
    case authenticationFailed
    case limitExceeded(String)
    case busy
    case cancelled
    case unsupported(String)
}

/// Padding mode for AES-ECB operations.
public enum AESPadding: String, Sendable, Equatable {
    case pkcs7
    case none
}

/// Supported strict text-to-bytes encodings for source scripts.
public enum TextEncoding: String, Sendable, Equatable {
    case utf8
    case hex
    case base64
}

// MARK: - Bitwise & Integer Helpers

@inline(__always)
private func rotl32(_ value: UInt32, _ count: UInt32) -> UInt32 {
    (value << count) | (value >> (32 - count))
}

@inline(__always)
private func rotr32(_ value: UInt32, _ count: UInt32) -> UInt32 {
    (value >> count) | (value << (32 - count))
}

@inline(__always)
private func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset])
        | (UInt32(bytes[offset + 1]) << 8)
        | (UInt32(bytes[offset + 2]) << 16)
        | (UInt32(bytes[offset + 3]) << 24)
}

@inline(__always)
private func loadBE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
        | (UInt32(bytes[offset + 1]) << 16)
        | (UInt32(bytes[offset + 2]) << 8)
        | UInt32(bytes[offset + 3])
}

@inline(__always)
private func appendLE32(_ target: inout [UInt8], _ value: UInt32) {
    target.append(UInt8(truncatingIfNeeded: value))
    target.append(UInt8(truncatingIfNeeded: value >> 8))
    target.append(UInt8(truncatingIfNeeded: value >> 16))
    target.append(UInt8(truncatingIfNeeded: value >> 24))
}

@inline(__always)
private func appendBE32(_ target: inout [UInt8], _ value: UInt32) {
    target.append(UInt8(truncatingIfNeeded: value >> 24))
    target.append(UInt8(truncatingIfNeeded: value >> 16))
    target.append(UInt8(truncatingIfNeeded: value >> 8))
    target.append(UInt8(truncatingIfNeeded: value))
}

@inline(__always)
private func appendLE64(_ target: inout [UInt8], _ value: UInt64) {
    for shift in stride(from: 0, through: 56, by: 8) {
        target.append(UInt8(truncatingIfNeeded: value >> shift))
    }
}

@inline(__always)
private func appendBE64(_ target: inout [UInt8], _ value: UInt64) {
    for shift in stride(from: 56, through: 0, by: -8) {
        target.append(UInt8(truncatingIfNeeded: value >> shift))
    }
}

/// Constant-time comparison for equal-length byte buffers.
private func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<lhs.count {
        diff |= lhs[i] ^ rhs[i]
    }
    return diff == 0
}

// MARK: - MD5

/// Pure-Swift MD5 message digest (16-byte output).
public enum MD5: Sendable {
    private static let table: [UInt32] = {
        var values = [UInt32]()
        values.reserveCapacity(64)
        for i in 1...64 {
            let scaled = abs(sin(Double(i))) * 4_294_967_296.0
            values.append(UInt32(scaled.rounded(.towardZero)))
        }
        return values
    }()

    private static let shifts: [UInt32] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ]

    public static func hash(_ data: Data) -> Data {
        var msg = [UInt8](data)
        let bitLength = UInt64(msg.count) &* 8
        msg.append(0x80)
        while msg.count % 64 != 56 {
            msg.append(0)
        }
        appendLE64(&msg, bitLength)

        var h0: UInt32 = 0x6745_2301
        var h1: UInt32 = 0xEFCD_AB89
        var h2: UInt32 = 0x98BA_DCFE
        var h3: UInt32 = 0x1032_5476

        var words = [UInt32](repeating: 0, count: 16)
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            for j in 0..<16 {
                words[j] = loadLE32(msg, chunkStart + j * 4)
            }
            var a = h0
            var b = h1
            var c = h2
            var d = h3
            for i in 0..<64 {
                let f: UInt32
                let g: Int
                switch i {
                case 0..<16:
                    f = (b & c) | (~b & d)
                    g = i
                case 16..<32:
                    f = (d & b) | (~d & c)
                    g = (5 * i + 1) % 16
                case 32..<48:
                    f = b ^ c ^ d
                    g = (3 * i + 5) % 16
                default:
                    f = c ^ (b | ~d)
                    g = (7 * i) % 16
                }
                let temp = d
                d = c
                c = b
                let sum = a &+ f &+ table[i] &+ words[g]
                b = b &+ rotl32(sum, shifts[i])
                a = temp
            }
            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
        }

        var digest = [UInt8]()
        digest.reserveCapacity(16)
        appendLE32(&digest, h0)
        appendLE32(&digest, h1)
        appendLE32(&digest, h2)
        appendLE32(&digest, h3)
        return Data(digest)
    }
}

// MARK: - SHA-256

/// Pure-Swift SHA-256 message digest (32-byte output).
public enum SHA256: Sendable {
    private static func firstPrimes(_ count: Int) -> [Int] {
        var primes = [Int]()
        primes.reserveCapacity(count)
        var candidate = 2
        while primes.count < count {
            var isPrime = true
            for p in primes {
                if p * p > candidate { break }
                if candidate % p == 0 {
                    isPrime = false
                    break
                }
            }
            if isPrime { primes.append(candidate) }
            candidate += 1
        }
        return primes
    }

    private static func fractionalWord(_ value: Double) -> UInt32 {
        let frac = value - floor(value)
        return UInt32((frac * 4_294_967_296.0).rounded(.towardZero))
    }

    private static func cubeRoot(_ n: Double) -> Double {
        var x = pow(n, 1.0 / 3.0)
        for _ in 0..<4 {
            x = (2.0 * x + n / (x * x)) / 3.0
        }
        return x
    }

    private static let initialState: [UInt32] = firstPrimes(8).map {
        fractionalWord(Double($0).squareRoot())
    }

    private static let roundConstants: [UInt32] = firstPrimes(64).map {
        fractionalWord(cubeRoot(Double($0)))
    }

    public static func hash(_ data: Data) -> Data {
        var msg = [UInt8](data)
        let bitLength = UInt64(msg.count) &* 8
        msg.append(0x80)
        while msg.count % 64 != 56 {
            msg.append(0)
        }
        appendBE64(&msg, bitLength)

        var h = initialState
        var w = [UInt32](repeating: 0, count: 64)

        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            for i in 0..<16 {
                w[i] = loadBE32(msg, chunkStart + i * 4)
            }
            for i in 16..<64 {
                let s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h[0]
            var b = h[1]
            var c = h[2]
            var d = h[3]
            var e = h[4]
            var f = h[5]
            var g = h[6]
            var hh = h[7]

            for i in 0..<64 {
                let bigS1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ bigS1 &+ ch &+ roundConstants[i] &+ w[i]
                let bigS0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = bigS0 &+ maj

                hh = g
                g = f
                f = e
                e = d &+ t1
                d = c
                c = b
                b = a
                a = t1 &+ t2
            }

            h[0] = h[0] &+ a
            h[1] = h[1] &+ b
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
            h[4] = h[4] &+ e
            h[5] = h[5] &+ f
            h[6] = h[6] &+ g
            h[7] = h[7] &+ hh
        }

        var digest = [UInt8]()
        digest.reserveCapacity(32)
        for word in h {
            appendBE32(&digest, word)
        }
        return Data(digest)
    }
}

// MARK: - HMAC-SHA256 & PBKDF2

/// Pure-Swift HMAC-SHA256 message authentication code (32-byte output).
public enum HMACSHA256: Sendable {
    private static let blockSize = 64

    public static func authenticate(_ data: Data, key: Data) -> Data {
        var keyBytes = key.count > blockSize ? [UInt8](SHA256.hash(key)) : [UInt8](key)
        if keyBytes.count < blockSize {
            keyBytes.append(contentsOf: repeatElement(0, count: blockSize - keyBytes.count))
        }
        var inner = Data(capacity: blockSize + data.count)
        var outer = Data(capacity: blockSize + 32)
        for byte in keyBytes {
            inner.append(byte ^ 0x36)
        }
        inner.append(data)
        let innerHash = SHA256.hash(inner)
        for byte in keyBytes {
            outer.append(byte ^ 0x5C)
        }
        outer.append(innerHash)
        return SHA256.hash(outer)
    }
}

/// Pure-Swift PBKDF2 key derivation using HMAC-SHA256.
public enum PBKDF2: Sendable {
    public static func deriveKey(
        password: Data,
        salt: Data,
        iterations: Int,
        keyByteCount: Int
    ) -> Data {
        guard iterations > 0, keyByteCount > 0 else { return Data() }
        let hashLength = 32
        let blockCount = (keyByteCount + hashLength - 1) / hashLength
        var derived = Data(capacity: blockCount * hashLength)

        for blockIndex in 1...blockCount {
            var initial = salt
            var indexBytes = [UInt8]()
            indexBytes.reserveCapacity(4)
            appendBE32(&indexBytes, UInt32(blockIndex))
            initial.append(contentsOf: indexBytes)

            var u = [UInt8](HMACSHA256.authenticate(initial, key: password))
            var t = u
            if iterations > 1 {
                for _ in 2...iterations {
                    u = [UInt8](HMACSHA256.authenticate(Data(u), key: password))
                    for j in 0..<hashLength {
                        t[j] ^= u[j]
                    }
                }
            }
            derived.append(contentsOf: t)
        }

        return derived.prefix(keyByteCount)
    }
}

// MARK: - AES (128/192/256-bit ECB)

/// Pure-Swift AES block cipher supporting 128/192/256-bit keys.
public enum AES: Sendable {
    @inline(__always)
    private static func gfMul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var x = a
        var y = b
        var result: UInt8 = 0
        for _ in 0..<8 {
            if (y & 1) != 0 { result ^= x }
            let high = x & 0x80
            x <<= 1
            if high != 0 { x ^= 0x1B }
            y >>= 1
        }
        return result
    }

    private static func gfInverse(_ a: UInt8) -> UInt8 {
        guard a != 0 else { return 0 }
        var result: UInt8 = 1
        var base = a
        var exp = 254
        while exp > 0 {
            if (exp & 1) != 0 { result = gfMul(result, base) }
            base = gfMul(base, base)
            exp >>= 1
        }
        return result
    }

    fileprivate static let sBox: [UInt8] = (0..<256).map { i in
        let b = gfInverse(UInt8(i))
        let r1 = (b << 1) | (b >> 7)
        let r2 = (b << 2) | (b >> 6)
        let r3 = (b << 3) | (b >> 5)
        let r4 = (b << 4) | (b >> 4)
        return b ^ r1 ^ r2 ^ r3 ^ r4 ^ 0x63
    }

    private static let invSBox: [UInt8] = {
        var inv = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 {
            inv[Int(sBox[i])] = UInt8(i)
        }
        return inv
    }()

    private static let rcon: [UInt8] = {
        var values = [UInt8](repeating: 0, count: 16)
        var current: UInt8 = 1
        for i in 1..<16 {
            values[i] = current
            current = gfMul(current, 0x02)
        }
        return values
    }()

    fileprivate struct ExpandedKey: Sendable {
        let rounds: Int
        let words: [UInt32]

        init(key: [UInt8]) throws {
            let nk: Int
            switch key.count {
            case 16:
                nk = 4
                rounds = 10
            case 24:
                nk = 6
                rounds = 12
            case 32:
                nk = 8
                rounds = 14
            default: throw CryptoError.invalidKeyLength(key.count)
            }
            let totalWords = 4 * (rounds + 1)
            var w = [UInt32](repeating: 0, count: totalWords)
            for i in 0..<nk {
                w[i] = loadBE32(key, i * 4)
            }
            for i in nk..<totalWords {
                var temp = w[i - 1]
                if i % nk == 0 {
                    temp = rotl32(temp, 8)
                    temp = Self.subWord(temp) ^ (UInt32(rcon[i / nk]) << 24)
                } else if nk > 6 && i % nk == 4 {
                    temp = Self.subWord(temp)
                }
                w[i] = w[i - nk] ^ temp
            }
            self.words = w
        }

        private static func subWord(_ word: UInt32) -> UInt32 {
            (UInt32(sBox[Int((word >> 24) & 0xFF)]) << 24)
                | (UInt32(sBox[Int((word >> 16) & 0xFF)]) << 16)
                | (UInt32(sBox[Int((word >> 8) & 0xFF)]) << 8)
                | UInt32(sBox[Int(word & 0xFF)])
        }

        func encryptBlock(_ input: [UInt8]) -> [UInt8] {
            var state = input
            addRoundKey(&state, round: 0)
            for round in 1..<rounds {
                for i in 0..<16 { state[i] = sBox[Int(state[i])] }
                shiftRows(&state)
                mixColumns(&state)
                addRoundKey(&state, round: round)
            }
            for i in 0..<16 { state[i] = sBox[Int(state[i])] }
            shiftRows(&state)
            addRoundKey(&state, round: rounds)
            return state
        }

        func decryptBlock(_ input: [UInt8]) -> [UInt8] {
            var state = input
            addRoundKey(&state, round: rounds)
            for round in stride(from: rounds - 1, through: 1, by: -1) {
                invShiftRows(&state)
                for i in 0..<16 { state[i] = invSBox[Int(state[i])] }
                addRoundKey(&state, round: round)
                invMixColumns(&state)
            }
            invShiftRows(&state)
            for i in 0..<16 { state[i] = invSBox[Int(state[i])] }
            addRoundKey(&state, round: 0)
            return state
        }

        private func addRoundKey(_ state: inout [UInt8], round: Int) {
            for col in 0..<4 {
                let w = words[round * 4 + col]
                state[col * 4] ^= UInt8(truncatingIfNeeded: w >> 24)
                state[col * 4 + 1] ^= UInt8(truncatingIfNeeded: w >> 16)
                state[col * 4 + 2] ^= UInt8(truncatingIfNeeded: w >> 8)
                state[col * 4 + 3] ^= UInt8(truncatingIfNeeded: w)
            }
        }

        private func shiftRows(_ s: inout [UInt8]) {
            let t = s
            s[1] = t[5]
            s[5] = t[9]
            s[9] = t[13]
            s[13] = t[1]
            s[2] = t[10]
            s[6] = t[14]
            s[10] = t[2]
            s[14] = t[6]
            s[3] = t[15]
            s[7] = t[3]
            s[11] = t[7]
            s[15] = t[11]
        }

        private func invShiftRows(_ s: inout [UInt8]) {
            let t = s
            s[5] = t[1]
            s[9] = t[5]
            s[13] = t[9]
            s[1] = t[13]
            s[10] = t[2]
            s[14] = t[6]
            s[2] = t[10]
            s[6] = t[14]
            s[15] = t[3]
            s[3] = t[7]
            s[7] = t[11]
            s[11] = t[15]
        }

        private func mixColumns(_ s: inout [UInt8]) {
            for col in 0..<4 {
                let i = col * 4
                let a0 = s[i]
                let a1 = s[i + 1]
                let a2 = s[i + 2]
                let a3 = s[i + 3]
                s[i] = gfMul(a0, 2) ^ gfMul(a1, 3) ^ a2 ^ a3
                s[i + 1] = a0 ^ gfMul(a1, 2) ^ gfMul(a2, 3) ^ a3
                s[i + 2] = a0 ^ a1 ^ gfMul(a2, 2) ^ gfMul(a3, 3)
                s[i + 3] = gfMul(a0, 3) ^ a1 ^ a2 ^ gfMul(a3, 2)
            }
        }

        private func invMixColumns(_ s: inout [UInt8]) {
            for col in 0..<4 {
                let i = col * 4
                let a0 = s[i]
                let a1 = s[i + 1]
                let a2 = s[i + 2]
                let a3 = s[i + 3]
                s[i] = gfMul(a0, 14) ^ gfMul(a1, 11) ^ gfMul(a2, 13) ^ gfMul(a3, 9)
                s[i + 1] = gfMul(a0, 9) ^ gfMul(a1, 14) ^ gfMul(a2, 11) ^ gfMul(a3, 13)
                s[i + 2] = gfMul(a0, 13) ^ gfMul(a1, 9) ^ gfMul(a2, 14) ^ gfMul(a3, 11)
                s[i + 3] = gfMul(a0, 11) ^ gfMul(a1, 13) ^ gfMul(a2, 9) ^ gfMul(a3, 14)
            }
        }
    }

    public static func ecbEncrypt(
        data: Data,
        key: Data,
        padding: AESPadding = .pkcs7
    ) throws -> Data {
        let expanded = try ExpandedKey(key: [UInt8](key))
        var input = [UInt8](data)
        switch padding {
        case .none:
            guard input.count % 16 == 0 else {
                throw CryptoError.invalidBlockLength(input.count)
            }
        case .pkcs7:
            let padLen = 16 - (input.count % 16)
            input.append(contentsOf: repeatElement(UInt8(padLen), count: padLen))
        }
        var output = [UInt8]()
        output.reserveCapacity(input.count)
        for offset in stride(from: 0, to: input.count, by: 16) {
            let block = Array(input[offset..<(offset + 16)])
            output.append(contentsOf: expanded.encryptBlock(block))
        }
        return Data(output)
    }

    public static func ecbDecrypt(
        data: Data,
        key: Data,
        padding: AESPadding = .pkcs7
    ) throws -> Data {
        let expanded = try ExpandedKey(key: [UInt8](key))
        let input = [UInt8](data)
        guard input.count % 16 == 0 else {
            throw CryptoError.invalidBlockLength(input.count)
        }
        if padding == .pkcs7 && input.isEmpty {
            throw CryptoError.invalidPadding
        }
        var output = [UInt8]()
        output.reserveCapacity(input.count)
        for offset in stride(from: 0, to: input.count, by: 16) {
            let block = Array(input[offset..<(offset + 16)])
            output.append(contentsOf: expanded.decryptBlock(block))
        }
        if padding == .none {
            return Data(output)
        }
        let padLen = Int(output[output.count - 1])
        guard padLen >= 1 && padLen <= 16 && padLen <= output.count else {
            throw CryptoError.invalidPadding
        }
        for i in (output.count - padLen)..<output.count {
            if output[i] != UInt8(padLen) {
                throw CryptoError.invalidPadding
            }
        }
        return Data(output.prefix(output.count - padLen))
    }
}

// MARK: - AES-256-GCM

/// Pure-Swift AES-256-GCM authenticated encryption (12-byte nonce, 16-byte tag).
public enum AESGCM: Sendable {
    public static let nonceLength = 12
    public static let tagLength = 16

    public static func seal(
        plaintext: Data,
        key: Data,
        nonce: Data,
        authenticating aad: Data = Data()
    ) throws -> (ciphertext: Data, tag: Data) {
        guard key.count == 32 else { throw CryptoError.invalidKeyLength(key.count) }
        guard nonce.count == nonceLength else { throw CryptoError.invalidNonceLength(nonce.count) }

        let expanded = try AES.ExpandedKey(key: [UInt8](key))
        let h = expanded.encryptBlock([UInt8](repeating: 0, count: 16))
        let j0 = [UInt8](nonce) + [0, 0, 0, 1]

        let ciphertext = ctrTransform(
            input: [UInt8](plaintext),
            expanded: expanded,
            initialCounter: inc32(j0)
        )
        let s = ghash(h: h, aad: [UInt8](aad), ciphertext: ciphertext)
        let tagMask = expanded.encryptBlock(j0)
        let tag = zip(s, tagMask).map { $0 ^ $1 }
        return (Data(ciphertext), Data(tag))
    }

    public static func open(
        ciphertext: Data,
        tag: Data,
        key: Data,
        nonce: Data,
        authenticating aad: Data = Data()
    ) throws -> Data {
        guard key.count == 32 else { throw CryptoError.invalidKeyLength(key.count) }
        guard nonce.count == nonceLength else { throw CryptoError.invalidNonceLength(nonce.count) }
        guard tag.count == tagLength else { throw CryptoError.invalidTagLength(tag.count) }

        let expanded = try AES.ExpandedKey(key: [UInt8](key))
        let h = expanded.encryptBlock([UInt8](repeating: 0, count: 16))
        let j0 = [UInt8](nonce) + [0, 0, 0, 1]
        let cipherBytes = [UInt8](ciphertext)

        let s = ghash(h: h, aad: [UInt8](aad), ciphertext: cipherBytes)
        let tagMask = expanded.encryptBlock(j0)
        let expectedTag = zip(s, tagMask).map { $0 ^ $1 }
        guard constantTimeEqual(expectedTag, [UInt8](tag)) else {
            throw CryptoError.authenticationFailed
        }

        let plaintext = ctrTransform(
            input: cipherBytes,
            expanded: expanded,
            initialCounter: inc32(j0)
        )
        return Data(plaintext)
    }

    private static func inc32(_ block: [UInt8]) -> [UInt8] {
        var result = block
        let counter = loadBE32(result, 12) &+ 1
        result[12] = UInt8(truncatingIfNeeded: counter >> 24)
        result[13] = UInt8(truncatingIfNeeded: counter >> 16)
        result[14] = UInt8(truncatingIfNeeded: counter >> 8)
        result[15] = UInt8(truncatingIfNeeded: counter)
        return result
    }

    private static func ctrTransform(
        input: [UInt8],
        expanded: AES.ExpandedKey,
        initialCounter: [UInt8]
    ) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count)
        var counter = initialCounter
        var offset = 0
        while offset < input.count {
            let keystream = expanded.encryptBlock(counter)
            let count = min(16, input.count - offset)
            for i in 0..<count {
                output[offset + i] = input[offset + i] ^ keystream[i]
            }
            counter = inc32(counter)
            offset += count
        }
        return output
    }

    private static func ghash(h: [UInt8], aad: [UInt8], ciphertext: [UInt8]) -> [UInt8] {
        var y = [UInt8](repeating: 0, count: 16)
        let hPair = toUInt64Pair(h)

        func processPadded(_ bytes: [UInt8]) {
            var offset = 0
            while offset < bytes.count {
                let end = min(offset + 16, bytes.count)
                for i in 0..<(end - offset) {
                    y[i] ^= bytes[offset + i]
                }
                y = gf128Mul(y, hPair)
                offset += 16
            }
        }

        processPadded(aad)
        processPadded(ciphertext)

        var lengths = [UInt8]()
        lengths.reserveCapacity(16)
        appendBE64(&lengths, UInt64(aad.count) &* 8)
        appendBE64(&lengths, UInt64(ciphertext.count) &* 8)
        for i in 0..<16 { y[i] ^= lengths[i] }
        return gf128Mul(y, hPair)
    }

    private static func toUInt64Pair(_ bytes: [UInt8]) -> (hi: UInt64, lo: UInt64) {
        var hi: UInt64 = 0
        var lo: UInt64 = 0
        for i in 0..<8 {
            hi = (hi << 8) | UInt64(bytes[i])
            lo = (lo << 8) | UInt64(bytes[i + 8])
        }
        return (hi, lo)
    }

    private static func gf128Mul(_ xBytes: [UInt8], _ y: (hi: UInt64, lo: UInt64)) -> [UInt8] {
        var vHi = y.hi
        var vLo = y.lo
        var zHi: UInt64 = 0
        var zLo: UInt64 = 0

        for byteIndex in 0..<16 {
            let byte = xBytes[byteIndex]
            for bit in (0..<8).reversed() {
                if ((byte >> bit) & 1) != 0 {
                    zHi ^= vHi
                    zLo ^= vLo
                }
                let lsb = vLo & 1
                vLo = (vLo >> 1) | (vHi << 63)
                vHi >>= 1
                if lsb != 0 {
                    vHi ^= 0xE100_0000_0000_0000
                }
            }
        }

        var result = [UInt8]()
        result.reserveCapacity(16)
        appendBE64(&result, zHi)
        appendBE64(&result, zLo)
        return result
    }
}

// MARK: - Strict Crypto Encoding

/// Strict encoding/decoding matching `oho`'s source crypto contract.
public enum CryptoEncoding: Sendable {
    public static func encode(_ text: String, encoding: TextEncoding) throws -> Data {
        switch encoding {
        case .utf8:
            return Data(text.utf8)
        case .hex:
            let bytes = Array(text.utf8)
            guard bytes.count.isMultiple(of: 2) else {
                throw CryptoError.invalidData("Hex string must have even length")
            }
            var out = Data(capacity: bytes.count / 2)
            for i in stride(from: 0, to: bytes.count, by: 2) {
                guard let high = hexNibble(bytes[i]), let low = hexNibble(bytes[i + 1]) else {
                    throw CryptoError.invalidData("Invalid hex character")
                }
                out.append((high << 4) | low)
            }
            return out
        case .base64:
            let bytes = Array(text.utf8)
            guard bytes.count.isMultiple(of: 4) else {
                throw CryptoError.invalidData("Invalid base64 length")
            }
            guard isStrictBase64(bytes) else {
                throw CryptoError.invalidData("Invalid base64 text")
            }
            guard let decoded = Data(base64Encoded: text) else {
                throw CryptoError.invalidData("Invalid base64 text")
            }
            return decoded
        }
    }

    public static func decode(_ data: Data, encoding: TextEncoding) throws -> String {
        switch encoding {
        case .utf8:
            guard let text = String(data: data, encoding: .utf8) else {
                throw CryptoError.invalidData("Invalid UTF-8 bytes")
            }
            return text
        case .hex:
            let digits: [Character] = [
                "0", "1", "2", "3", "4", "5", "6", "7",
                "8", "9", "a", "b", "c", "d", "e", "f",
            ]
            var result = String()
            result.reserveCapacity(data.count * 2)
            for byte in data {
                result.append(digits[Int(byte >> 4)])
                result.append(digits[Int(byte & 0x0F)])
            }
            return result
        case .base64:
            return data.base64EncodedString()
        }
    }

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return nil
        }
    }

    private static func isStrictBase64(_ bytes: [UInt8]) -> Bool {
        if bytes.isEmpty { return true }
        var padding = 0
        for i in bytes.indices {
            let b = bytes[i]
            let isAlphaNum =
                (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || (b >= 0x30 && b <= 0x39)
                || b == 0x2B  // '+'
                || b == 0x2F  // '/'
            if isAlphaNum {
                if padding > 0 { return false }
            } else if b == 0x3D {  // '='
                padding += 1
                if padding > 2 || i < bytes.count - 2 { return false }
            } else {
                return false
            }
        }
        return true
    }
}

// MARK: - Source Crypto Service

/// Bounded crypto execution service for source scripts.
/// Enforces 8 MiB byte input limit, 16 Mi char text limit, and a queue limit of 4.
public actor SourceCryptoService {
    public static let shared = SourceCryptoService()
    public static let maxBytes = 8 * 1024 * 1024
    public static let maxTextCharacters = 16 * 1024 * 1024
    public static let maxQueuedOperations = 4

    private var pending = 0
    private var closed = false
    private var tail: Task<Void, Never>?

    public init() {}

    public func close() {
        closed = true
    }

    public func encode(_ text: String, encoding: TextEncoding = .utf8) async throws -> Data {
        try checkOpen()
        guard text.utf16.count <= Self.maxTextCharacters else {
            throw CryptoError.limitExceeded("Text input too large")
        }
        return try await enqueue {
            let data = try CryptoEncoding.encode(text, encoding: encoding)
            guard data.count <= Self.maxBytes else {
                throw CryptoError.limitExceeded("Byte output too large")
            }
            return data
        }
    }

    public func decode(_ data: Data, encoding: TextEncoding = .utf8) async throws -> String {
        try checkOpenAndLimit(data)
        return try await enqueue {
            try CryptoEncoding.decode(data, encoding: encoding)
        }
    }

    public func md5(_ data: Data) async throws -> Data {
        try checkOpenAndLimit(data)
        return try await enqueue {
            MD5.hash(data)
        }
    }

    public func sha256(_ data: Data) async throws -> Data {
        try checkOpenAndLimit(data)
        return try await enqueue {
            SHA256.hash(data)
        }
    }

    public func hmacSHA256(_ data: Data, key: Data) async throws -> Data {
        try checkOpenAndLimit(data)
        guard key.count <= Self.maxBytes else {
            throw CryptoError.limitExceeded("Key input too large")
        }
        return try await enqueue {
            HMACSHA256.authenticate(data, key: key)
        }
    }

    public func aesECBDecrypt(
        _ data: Data,
        key: Data,
        padding: AESPadding = .pkcs7
    ) async throws -> Data {
        try checkOpenAndLimit(data)
        guard key.count <= 32 else {
            throw CryptoError.limitExceeded("AES key too large")
        }
        return try await enqueue {
            try AES.ecbDecrypt(data: data, key: key, padding: padding)
        }
    }

    private func checkOpen() throws {
        if closed {
            throw CryptoError.cancelled
        }
    }

    private func checkOpenAndLimit(_ data: Data) throws {
        try checkOpen()
        guard data.count <= Self.maxBytes else {
            throw CryptoError.limitExceeded("Byte input too large")
        }
    }

    private func enqueue<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        guard pending < Self.maxQueuedOperations else {
            throw CryptoError.busy
        }
        pending += 1
        defer { pending -= 1 }

        let previous = tail
        let job = Task.detached(priority: .userInitiated) { () throws -> T in
            await previous?.value
            return try work()
        }
        tail = Task.detached {
            _ = try? await job.value
        }
        return try await job.value
    }
}
