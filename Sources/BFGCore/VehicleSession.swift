import Foundation

/// Drives the Ninebot vehicle handshake and the BFG metering module on top of
/// `BLETransport`.
///
/// The sequence is the one the upstream tools use, and the order matters:
///
///   1. read the 16-byte auth parameter   (0x04, initial-mask frame)
///   2. send the pairing request ×3       (0x5D, 510 ms apart)
///   3. establish a session from the fallback password
///   4. send the pairing secret           (0x5C, then wait for the P key)
///   5. re-establish with the real secret
///   6. authenticate                      (0x5D, expect idx 1)
///
/// A session must never be written through before step 6 succeeds: the module
/// silently ignores writes from an unauthenticated link, which is worse than an
/// error because the caller would think it worked.
@MainActor
public final class VehicleSession: ObservableObject {

    @Published public private(set) var authState: AuthenticationState = .disconnected
    @Published public private(set) var currentProfile: BFGProfile?
    @Published public private(set) var stateOfCharge: Int?
    @Published public private(set) var meterVersion: String?
    @Published public private(set) var lastError: String?
    @Published public private(set) var log: [String] = []

    public let transport: BLETransport

    private var encryption: NinebotEncryption2?
    private var serial: String = ""
    private var counter: UInt16 = 1
    private let credentialStore: CredentialStoring

    private var pendingResponse: (([UInt8]) -> Bool)?
    private var responseContinuation: CheckedContinuation<[UInt8]?, Never>?

    public init(
        transport: BLETransport,
        credentialStore: CredentialStoring = KeychainCredentialStore()
    ) {
        self.transport = transport
        self.credentialStore = credentialStore
        transport.onNotification = { [weak self] frame in
            self?.handleNotification(frame)
        }
    }

    public var isAuthenticated: Bool { authState.isAuthenticated }

    /// Records a failure raised by the view layer, such as a refused write.
    public func report(_ error: Error) {
        lastError = error.localizedDescription
        append("失败：\(error.localizedDescription)")
    }

    // MARK: - Handshake

    /// Connects, authenticates with a saved credential, or pairs when there is none.
    public func connectAndAuthenticate(
        vehicle: DiscoveredVehicle,
        allowPairing: Bool
    ) async {
        serial = vehicle.serial ?? vehicle.name
        authState = .connecting
        lastError = nil

        // The encryption object is keyed on the advertised BLE name.
        let cipher = NinebotEncryption2(bluetoothName: vehicle.name)
        encryption = cipher

        transport.connect(to: vehicle)

        guard await waitForGATT() else {
            fail("蓝牙通道未就绪，请靠近车辆重试")
            return
        }
        append("GATT 就绪 · serial=\(serial)")

        guard let authParameter = await readAuthParameter() else {
            fail("读取认证参数失败")
            return
        }
        append("认证参数读取成功")

        if let saved = credentialStore.load(for: serial) {
            append("使用本机已保存的密钥")
            do {
                try cipher.establish(password: saved, authParameter: authParameter)
            } catch {
                fail("本机密钥无法建立会话：\(error.localizedDescription)")
                return
            }
            await finishAuthentication()
        } else if allowPairing {
            await pair(authParameter: authParameter)
        } else {
            fail("该车辆尚未配对")
        }
    }

