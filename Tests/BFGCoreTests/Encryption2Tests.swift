import XCTest
@testable import BFGCore

/// Byte-exact conformance tests against reference vectors.
///
/// The vectors were produced by two independent implementations (the Web
/// Bluetooth port's JavaScript and a from-scratch Python AES), which agree
/// with each other and with the FIPS-197 standard. If any of these fail, the
/// handshake will not work on a real vehicle and nothing else matters.
final class Encryption2Tests: XCTestCase {

    private let bluetoothName = "2LCN1234567"
    private var password: [UInt8] { hex("000102030405060708090a0b0c0d0e0f") }
    private var authParameter: [UInt8] { hex("f0e0d0c0b0a090807060504030201000") }

    // MARK: - AES-128

    func testAES128FIPSPublishedVector() {
        let key = hex("000102030405060708090a0b0c0d0e0f")
        let plaintext = hex("00112233445566778899aabbccddeeff")
        let cipher = AES128(key: key)
        XCTAssertEqual(
            hexString(cipher.encryptBlock(plaintext)),
            "69c4e0d86a7b0430d8cdb78070b4c55a"
        )
    }

    // MARK: - Derivation

    func testFallbackPasswordShorterNameIsZeroPadded() {
        let enc = NinebotEncryption2(bluetoothName: bluetoothName)
        XCTAssertEqual(
            hexString(enc.fallbackPassword),
            "324c434e313233343536370000000000"
        )
    }

    func testInitialMask() {
        let enc = NinebotEncryption2(bluetoothName: bluetoothName)
        XCTAssertEqual(
            hexString(enc.initialMaskForTesting),
            "c3a5c862754b8f3b68353d44f035bc83"
        )
    }

    func testSessionKey() throws {
        let enc = NinebotEncryption2(bluetoothName: bluetoothName)
        try enc.establish(password: password, authParameter: authParameter)
        XCTAssertTrue(enc.hasSession)
        XCTAssertEqual(
            hexString(enc.sessionKeyForTesting!),
            "15d0caad379de6036f10358568b9a7bc"
        )
    }

    // MARK: - Frame encryption

    func testEncryptShortFrameCounter1() throws {
        let enc = try sessionCipher()
        let plain = hex("5aa5013e10010000")
        let wire = try enc.encryptFrame(counter: 1, plain: plain)
        XCTAssertEqual(
            hexString(wire),
            "5aa501f7cf4588fdee8195650001"
        )
    }

    func testEncryptShortFrameCounter7() throws {
        let enc = try sessionCipher()
        let plain = hex("5aa5013e100100")
        let wire = try enc.encryptFrame(counter: 7, plain: plain)
        XCTAssertEqual(
            hexString(wire),
            "5aa5016ccfb3c9e6c27b6d0007"
        )
    }

    /// Exercises more than one CTR block, which is where an off-by-one in the
    /// stream counter would hide.
    func testEncryptMultiBlockFrame() throws {
        let enc = try sessionCipher()
        let plain = hex("5aa501" + "3e10" + "00" + String(repeating: "0f", count: 40))
        let wire = try enc.encryptFrame(counter: 1, plain: plain)
        XCTAssertEqual(
            hexString(wire),
            "5aa501f7cf4487f297cbbc6f4d69e8d2e49ac5723ad39a8cb4334baf593a154"
                + "09f3f53d50ecc661149d31b8afcaa5e3d44860001"
        )
    }

    func testDecryptRoundTrip() throws {
        let enc = try sessionCipher()
        let plain = hex("5aa5013e10010000")
        let wire = try enc.encryptFrame(counter: 1, plain: plain)

        let decrypted = enc.decryptFrame(wire)
        XCTAssertNotNil(decrypted)
        XCTAssertTrue(decrypted!.valid, "MAC must verify")
        XCTAssertEqual(decrypted!.counter, 1)
        XCTAssertEqual(hexString(decrypted!.plain), hexString(plain))
    }

    func testDecryptRejectsTamperedBody() throws {
        let enc = try sessionCipher()
        let wire = try enc.encryptFrame(counter: 3, plain: hex("5aa5013e10010000"))
        var tampered = wire
        tampered[4] ^= 0xFF
        let decrypted = enc.decryptFrame(tampered)
        XCTAssertNotNil(decrypted)
        XCTAssertFalse(decrypted!.valid, "A tampered body must fail the MAC")
    }

    // MARK: - Initial frames

    func testInitialFrameRoundTrip() throws {
        let enc = NinebotEncryption2(bluetoothName: bluetoothName)
        let plain = hex("5aa501" + "3e04" + "00" + "00")
        let wire = try enc.encryptInitial(plain)
        XCTAssertEqual(wire.count, plain.count + 6)
        XCTAssertEqual(hexString(try enc.decryptInitial(wire)), hexString(plain))
    }

    // MARK: - Helpers

    private func sessionCipher() throws -> NinebotEncryption2 {
        let enc = NinebotEncryption2(bluetoothName: bluetoothName)
        try enc.establish(password: password, authParameter: authParameter)
        return enc
    }

    private func hex(_ string: String) -> [UInt8] {
        let clean = string.replacingOccurrences(
            of: "[^0-9a-fA-F]",
            with: "",
            options: .regularExpression
        )
        var out = [UInt8]()
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            out.append(UInt8(clean[index..<next], radix: 16)!)
            index = next
        }
        return out
    }

    private func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
