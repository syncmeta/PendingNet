import Foundation
import Security

enum RelayControlState {
    static let kind = "com.pendingname.pendingnet.relay.control"

    #if os(macOS)
    private static let suite = "M42BKJN82S.com.pendingname.pendingnet.control"

    static func read() -> Bool {
        UserDefaults(suiteName: suite)?.bool(forKey: "enabled") ?? false
    }

    static func write(_ value: Bool) {
        UserDefaults(suiteName: suite)?.set(value, forKey: "enabled")
    }
    #else
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: "M42BKJN82S.com.pendingname.pendingnet",
            kSecAttrService as String: kind,
            kSecAttrAccount as String: "enabled",
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    static func read() -> Bool {
        var item: CFTypeRef?
        var attributes = query
        attributes[kSecReturnData as String] = true
        guard SecItemCopyMatching(attributes as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return false }
        return data == Data([1])
    }

    static func write(_ value: Bool) {
        let data = Data([value ? 1 : 0])
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(attributes as CFDictionary, nil)
        }
    }
    #endif
}
