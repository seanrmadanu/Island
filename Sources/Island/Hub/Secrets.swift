import Foundation
import Security

/// API keys the owner typed into Island (GIPHY, KLIPY, Claude, Gemini), kept in the login Keychain instead of
/// Island's preferences file, which any program running as the user can read and which ends up in backups.
/// Keys saved by older Islands in the preferences are moved into the Keychain the first time they're read.
enum Secrets {
    private static let service = "Island API keys"
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    /// False while the unit tests run. The test runner isn't signed like Island.app, so every Keychain read from it
    /// made macOS ask for the login Keychain password (several times a run). Under tests, keys live in memory only.
    static let keychainAllowed = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        && NSClassFromString("XCTestCase") == nil

    /// The saved key, or nil when there isn't one.
    static func get(_ name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let v = cache[name] { return v.isEmpty ? nil : v }
        var value = load(name) ?? ""
        if value.isEmpty, let old = UserDefaults.standard.string(forKey: name), !old.isEmpty {
            // Saved by an older Island in the preferences file: move it.
            if save(name, old) { UserDefaults.standard.removeObject(forKey: name) }
            value = old
        }
        cache[name] = value
        return value.isEmpty ? nil : value
    }

    /// Saves (or, with an empty string, removes) a key.
    static func set(_ name: String, _ value: String) {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock(); defer { lock.unlock() }
        if v.isEmpty { delete(name) } else { _ = save(name, v) }
        UserDefaults.standard.removeObject(forKey: name)
        cache[name] = v
    }

    static func has(_ name: String) -> Bool { get(name) != nil }

    // MARK: Keychain

    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
    }

    private static func load(_ name: String) -> String? {
        guard keychainAllowed else { return nil }
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private static func save(_ name: String, _ value: String) -> Bool {
        guard keychainAllowed else { return true }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var q = query(name)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    private static func delete(_ name: String) {
        guard keychainAllowed else { return }
        SecItemDelete(query(name) as CFDictionary)
    }
}
