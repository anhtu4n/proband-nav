import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// Cryptographic primitives and checksums for Xiaomi Vela BLE V2 ("miwear-auth")
/// and ProBandNav scene integrity verification.
public enum XiaomiCrypto {

    // MARK: - Checksums (CRC-16/ARC, CRC-32, FNV-1a)

    /// CRC-16/ARC (reflected polynomial 0xA001, init 0x0000).
    /// Check value for ASCII "123456789" is 0xBB3D.
    public static func crc16Arc(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0x0000
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    /// Standard IEEE 802.3 CRC-32 used at the end of Channel-2 RPK upload blobs.
    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }

    /// 32-bit FNV-1a lowercase 8-hex digest matching band-app/src/common/protocol.js `fnv1aHex`.
    public static func fnv1aHex(_ data: Data) -> String {
        var hash: UInt32 = 0x811C_9DC5
        for byte in data {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return String(format: "%08x", hash)
    }

    // MARK: - Hex Helpers

    public static func dataFromHex(_ hex: String) -> Data? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("0x") {
            cleaned = String(cleaned.dropFirst(2))
        }
        guard cleaned.count == 32, cleaned.count % 2 == 0 else { return nil }
        var out = Data(capacity: 16)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let b = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return out
    }

    #if canImport(CryptoKit)
    // MARK: - MD5 (for Xiaomi 22/0 DataUpload header)

    public static func md5(_ data: Data) -> Data {
        Data(Insecure.MD5.hash(data: data))
    }

    // MARK: - HKDF-SHA256 & HMAC-SHA256 ("miwear-auth")

    public struct SessionKeys: Sendable {
        public let decKey: Data         // [0..<16]
        public let encKey: Data         // [16..<32]
        public let decNoncePrefix: Data // [32..<36]
        public let encNoncePrefix: Data // [36..<40]
    }

    public static func deriveSessionKeys(
        authKey: Data,
        phoneNonce: Data,
        bandNonce: Data
    ) -> SessionKeys {
        let salt = phoneNonce + bandNonce
        let info = Data("miwear-auth".utf8)
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: authKey),
            salt: salt,
            info: info,
            outputByteCount: 64
        )
        let raw = derived.withUnsafeBytes { Data($0) }
        return SessionKeys(
            decKey: raw.subdata(in: 0..<16),
            encKey: raw.subdata(in: 16..<32),
            decNoncePrefix: raw.subdata(in: 32..<36),
            encNoncePrefix: raw.subdata(in: 36..<40)
        )
    }

    public static func hmacSHA256(key: Data, message: Data) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))
        return Data(mac)
    }
    #endif

    #if canImport(CommonCrypto)
    // MARK: - Single-Block AES-128-ECB (Building block for CTR and CCM)

    public static func aes128EncryptBlock(key: Data, block: Data) -> Data {
        precondition(key.count == 16 && block.count == 16)
        var out = [UInt8](repeating: 0, count: 16)
        var numBytesEncrypted: size_t = 0
        let status = key.withUnsafeBytes { keyPtr in
            block.withUnsafeBytes { blockPtr in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionECBMode),
                    keyPtr.baseAddress,
                    kCCKeySizeAES128,
                    nil,
                    blockPtr.baseAddress,
                    16,
                    &out,
                    16,
                    &numBytesEncrypted
                )
            }
        }
        precondition(status == kCCSuccess && numBytesEncrypted == 16)
        return Data(out)
    }

    // MARK: - Xiaomi Vela AES-128-CTR (IV = key itself, counter resets per packet)

    public static func aes128CtrTransform(key: Data, payload: Data) -> Data {
        precondition(key.count == 16)
        if payload.isEmpty { return Data() }
        var counter = [UInt8](key)
        var out = [UInt8](repeating: 0, count: payload.count)
        let input = [UInt8](payload)

        var offset = 0
        while offset < input.count {
            let keystream = [UInt8](aes128EncryptBlock(key: key, block: Data(counter)))
            let chunk = min(16, input.count - offset)
            for i in 0..<chunk {
                out[offset + i] = input[offset + i] ^ keystream[i]
            }
            // Increment 128-bit big-endian counter block
            for idx in stride(from: 15, through: 0, by: -1) {
                counter[idx] &+= 1
                if counter[idx] != 0 { break }
            }
            offset += chunk
        }
        return Data(out)
    }

    // MARK: - AES-128-CCM (RFC 3610, 12-byte nonce, 4-byte tag, no AAD) for AppConfirm 1/27

    public static func aes128CcmEncrypt(
        key: Data,
        nonce12: Data,
        plaintext: Data,
        tagLength: Int = 4
    ) -> Data {
        precondition(key.count == 16 && nonce12.count == 12 && tagLength == 4)
        // L = 15 - nonceLen = 3, M' = (tagLen - 2) / 2 = 1, L' = L - 1 = 2
        let flagsB0: UInt8 = UInt8(((tagLength - 2) / 2) << 3) | UInt8(2)
        var b0 = [UInt8](repeating: 0, count: 16)
        b0[0] = flagsB0
        for i in 0..<12 { b0[1 + i] = nonce12[i] }
        let msgLen = plaintext.count
        b0[13] = UInt8((msgLen >> 16) & 0xFF)
        b0[14] = UInt8((msgLen >> 8) & 0xFF)
        b0[15] = UInt8(msgLen & 0xFF)

        // CBC-MAC
        var x = [UInt8](aes128EncryptBlock(key: key, block: Data(b0)))
        let ptBytes = [UInt8](plaintext)
        var pos = 0
        while pos < ptBytes.count {
            var blk = [UInt8](repeating: 0, count: 16)
            let take = min(16, ptBytes.count - pos)
            for i in 0..<take { blk[i] = ptBytes[pos + i] }
            for i in 0..<16 { x[i] ^= blk[i] }
            x = [UInt8](aes128EncryptBlock(key: key, block: Data(x)))
            pos += take
        }
        let rawTag = Array(x[0..<tagLength])

        // Counter blocks A_i: flags = L' = 2 | nonce (12B) | counter (3B big-endian)
        func counterBlock(_ index: Int) -> Data {
            var a = [UInt8](repeating: 0, count: 16)
            a[0] = 2
            for i in 0..<12 { a[1 + i] = nonce12[i] }
            a[13] = UInt8((index >> 16) & 0xFF)
            a[14] = UInt8((index >> 8) & 0xFF)
            a[15] = UInt8(index & 0xFF)
            return Data(a)
        }

        let s0 = [UInt8](aes128EncryptBlock(key: key, block: counterBlock(0)))
        var encryptedTag = [UInt8](repeating: 0, count: tagLength)
        for i in 0..<tagLength { encryptedTag[i] = rawTag[i] ^ s0[i] }

        var ciphertext = [UInt8](repeating: 0, count: ptBytes.count)
        var blockIdx = 1
        pos = 0
        while pos < ptBytes.count {
            let si = [UInt8](aes128EncryptBlock(key: key, block: counterBlock(blockIdx)))
            let take = min(16, ptBytes.count - pos)
            for i in 0..<take { ciphertext[pos + i] = ptBytes[pos + i] ^ si[i] }
            pos += take
            blockIdx += 1
        }
        return Data(ciphertext + encryptedTag)
    }
    #endif
}
