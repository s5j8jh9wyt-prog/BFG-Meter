import Foundation
import Security

/// Storage for the 16-byte pairing secret.
///
/// The secret is the vehicle's operating credential: anyone holding it can
/// authenticate as this phone. It lives in the Keychain, scoped to this device
/// and unavailable while the device is locked, rather than in UserDefaults.
public protocol CredentialStoring {
    func load(for serial: String) -> [UInt8]?
    func save(_ secret: [UInt8], for serial: String)
    func delete(for serial: String)
    func hasCredential(for serial: String) -> Bool
}

public struct KeychainCredentialStore: CredentialStoring {
    private let service = "com.bfg.meter.credential"

    public init() {}

    public func load(for serial: String) -> [UInt8]? {
        var query = baseQuery(serial: serial)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return [UInt8](data)
    }

    public func save(_ secret: [UInt8], for serial: String) {
        let data = Data(secret)
        let query = baseQuery(serial: serial)

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            for (key, value) in attributes { insert[key] = value }
            SecItemAdd(insert as CFDictionary, nil)
        }
    }

    public func delete(for serial: String) {
        SecItemDelete(baseQuery(serial: serial) as CFDictionary)
    }

    public func hasCredential(for serial: String) -> Bool {
        load(for: serial) != nil
    }

    private func baseQuery(serial: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serial,
        ]
    }
}

/// In-memory store for previews and tests.
public final class EphemeralCredentialStore: CredentialStoring {
    private var storage: [String: [UInt8]] = [:]

    public init() {}

    public func load(for serial: String) -> [UInt8]? { storage[serial] }

    public func save(_ secret: [UInt8], for serial: String) { storage[serial] = secret }

    public func delete(for serial: String) { storage[serial] = nil }

    public func hasCredential(for serial: String) -> Bool { storage[serial] != nil }
}
