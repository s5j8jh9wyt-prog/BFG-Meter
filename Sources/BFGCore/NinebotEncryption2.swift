import Foundation

/// Ninebot Encryption2 — the vehicle authentication / frame cipher used by
/// Ninebot dashboards and BLE modules.
///
/// Frame layout on the wire (after `encryptFrame`):
///
///     [0..2]  plaintext header (5A A5, direction/board byte)
///     [3..n]  body XORed with AES-128 in custom CTR mode
///     [n..n4] 4-byte MAC
///     [n4..n6] 2-byte big-endian counter
///
/// Which is to say the counter travels **last**, not first.
///
/// Derivation:
///   * initial mask = AES128(sha1(bluetoothName[0..16] + APK_CONSTANT)[0..16], APK_CONSTANT)
///   * session key  = sha1(password[0..16] + authParameter[0..16])[0..16]
public final class NinebotEncryption2 {
    /// Fixed 16-byte constant baked into the official apps.
    public static let apkConstant: [UInt8] = [
        0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
        0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D,
    ]

    public private(set) var authParameter: [UInt8]?
    private var sessionCipher: AES128?
    private var sessionKeyCopy: [UInt8]?
    private let initialCipher: AES128
    private let initialMask: [UInt8]
    public let fallbackPassword: [UInt8]

    /// - Parameter bluetoothName: the BLE advertised name (usually the vehicle SN).
    public init(bluetoothName: String) {
        let ascii = Array(bluetoothName.utf8)
        var first16 = [UInt8](repeating: 0, count: 16)
        for i in 0..<min(16, ascii.count) { first16[i] = ascii[i] }

        let fallback = ascii.count > 16 ? Array(ascii.suffix(16)) : first16

        let keyDigest = SHA1.hash(first16 + Self.apkConstant)
        let cipher = AES128(key: Array(keyDigest[0..<16]))
        let mask = cipher.encryptBlock(Self.apkConstant)

        self.initialCipher = cipher
        self.initialMask = mask
        self.fallbackPassword = fallback
    }

    // MARK: - Session

    /// Establishes the session key from a known password and the vehicle's auth parameter.
    public func establish(password: [UInt8], authParameter: [UInt8]) throws {
        guard password.count == 16 else { throw Encryption2Error.badPasswordLength }
        guard authParameter.count == 16 else { throw Encryption2Error.badAuthParameterLength }
        let digest = SHA1.hash(password + authParameter)
        let key = Array(digest[0..<16])
        sessionCipher = AES128(key: key)
        sessionKeyCopy = key
        self.authParameter = authParameter
    }

    /// Pairing uses the derived fallback password instead of a known one.
    public func establishPairing(authParameter: [UInt8]) throws {
        try establish(password: fallbackPassword, authParameter: authParameter)
    }

    public var hasSession: Bool { sessionCipher != nil && authParameter != nil }

    // MARK: - Test access

    /// Exposed only so the conformance suite can compare against reference
    /// vectors. Not used by the app.
    var initialMaskForTesting: [UInt8] { initialMask }

    /// The 16-byte session key, or nil before `establish` is called.
    var sessionKeyForTesting: [UInt8]? { sessionKeyCopy }

    // MARK: - Initial (unencrypted-session) frames

    /// Wraps a plain frame with the initial mask and a complemented checksum.
    /// Sent before the session exists (0x04 auth-parameter read, pairing requests).
    public func encryptInitial(_ plain: [UInt8]) throws -> [UInt8] {
        guard plain.count >= 3 else { throw Encryption2Error.frameTooShort }
        let bodyLength = plain.count - 3
        var out = [UInt8](repeating: 0, count: plain.count + 6)
        out[0] = plain[0]
        out[1] = plain[1]
        out[2] = plain[2]

        var sum: UInt32 = 0
        for i in 3..<plain.count {
            let value = plain[i]
            out[i] = value ^ initialMask[(i - 3) & 15]
            sum = (sum &+ UInt32(value)) & 0xFFFF
        }
        let complemented = (~sum) & 0xFFFF
        out[3 + bodyLength] = 0
        out[4 + bodyLength] = 0
        out[5 + bodyLength] = UInt8(complemented & 0xFF)
        out[6 + bodyLength] = UInt8((complemented >> 8) & 0xFF)
        out[7 + bodyLength] = 0
        out[8 + bodyLength] = 0
        return out
    }

    public func decryptInitial(_ wire: [UInt8]) throws -> [UInt8] {
        guard wire.count >= 9 else { throw Encryption2Error.frameTooShort }
        var plain = Array(wire[0..<(wire.count - 6)])
        for i in 3..<plain.count {
            plain[i] ^= initialMask[(i - 3) & 15]
        }
        return plain
    }

    // MARK: - Session frames

