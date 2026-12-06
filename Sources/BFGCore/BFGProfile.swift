import Foundation

/// Decoded BFG metering-module profile byte.
///
/// The module stores one byte at register 0x00 that selects both the pack's
/// nominal voltage and its capacity. Getting this wrong makes the state of
/// charge and the remaining range read nonsense, which is why writing it is
/// gated behind a read-back verification.
public struct BFGProfile: Equatable, Sendable {
    public let raw: UInt8

    public init(raw: UInt8) {
        self.raw = raw
    }

    public init(capacityIndex: Int, voltageCode: Int) {
        self.raw = UInt8(((capacityIndex & 0x0F) << 4) | (voltageCode & 0x0F))
    }

    public var capacityIndex: Int { Int((raw >> 4) & 0x0F) }

    public var voltageCode: Int { Int(raw & 0x0F) }

    /// Nominal pack voltage in volts, or nil when the code is not one the
    /// module understands.
    public var nominalVoltage: Int? {
        switch voltageCode {
        case 0: return 72
        case 1: return 60
        case 2: return 48
        default: return nil
        }
    }

    /// Configured capacity in mAh, or nil when the profile is out of range.
    public var capacityMilliampHours: Int? {
        guard (0...2).contains(voltageCode) else { return nil }
        if capacityIndex == NinebotProtocol.BFG.specialIndex,
           voltageCode == NinebotProtocol.BFG.specialVoltageCode {
            return NinebotProtocol.BFG.specialCapacity
        }
        guard capacityIndex < NinebotProtocol.BFG.capacityByIndex.count else {
            return nil
        }
        return NinebotProtocol.BFG.capacityByIndex[capacityIndex]
    }

    public var capacityAmpHours: Double? {
        capacityMilliampHours.map { Double($0) / 1000 }
    }

    public var isPlausible: Bool {
        capacityMilliampHours != nil && nominalVoltage != nil
    }

    public var descriptionText: String {
        let voltage = nominalVoltage.map { "\($0)V" } ?? "未知电压"
        let capacity = capacityAmpHours.map { String(format: "%.1fAh", $0) } ?? "未知容量"
        return "\(voltage) · \(capacity)"
    }
}

/// A selectable (capacity, voltage) pair for the profile picker.
public struct BFGProfileChoice: Identifiable, Equatable, Sendable {
    public let profile: BFGProfile

    public var id: UInt8 { profile.raw }

    public var capacityMilliampHours: Int {
        profile.capacityMilliampHours ?? 0
    }

    public var capacityText: String {
        guard let ah = profile.capacityAmpHours else { return "—" }
        return String(format: "%.1fAh", ah)
    }
}

public enum BFGProfiles {
    /// All distinct capacities the module can be set to, for one voltage code.
    ///
    /// The firmware table repeats several capacities across indices, so the
    /// list is de-duplicated: two indices meaning the same capacity would only
    /// confuse the picker.
    public static func choices(forNominalVoltage voltage: Int) -> [BFGProfileChoice] {
        let voltageCode: Int
        switch voltage {
        case 72: voltageCode = 0
        case 60: voltageCode = 1
        case 48: voltageCode = 2
        default: return []
        }

        var seen = Set<Int>()
        var result: [BFGProfileChoice] = []
        for index in 0...0x0F {
            let profile = BFGProfile(capacityIndex: index, voltageCode: voltageCode)
            guard let capacity = profile.capacityMilliampHours else { continue }
            guard !seen.contains(capacity) else { continue }
            seen.insert(capacity)
            result.append(BFGProfileChoice(profile: profile))
        }
        return result.sorted { $0.capacityMilliampHours < $1.capacityMilliampHours }
    }

    /// Chooses the closest supported capacity at or below `milliampHours`.
    ///
    /// Used to preselect a sensible entry for a 60 Ah pack when the module's
    /// table tops out lower: overshooting would under-report the remaining
    /// charge, undershooting would over-report it. Neither is great, so the
    /// picker shows the exact numbers and the user decides.
    public static func closestChoice(
        toMilliampHours milliampHours: Int,
        nominalVoltage: Int
    ) -> BFGProfileChoice? {
        let all = choices(forNominalVoltage: nominalVoltage)
        return all.min { abs($0.capacityMilliampHours - milliampHours)
            < abs($1.capacityMilliampHours - milliampHours) }
    }
}
