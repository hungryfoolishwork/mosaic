import Foundation
import Security

/// A device's secret key, kept in the Keychain, so the device has the same Iroh ID at every launch. The ID
/// is what a host's list of paired devices goes by.
///
/// This is for an app. The host program keeps its key in a file instead: see `HostKey`.
public enum IdentityStore {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "work.hungryfoolish.Mosaic.identity",
            kSecAttrAccount as String: "secret-key",
        ]
    }

    public static func load() -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    public static func save(_ key: Data) {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = key
        // Never restored onto another device: two devices with one key would be one identity.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
