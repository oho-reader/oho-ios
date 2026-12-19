import Foundation
import Testing

@testable import OhoCore

@Suite("Crypto, BackupEncryption, ZIPArchive & ComicInfoXML")
struct CryptoArchiveTests {
    private func hex(_ data: Data) throws -> String {
        try CryptoEncoding.decode(data, encoding: .hex)
    }

    private func unhex(_ string: String) throws -> Data {
        try CryptoEncoding.encode(string, encoding: .hex)
    }

    // MARK: - MD5 / SHA-256 / HMAC-SHA256 / PBKDF2

    @Test("MD5 matches known digests")
    func md5Vectors() throws {
        #expect(try hex(MD5.hash(Data())) == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(try hex(MD5.hash(Data("abc".utf8))) == "900150983cd24fb0d6963f7d28e17f72")
        #expect(
            try hex(MD5.hash(Data("message digest".utf8)))
                == "f96b697d7cb7938d525a2f31aaf161d0"
        )
    }

    @Test("SHA-256 matches known digests")
    func sha256Vectors() throws {
        #expect(
            try hex(SHA256.hash(Data()))
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        #expect(
            try hex(SHA256.hash(Data("abc".utf8)))
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    @Test("HMAC-SHA256 matches RFC 4231 test cases")
    func hmacSHA256Vectors() throws {
        let key = Data(repeating: 0x0B, count: 20)
        let msg = Data("Hi There".utf8)
        let mac = HMACSHA256.authenticate(msg, key: key)
        #expect(
            try hex(mac)
                == "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        )

        let jefeKey = Data("Jefe".utf8)
        let jefeMsg = Data("what do ya want for nothing?".utf8)
        let jefeMac = HMACSHA256.authenticate(jefeMsg, key: jefeKey)
        #expect(
            try hex(jefeMac)
                == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        )
    }

    @Test("PBKDF2-HMAC-SHA256 matches RFC 6070 / RFC 7914 vector")
    func pbkdf2Vectors() throws {
        let derived1 = PBKDF2.deriveKey(
            password: Data("password".utf8),
            salt: Data("salt".utf8),
            iterations: 1,
            keyByteCount: 32
        )
        #expect(
            try hex(derived1)
                == "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"
        )

        let derived2 = PBKDF2.deriveKey(
            password: Data("password".utf8),
            salt: Data("salt".utf8),
            iterations: 2,
            keyByteCount: 32
        )
        #expect(
            try hex(derived2)
                == "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43"
        )
    }

    // MARK: - AES-ECB & AES-256-GCM

    @Test("AES-128-ECB and AES-256-ECB match NIST FIPS 197 vectors")
    func aesECBVectors() throws {
        let key128 = try unhex("000102030405060708090a0b0c0d0e0f")
        let pt = try unhex("00112233445566778899aabbccddeeff")
        let ct128 = try AES.ecbEncrypt(data: pt, key: key128, padding: .none)
        #expect(try hex(ct128) == "69c4e0d86a7b0430d8cdb78070b4c55a")
        #expect(try AES.ecbDecrypt(data: ct128, key: key128, padding: .none) == pt)

        let key256 = try unhex(
            "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
        )
        let ct256 = try AES.ecbEncrypt(data: pt, key: key256, padding: .none)
        #expect(try hex(ct256) == "8ea2b7ca516745bfeafc49904b496089")
        #expect(try AES.ecbDecrypt(data: ct256, key: key256, padding: .none) == pt)

        // PKCS#7 roundtrip across non-block-aligned length
        let message = Data("hello comic reader!".utf8)
        let paddedCT = try AES.ecbEncrypt(data: message, key: key256, padding: .pkcs7)
        #expect(paddedCT.count == 32)
        #expect(try AES.ecbDecrypt(data: paddedCT, key: key256, padding: .pkcs7) == message)
    }

    @Test("AES-256-GCM matches NIST vector and rejects tampering")
    func aesGCMVectorsAndTamperDetection() throws {
        let zeroKey = Data(repeating: 0, count: 32)
        let zeroNonce = Data(repeating: 0, count: 12)
        let emptySealed = try AESGCM.seal(plaintext: Data(), key: zeroKey, nonce: zeroNonce)
        #expect(emptySealed.ciphertext.isEmpty)
        #expect(try hex(emptySealed.tag) == "530f8afbc74536b9a963b4f1c4cb738b")

        let key = try unhex(
            "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308"
        )
        let nonce = try unhex("cafebabefacedbaddecaf888")
        let aad = Data("oho-header-aad".utf8)
        let plaintext = Data("Secret comic backup payload".utf8)
        let sealed = try AESGCM.seal(
            plaintext: plaintext,
            key: key,
            nonce: nonce,
            authenticating: aad
        )
        let opened = try AESGCM.open(
            ciphertext: sealed.ciphertext,
            tag: sealed.tag,
            key: key,
            nonce: nonce,
            authenticating: aad
        )
        #expect(opened == plaintext)

        // Tampered tag fails authentication
        var badTag = sealed.tag
        badTag[0] ^= 0x01
        #expect(throws: CryptoError.authenticationFailed) {
            try AESGCM.open(
                ciphertext: sealed.ciphertext,
                tag: badTag,
                key: key,
                nonce: nonce,
                authenticating: aad
            )
        }

        // Tampered AAD fails authentication
        #expect(throws: CryptoError.authenticationFailed) {
            try AESGCM.open(
                ciphertext: sealed.ciphertext,
                tag: sealed.tag,
                key: key,
                nonce: nonce,
                authenticating: Data("tampered-aad".utf8)
            )
        }
    }

    // MARK: - Strict Encoding

    @Test("CryptoEncoding validates strict base64 and hex")
    func encodingValidation() throws {
        let raw = Data([0xDE, 0xAD, 0xBE, 0xEF])
        #expect(try CryptoEncoding.decode(raw, encoding: .hex) == "deadbeef")
        #expect(try CryptoEncoding.encode("DEADBEEF", encoding: .hex) == raw)
        #expect(try CryptoEncoding.encode("deadbeef", encoding: .hex) == raw)

        #expect(throws: CryptoError.self) {
            try CryptoEncoding.encode("abc", encoding: .hex)
        }
        #expect(throws: CryptoError.self) {
            try CryptoEncoding.encode("YWJj\n", encoding: .base64)
        }
        #expect(throws: CryptoError.self) {
            try CryptoEncoding.encode("YWJj==", encoding: .base64)
        }
        #expect(try CryptoEncoding.encode("YWJj", encoding: .base64) == Data("abc".utf8))
    }

    // MARK: - BackupEncryption

    @Test("BackupEncryption roundtrip, header check, and tamper rejection")
    func backupEncryptionRoundtrip() throws {
        let payload = Data("{\"comics\":[1,2,3]}".utf8)
        let password = "correct-horse-battery"
        let encrypted = try BackupEncryption.encrypt(payload, password: password, iterations: 100)

        #expect(BackupEncryption.isEncrypted(encrypted))
        #expect(encrypted.prefix(7) == Data([0x4F, 0x48, 0x4F, 0x45, 0x4E, 0x43, 0x01]))
        #expect(encrypted.count == 35 + payload.count + 16)

        let decrypted = try BackupEncryption.decrypt(encrypted, password: password, iterations: 100)
        #expect(decrypted == payload)

        #expect(throws: BackupEncryptionError.invalidPasswordLength) {
            try BackupEncryption.encrypt(payload, password: "short", iterations: 100)
        }
        #expect(throws: BackupEncryptionError.authenticationFailed) {
            try BackupEncryption.decrypt(encrypted, password: "wrong-password-123", iterations: 100)
        }

        var tampered = encrypted
        tampered[40] ^= 0xFF
        #expect(throws: BackupEncryptionError.authenticationFailed) {
            try BackupEncryption.decrypt(tampered, password: password, iterations: 100)
        }
    }

    // MARK: - ZIPArchive

    @Test("ZIPArchive roundtrip, CRC32 check, and path traversal rejection")
    func zipArchiveRoundtripAndSafety() throws {
        let entries: [(path: String, data: Data)] = [
            ("backup.json", Data("{\"version\":1}".utf8)),
            ("pages/001.txt", Data("page one".utf8)),
        ]
        let archive = try ZIPArchive.write(entries: entries)
        let readBack = try ZIPArchive.read(archive)
        #expect(readBack.count == 2)
        #expect(readBack[0].path == "backup.json")
        #expect(readBack[0].data == entries[0].data)
        #expect(readBack[1].path == "pages/001.txt")
        #expect(readBack[1].data == entries[1].data)

        // Corrupt a byte inside the first entry's payload to trigger CRC mismatch
        var corrupted = archive
        let payloadOffset = 30 + "backup.json".utf8.count
        corrupted[payloadOffset] ^= 0x01
        #expect(throws: ZIPError.crcMismatch("backup.json")) {
            try ZIPArchive.read(corrupted)
        }

        // Path traversal rejected on write
        #expect(throws: ZIPError.invalidPath("../evil.txt")) {
            try ZIPArchive.write(entries: [("../evil.txt", Data("x".utf8))])
        }
        #expect(throws: ZIPError.invalidPath("/abs/path.txt")) {
            try ZIPArchive.write(entries: [("/abs/path.txt", Data("x".utf8))])
        }
    }

    // MARK: - ComicInfoXML

    @Test("ComicInfoXML serialize/parse roundtrip, UTF-16 BOM, and DTD rejection")
    func comicInfoXMLRoundtripAndSafety() throws {
        let original = ComicInfoData(
            title: "Chapter 1 & 2 <Special>",
            summary: "A hero's \"journey\" begins.",
            writer: "Alice",
            penciller: "Bob",
            genre: "Adventure",
            tags: "fantasy, action",
            series: "Star Quest",
            number: "1",
            volume: "1",
            web: "https://example.com/comic/1"
        )
        let xmlData = ComicInfoXML.serialize(original)
        let parsed = try ComicInfoXML.parse(xmlData)
        #expect(parsed == original)

        // UTF-16 LE BOM support
        let utf8String = String(decoding: xmlData, as: UTF8.self)
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(contentsOf: utf8String.data(using: .utf16LittleEndian) ?? Data())
        let parsedUTF16 = try ComicInfoXML.parse(utf16Data)
        #expect(parsedUTF16 == original)

        // Reject DTD and ENTITY
        let dtd = Data("<!DOCTYPE foo [<!ENTITY x \"y\">]><ComicInfo><Title>&x;</Title></ComicInfo>".utf8)
        #expect(throws: ComicInfoError.forbiddenDTDOrEntity) {
            try ComicInfoXML.parse(dtd)
        }
    }
}
