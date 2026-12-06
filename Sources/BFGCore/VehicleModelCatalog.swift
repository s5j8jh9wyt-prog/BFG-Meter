import Foundation

/// Maps a vehicle serial prefix to a model name.
///
/// Ninebot serials begin with a four-character vehicle code. The table covers
/// the models the upstream tools recognise; anything else is reported as
/// unknown rather than guessed at, because a wrong model name would imply
/// compatibility that has not been verified.
public enum VehicleModelCatalog {

    private static let models: [String: String] = [
        "2LDA": "M5100",
        "2LDB": "M5100",
        "4LDA": "MZ3 30",
        "4LDB": "MZ3 30",
        "2PDE": "MZ MIX 25",
        "1RDA": "Mmax2 110P",
        "1RDF": "Mmax2 110P",
        "0WDA": "MzMIX 2024",
    ]

    public static func model(for serial: String) -> String? {
        guard serial.count >= 4 else { return nil }
        let code = String(serial.prefix(4)).uppercased()
        return models[code]
    }

    public static func code(for serial: String) -> String? {
        guard serial.count >= 4 else { return nil }
        return String(serial.prefix(4)).uppercased()
    }

    public static func describe(serial: String) -> String {
        let code = code(for: serial) ?? "—"
        if let model = model(for: serial) {
            return "\(model) · \(code)"
        }
        return "未知车型 · \(code)"
    }
}
