import Foundation

/// Errors thrown while encrypting or decrypting `OHOENC\x01` backup envelopes.
public enum BackupEncryptionError: Error, Sendable, Equatable {
    case invalidPasswordLength
    case invalidIterationCount
    case corruptedHeader
    case authenticationFailed
}

/// Versioned portable backup envelope matching `oho`'s wire format:
/// `OHOENC\x01` (7 bytes) + random salt (16 bytes) + random nonce (12 bytes)
/// + AES-256-GCM ciphertext + authentication tag (16 bytes).
/// The 35-byte header is authenticated as AAD.
public enum BackupEncryption: Sendable {
    public static let magic = Data([0x4F, 0x48, 0x4F, 0x45, 0x4E, 0x43, 0x01])
    public static let saltLength = 16
    public static let nonceLength = 12
    public static let tagLength = 16
    public static let keyLength = 32
    public static let defaultIterations = 600_000
    public static let headerLength = magic.count + saltLength + nonceLength
    public static let minPasswordLength = 8
    public static let maxPasswordLength = 1024

    public static func isEncrypted(_ data: Data) -> Bool {
        guard data.count >= magic.count else { return false }
        return data.prefix(magic.count) == magic
    }

    public static func encrypt(
        _ plaintext: Data,
        password: String,
        iterations: Int = defaultIterations
    ) throws -> Data {
        guard password.count >= minPasswordLength, password.count <= maxPasswordLength else {
            throw BackupEncryptionError.invalidPasswordLength
        }
        guard iterations > 0 else {
            throw BackupEncryptionError.invalidIterationCount
        }

        let salt = randomBytes(count: saltLength)
        let nonce = randomBytes(count: nonceLength)
        var header = Data(capacity: headerLength)
        header.append(magic)
        header.append(salt)
        header.append(nonce)

        let key = PBKDF2.deriveKey(
            password: Data(password.utf8),
            salt: salt,
            iterations: iterations,
            keyByteCount: keyLength
        )
        let sealed = try AESGCM.seal(
            plaintext: plaintext,
            key: key,
            nonce: nonce,
            authenticating: header
        )

        var output = Data(capacity: headerLength + sealed.ciphertext.count + tagLength)
        output.append(header)
        output.append(sealed.ciphertext)
        output.append(sealed.tag)
        return output
    }

    public static func decrypt(
        _ data: Data,
        password: String,
        iterations: Int = defaultIterations
    ) throws -> Data {
        guard isEncrypted(data), data.count >= headerLength + tagLength else {
            throw BackupEncryptionError.corruptedHeader
        }
        guard password.count <= maxPasswordLength else {
            throw BackupEncryptionError.invalidPasswordLength
        }
        guard iterations > 0 else {
            throw BackupEncryptionError.invalidIterationCount
        }

        let start = data.startIndex
        let headerEnd = data.index(start, offsetBy: headerLength)
        let saltStart = data.index(start, offsetBy: magic.count)
        let saltEnd = data.index(saltStart, offsetBy: saltLength)
        let tagStart = data.index(data.endIndex, offsetBy: -tagLength)

        let header = Data(data[start..<headerEnd])
        let salt = Data(data[saltStart..<saltEnd])
        let nonce = Data(data[saltEnd..<headerEnd])
        let ciphertext = Data(data[headerEnd..<tagStart])
        let tag = Data(data[tagStart..<data.endIndex])

        let key = PBKDF2.deriveKey(
            password: Data(password.utf8),
            salt: salt,
            iterations: iterations,
            keyByteCount: keyLength
        )
        do {
            return try AESGCM.open(
                ciphertext: ciphertext,
                tag: tag,
                key: key,
                nonce: nonce,
                authenticating: header
            )
        } catch {
            throw BackupEncryptionError.authenticationFailed
        }
    }

    private static func randomBytes(count: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        for _ in 0..<count {
            bytes.append(UInt8.random(in: 0...255, using: &rng))
        }
        return Data(bytes)
    }
}
