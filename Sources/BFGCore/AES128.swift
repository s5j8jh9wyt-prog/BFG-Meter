import Foundation

/// Pure-Swift AES-128 single-block encryptor.
///
/// Only the forward direction is needed: Ninebot Encryption2 uses AES-128 in a
/// custom CTR mode plus a CBC-MAC, both of which only ever encrypt.
/// Keeping this dependency-free means no CommonCrypto import and identical
/// behaviour on device and in CI.
public struct AES128 {
    private let roundKeys: [UInt32]  // 44 words for AES-128

    public init(key: [UInt8]) {
        precondition(key.count == 16, "AES-128 key must be 16 bytes")
        var w = [UInt32](repeating: 0, count: 44)
        for i in 0..<4 {
            w[i] = Self.be32(key, i * 4)
        }
        var rcon: UInt8 = 1
        for i in 4..<44 {
            var temp = w[i - 1]
            if i % 4 == 0 {
                temp = Self.subWord(Self.rotWord(temp)) ^ (UInt32(rcon) << 24)
                rcon = Self.xtime(rcon)
            }
            w[i] = w[i - 4] ^ temp
        }
        self.roundKeys = w
    }

    /// Encrypts one 16-byte block. Input shorter than 16 bytes is zero-padded.
    public func encryptBlock(_ input: [UInt8]) -> [UInt8] {
        var state = [UInt8](repeating: 0, count: 16)
        for i in 0..<min(16, input.count) { state[i] = input[i] }
        return encryptBlockInPlace(state)
    }

    private func encryptBlockInPlace(_ state: [UInt8]) -> [UInt8] {
        var s = state

        addRoundKey(&s, round: 0)
        for round in 1..<10 {
            subBytes(&s)
            shiftRows(&s)
            mixColumns(&s)
            addRoundKey(&s, round: round)
        }
        subBytes(&s)
        shiftRows(&s)
        addRoundKey(&s, round: 10)
        return s
    }

    // MARK: - Rounds

    private func addRoundKey(_ s: inout [UInt8], round: Int) {
        for c in 0..<4 {
            let word = roundKeys[round * 4 + c]
            s[c * 4]     ^= UInt8((word >> 24) & 0xFF)
            s[c * 4 + 1] ^= UInt8((word >> 16) & 0xFF)
            s[c * 4 + 2] ^= UInt8((word >> 8) & 0xFF)
            s[c * 4 + 3] ^= UInt8(word & 0xFF)
        }
    }

    private func subBytes(_ s: inout [UInt8]) {
        for i in 0..<16 { s[i] = Self.sbox[Int(s[i])] }
    }

    /// AES state is column-major: byte index = column * 4 + row.
    private func shiftRows(_ s: inout [UInt8]) {
        var out = s
        for c in 0..<4 {
            for r in 0..<4 {
                out[c * 4 + r] = s[((c + r) % 4) * 4 + r]
            }
        }
        s = out
    }

    private func mixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let i = c * 4
            let a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3]
            s[i]     = Self.xtime(a0) ^ (Self.xtime(a1) ^ a1) ^ a2 ^ a3
            s[i + 1] = a0 ^ Self.xtime(a1) ^ (Self.xtime(a2) ^ a2) ^ a3
            s[i + 2] = a0 ^ a1 ^ Self.xtime(a2) ^ (Self.xtime(a3) ^ a3)
            s[i + 3] = (Self.xtime(a0) ^ a0) ^ a1 ^ a2 ^ Self.xtime(a3)
        }
    }

    // MARK: - Key schedule helpers

    private static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func rotWord(_ w: UInt32) -> UInt32 {
        (w << 8) | (w >> 24)
    }

    private static func subWord(_ w: UInt32) -> UInt32 {
        (UInt32(sbox[Int((w >> 24) & 0xFF)]) << 24)
            | (UInt32(sbox[Int((w >> 16) & 0xFF)]) << 16)
            | (UInt32(sbox[Int((w >> 8) & 0xFF)]) << 8)
            | UInt32(sbox[Int(w & 0xFF)])
    }

    private static func xtime(_ v: UInt8) -> UInt8 {
        (v << 1) ^ ((v & 0x80) != 0 ? 0x1B : 0)
    }

    // MARK: - Boxes

    static let sbox: [UInt8] = [
        0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
        0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
        0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
        0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
        0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
        0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
        0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
        0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
        0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
        0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
        0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
        0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
        0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
        0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
        0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
        0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
    ]
}