    public func encryptFrame(counter: UInt16, plain: [UInt8]) throws -> [UInt8] {
        guard let cipher = sessionCipher, let auth = authParameter else {
            throw Encryption2Error.noSession
        }
        guard plain.count >= 3 else { throw Encryption2Error.frameTooShort }
        guard counter >= 1 else { throw Encryption2Error.counterOutOfRange }

        let body = counterXor(cipher: cipher, auth: auth, counter: counter, body: Array(plain[3...]))
        let mac = self.mac(cipher: cipher, auth: auth, counter: counter, plain: plain)

        var out = [UInt8](repeating: 0, count: plain.count + 6)
        out[0] = plain[0]
        out[1] = plain[1]
        out[2] = plain[2]
        for i in 0..<body.count { out[3 + i] = body[i] }
        for i in 0..<4 { out[plain.count + i] = mac[i] }
        out[plain.count + 4] = UInt8((counter >> 8) & 0xFF)
        out[plain.count + 5] = UInt8(counter & 0xFF)
        return out
    }

    public func decryptFrame(_ wire: [UInt8]) -> DecryptedFrame? {
        guard let cipher = sessionCipher, let auth = authParameter else { return nil }
        guard wire.count >= 9 else { return nil }

        let counter = (UInt16(wire[wire.count - 2]) << 8) | UInt16(wire[wire.count - 1])
        let cipherBody = Array(wire[3..<(wire.count - 6)])
        let body = counterXor(cipher: cipher, auth: auth, counter: counter, body: cipherBody)

        var plain = [UInt8](repeating: 0, count: wire.count - 6)
        plain[0] = wire[0]
        plain[1] = wire[1]
        plain[2] = wire[2]
        for i in 0..<body.count { plain[3 + i] = body[i] }

        let expected = mac(cipher: cipher, auth: auth, counter: counter, plain: plain)
        var valid = true
        for i in 0..<4 where expected[i] != wire[wire.count - 6 + i] {
            valid = false
        }
        return DecryptedFrame(counter: counter, valid: valid, plain: plain)
    }

    // MARK: - Primitives

    private func nonce(auth: [UInt8], counter: UInt16) -> [UInt8] {
        var nonce = [UInt8](repeating: 0, count: 13)
        nonce[2] = UInt8((counter >> 8) & 0xFF)
        nonce[3] = UInt8(counter & 0xFF)
        for i in 0..<8 { nonce[4 + i] = auth[i] }
        return nonce
    }

    private func counterXor(
        cipher: AES128,
        auth: [UInt8],
        counter: UInt16,
        body: [UInt8]
    ) -> [UInt8] {
        let n = nonce(auth: auth, counter: counter)
        var out = [UInt8](repeating: 0, count: body.count)
        var offset = 0
        var blockIndex = 1
        while offset < body.count {
            var block = [UInt8](repeating: 0, count: 16)
            block[0] = 1
            for i in 0..<13 { block[1 + i] = n[i] }
            block[15] = UInt8(blockIndex & 0xFF)
            let mask = cipher.encryptBlock(block)
            let count = min(16, body.count - offset)
            for i in 0..<count {
                out[offset + i] = body[offset + i] ^ mask[i]
            }
            offset += 16
            blockIndex += 1
        }
        return out
    }

    private func mac(
        cipher: AES128,
        auth: [UInt8],
        counter: UInt16,
        plain: [UInt8]
    ) -> [UInt8] {
        let n = nonce(auth: auth, counter: counter)
        var block = [UInt8](repeating: 0, count: 16)
        block[0] = 0x59
        for i in 0..<13 { block[1 + i] = n[i] }
        block[15] = UInt8(plain.count - 3)
        var state = cipher.encryptBlock(block)

        var header = [UInt8](repeating: 0, count: 16)
        for i in 0..<min(3, plain.count) { header[i] = plain[i] }
        state = cipher.encryptBlock(xor(state, header))

        var offset = 3
        while offset < plain.count {
            var bodyBlock = [UInt8](repeating: 0, count: 16)
            let length = min(16, plain.count - offset)
            for i in 0..<length { bodyBlock[i] = plain[offset + i] }
            state = cipher.encryptBlock(xor(state, bodyBlock))
            offset += 16
        }

        // The mask block is the nonce block with byte 0 flipped to 1 and the
        // length byte cleared. It keeps the nonce in the middle: building it as
        // a fresh all-zero block here silently produces a different mask, and
        // the MAC then fails to verify on the vehicle.
        block[0] = 1
        block[15] = 0
        let mask = cipher.encryptBlock(block)

        var tag = [UInt8](repeating: 0, count: 4)
        for i in 0..<4 { tag[i] = state[i] ^ mask[i] }
        return tag
    }

    private func xor(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: a.count)
        for i in 0..<a.count { out[i] = a[i] ^ b[i] }
        return out
    }
}

public struct DecryptedFrame {
    public let counter: UInt16
    public let valid: Bool
    public let plain: [UInt8]
}

public enum Encryption2Error: LocalizedError {
    case frameTooShort
    case badPasswordLength
    case badAuthParameterLength
    case counterOutOfRange
    case noSession

    public var errorDescription: String? {
        switch self {
        case .frameTooShort: return "帧太短"
        case .badPasswordLength: return "密码必须为 16 字节"
        case .badAuthParameterLength: return "认证参数必须为 16 字节"
        case .counterOutOfRange: return "计数器超出范围"
        case .noSession: return "Encryption2 会话尚未建立"
        }
    }
}
