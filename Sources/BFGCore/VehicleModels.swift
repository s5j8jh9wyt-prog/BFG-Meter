import Foundation

/// A vehicle discovered over BLE, together with the advertisement fields the
/// Ninebot firmware exposes.
public struct DiscoveredVehicle: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let serial: String?
    public let rssi: Int

    public init(id: UUID, name: String, serial: String? = nil, rssi: Int = 0) {
        self.id = id
        self.name = name
        self.serial = serial
        self.rssi = rssi
    }

    /// The BFG write path is refused for serials beginning with `N`.
    ///
    /// This mirrors the upstream policy, which treats those vehicles as
    /// read-only. Rather than silently allowing a write the firmware may
    /// reject, the app refuses up front and says why.
    public var allowsProfileWrite: Bool {
        guard let serial, !serial.isEmpty else { return true }
        return !serial.uppercased().hasPrefix("N")
    }

    public var displayName: String {
        serial ?? name
    }
}

/// The three states the vehicle handshake can be in.
public enum AuthenticationState: Equatable, Sendable {
    case disconnected
    case connecting
    case readingAuthParameter
    case awaitingPairingButton
    case authenticating
    case authenticated(serial: String)
    case failed(String)

    public var isAuthenticated: Bool {
        if case .authenticated = self { return true }
        return false
    }

    public var displayText: String {
        switch self {
        case .disconnected: return "未连接"
        case .connecting: return "正在连接车辆…"
        case .readingAuthParameter: return "正在读取认证参数…"
        case .awaitingPairingButton: return "请在车上短按 P 键确认配对"
        case .authenticating: return "正在认证…"
        case .authenticated(let serial): return "已认证 · \(serial)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

/// Errors surfaced to the user, phrased so they point at what to do next.
public enum VehicleError: LocalizedError {
    case bluetoothOff
    case notAuthenticated
    case writeNotAllowed(String)
    case readbackMismatch(expected: UInt8, actual: UInt8)
    case profileInvalid
    case timeout(String)
    case connectionLost

    public var errorDescription: String? {
        switch self {
        case .bluetoothOff:
            return "蓝牙未开启，请在系统设置中打开蓝牙"
        case .notAuthenticated:
            return "车辆尚未完成认证，请先连接并认证"
        case .writeNotAllowed(let reason):
            return reason
        case .readbackMismatch(let expected, let actual):
            let e = String(format: "0x%02X", expected)
            let a = String(format: "0x%02X", actual)
            return "写入后回读不一致：期望 \(e)，实际 \(a)。档位可能未生效，请重新读取确认"
        case .profileInvalid:
            return "目标档位无效，请重新选择容量与电压"
        case .timeout(let what):
            return "\(what)超时，请靠近车辆重试"
        case .connectionLost:
            return "连接已断开，请重新连接车辆"
        }
    }
}
