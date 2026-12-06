import Foundation

/// Ninebot BLE wire protocol constants shared by the dashboard, the TFT board
/// and the BFG metering module.
public enum NinebotProtocol {

    // MARK: - GATT

    public enum GATT {
        /// Nordic UART service, used by the main vehicle board.
        public static let nordicService = "6e400001-b5a3-f393-e0a9-e50e24dcca9e"
        public static let nordicTX = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"
        public static let nordicRX = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"

        /// Ninebot's own UART service, used by some firmware revisions.
        public static let ninebotService = "6e400001-0000-0000-006e-696e65626f74"
        public static let ninebotTX = "6e400002-0000-0000-006e-696e65626f74"
        public static let ninebotRX = "6e400003-0000-0000-006e-696e65626f74"
    }

    // MARK: - Framing

    /// Every plain Ninebot frame starts with these two bytes.
    public static let magic: [UInt8] = [0x5A, 0xA5]

    /// Protocol-2 transport marker.
    public static let protocol2: UInt8 = 0x3E

    // MARK: - Board IDs

    public enum Board: UInt8 {
        case dis = 0x01       // dashboard / display board
        case tft = 0x23       // TFT projection board
        case meter = 0x10     // BFG metering module
    }

    // MARK: - Commands

    public enum Command: UInt8 {
        case read = 0x01
        case writeWithResponse = 0x02
        case writeNoResponse = 0x03
        case authParameter = 0x04
        case authResult = 0x5D
        case pairRequest = 0x5C
    }

    // MARK: - BFG metering module

    /// Register 0x00 of the BFG module holds the active profile byte:
    /// low nibble = voltage code (0 = 72 V, 1 = 60 V, 2 = 48 V),
    /// high nibble = capacity index.
    public enum BFG {
        public static let profileRegister: UInt8 = 0x00

        /// Capacity in mAh for each capacity index, as defined by the module firmware.
        /// Some entries repeat; that is intentional and matches the device.
        public static let capacityByIndex: [Int] = [
            20000, 10500, 18000, 36000,
            10500, 26000, 14000, 38000,
            13000, 22000, 39000, 45000,
            46000, 55000, 52000, 18000,
        ]

        /// One documented special case that does not follow the table.
        public static let specialIndex = 5
        public static let specialVoltageCode = 2
        public static let specialCapacity = 24500

        /// Delay after writing a profile before reading it back.
        public static let writeSettleNanoseconds: UInt64 = 2_400_000_000
    }

    // MARK: - Frame builders

    /// `[5A A5 01 3E <board> 01 <index> <length>]`
    ///
    /// A read request. The reply echoes the board id and the register index.
    public static func registerReadFrame(
        board: Board,
        index: UInt8,
        length: UInt8
    ) -> [UInt8] {
        [0x5A, 0xA5, 0x01, protocol2, board.rawValue, Command.read.rawValue, index, length]
    }

    /// `[5A A5 01 3E <board> 02 00 <value>]`
    ///
    /// A profile write. Only 0x10:0x00 is ever written by this app.
    public static func profileWriteFrame(board: Board, value: UInt8) -> [UInt8] {
        [0x5A, 0xA5, 0x01, protocol2, board.rawValue, Command.writeWithResponse.rawValue, 0x00, value]
    }
}