    /// Full pairing. The user must press the P key on the vehicle when prompted.
    private func pair(authParameter: [UInt8]) async {
        guard let cipher = encryption else { return }

        authState = .awaitingPairingButton
        append("开始配对，请准备在车上短按 P 键")

        do {
            try cipher.establishPairing(authParameter: authParameter)
        } catch {
            fail("配对会话建立失败：\(error.localizedDescription)")
            return
        }

        // Step 2: three identical pairing pre-requests, 510 ms apart.
        let serialBytes = Array(serial.utf8)
        var preRequest: [UInt8] = [0x5A, 0xA5, 0x0E, 0x3E, 0x04, 0x5D, 0x00]
        preRequest.append(contentsOf: serialBytes)
        for index in 0..<3 {
            sendInitial(preRequest)
            if index < 2 {
                try? await Task.sleep(nanoseconds: 510_000_000)
            }
        }

        // Step 4: the pairing secret, then wait for the vehicle operator.
        let secret = randomBytes(16)
        var pairRequest: [UInt8] = [0x5A, 0xA5, 0x20, 0x3E, 0x04, 0x5C, 0x00]
        pairRequest.append(contentsOf: secret)

        append("已发送配对请求，请在车上短按 P 键（最多等待 60 秒）")
        let reply = await request(
            pairRequest,
            using: .initial,
            timeoutSeconds: 60,
            matches: { frame in
                frame.count >= 7 && frame[3] == 0x04 && frame[5] == 0x5C
            }
        )

        guard let reply, reply.count > 6 else {
            fail("配对超时，车辆未确认")
            return
        }
        guard reply[6] == 1 else {
            fail("车辆拒绝配对")
            return
        }

        // Step 5: rebuild the session from the secret's first 16 bytes.
        let sessionPassword = Array(secret.prefix(16))
        do {
            try cipher.establish(password: sessionPassword, authParameter: authParameter)
        } catch {
            fail("配对后会话建立失败：\(error.localizedDescription)")
            return
        }

        if await authenticate(serialBytes: serialBytes) {
            credentialStore.save(sessionPassword, for: serial)
            append("配对成功，密钥已保存到本机")
        }
    }

    /// Re-authenticates an already-established session.
    @discardableResult
    public func authenticate(serialBytes: [UInt8]) async -> Bool {
        authState = .authenticating
        var frame: [UInt8] = [0x5A, 0xA5, 0x0E, 0x3E, 0x04, 0x5D, 0x00]
        frame.append(contentsOf: serialBytes)

        let reply = await request(
            frame,
            using: .session,
            timeoutSeconds: 6,
            matches: { f in
                f.count >= 7 && f[3] == 0x04 && f[5] == 0x5D
            }
        )
        guard let reply, reply.count > 6, reply[6] == 1 else {
            fail("车辆拒绝认证")
            return false
        }
        authState = .authenticated(serial: serial)
        append("认证成功")
        return true
    }

    private func finishAuthentication() async {
        if await authenticate(serialBytes: Array(serial.utf8)) {
            append("使用已保存密钥认证成功")
        }
    }

    /// Reads the 0x04 auth parameter with the initial-mask frame format.
    private func readAuthParameter() async -> [UInt8]? {
        authState = .readingAuthParameter
        let plain: [UInt8] = [0x5A, 0xA5, 0x0E, 0x3E, 0x04, 0x5D, 0x00]
        let reply = await request(
            plain,
            using: .initial,
            timeoutSeconds: 6,
            matches: { f in
                f.count >= 7 && f[3] == 0x04 && f[5] == 0x5D
            }
        )
        guard let reply else { return nil }
        // The auth parameter is the 16 bytes following the 7-byte header.
        guard reply.count >= 23 else { return nil }
        return Array(reply[7..<23])
    }

    // MARK: - BFG module

    /// Reads the module's active profile, state of charge and firmware version.
    public func readMeter() async {
        guard isAuthenticated else {
            lastError = VehicleError.notAuthenticated.errorDescription
            return
        }
        lastError = nil

        if let raw = await readRegister(index: NinebotProtocol.BFG.profileRegister, length: 1),
           let value = raw.first {
            currentProfile = BFGProfile(raw: value)
            append("[BFG] profile=0x\(String(format: "%02X", value)) \(currentProfile!.descriptionText)")
        }

        if let soc = await readRegister(index: 0x01, length: 2) {
            let value = soc.count >= 2 ? Int(soc[0]) | (Int(soc[1]) << 8) : Int(soc[0])
            stateOfCharge = value
            append("[BFG] soc=\(value)%")
        }
    }

    /// Writes a new profile and verifies it by reading it back.
    ///
    /// The write acknowledgement is deliberately not trusted: a lost ACK would
    /// otherwise tempt a retry and write the same value twice. Reading the
    /// register back is the only confirmation that means anything.
    public func writeProfile(_ profile: BFGProfile) async throws {
        guard isAuthenticated else { throw VehicleError.notAuthenticated }
        guard profile.isPlausible else { throw VehicleError.profileInvalid }
        guard let vehicle = transport.connectedVehicle, vehicle.allowsProfileWrite else {
            throw VehicleError.writeNotAllowed(
                "该车辆 SN 以 N 开头，源码策略只允许读取，不发送写入"
            )
        }

        let frame = NinebotProtocol.profileWriteFrame(
            board: .meter,
            value: profile.raw
        )
        sendSession(frame)
        append("[BFG] 写入 profile=0x\(String(format: "%02X", profile.raw))")

        try await Task.sleep(nanoseconds: NinebotProtocol.BFG.writeSettleNanoseconds)

        guard let readback = await readRegister(
            index: NinebotProtocol.BFG.profileRegister,
            length: 1
        ), let actual = readback.first else {
            throw VehicleError.timeout("回读")
        }

        guard actual == profile.raw else {
            throw VehicleError.readbackMismatch(expected: profile.raw, actual: actual)
        }

        currentProfile = profile
        append("[BFG] 回读校验通过 profile=0x\(String(format: "%02X", actual))")
    }

    private func readRegister(index: UInt8, length: UInt8) async -> [UInt8]? {
        let frame = NinebotProtocol.registerReadFrame(
            board: .meter,
            index: index,
            length: length
        )
        let reply = await request(
            frame,
            using: .session,
            timeoutSeconds: 4,
            matches: { f in
                f.count >= 7 + Int(length)
                    && f[3] == NinebotProtocol.Board.meter.rawValue
                    && f[5] == 0x04
                    && f[6] == index
            }
        )
        guard let reply, reply.count >= 7 + Int(length) else { return nil }
        return Array(reply[7..<(7 + Int(length))])
    }

    // MARK: - Frame plumbing

    private enum FrameKind {
        case initial
        case session
    }

    private func sendInitial(_ plain: [UInt8]) {
        guard let encryption else { return }
        guard let wire = try? encryption.encryptInitial(plain) else { return }
        transport.write(wire)
    }

    private func sendSession(_ plain: [UInt8]) {
        guard let encryption else { return }
        let current = counter
        counter = counter == .max ? 1 : counter + 1
        guard let wire = try? encryption.encryptFrame(counter: current, plain: plain) else {
            return
        }
        transport.write(wire)
    }

    /// Sends a frame and waits for the first reply whose plain form matches.
    private func request(
        _ plain: [UInt8],
        using kind: FrameKind,
        timeoutSeconds: Double,
        matches: @escaping ([UInt8]) -> Bool
    ) async -> [UInt8]? {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<[UInt8]?, Never>) in
            self.responseContinuation = continuation
            self.pendingResponse = matches

            switch kind {
            case .initial: self.sendInitial(plain)
            case .session: self.sendSession(plain)
            }

            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    guard self.responseContinuation != nil else { return }
                    self.responseContinuation = nil
                    self.pendingResponse = nil
                    continuation.resume(returning: nil)
                }
            }
        }
        return result
    }

    private func handleNotification(_ wire: [UInt8]) {
        guard let encryption else { return }

        // Try a session decrypt first; fall back to the initial format.
        let plain: [UInt8]
        if let decrypted = encryption.decryptFrame(wire), decrypted.valid {
            plain = decrypted.plain
        } else if let initial = try? encryption.decryptInitial(wire) {
            plain = initial
        } else {
            return
        }

        guard let matches = pendingResponse, matches(plain) else { return }
        pendingResponse = nil
        if let continuation = responseContinuation {
            responseContinuation = nil
            continuation.resume(returning: plain)
        }
    }

    private func waitForGATT() async -> Bool {
        for _ in 0..<60 {
            if transport.isReady { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    // MARK: - Helpers

    private func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return bytes
    }

    private func fail(_ message: String) {
        lastError = message
        authState = .failed(message)
        append("失败：\(message)")
    }

    private func append(_ line: String) {
        let stamp = Self.formatter.string(from: Date())
        log.append("[\(stamp)] \(line)")
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
