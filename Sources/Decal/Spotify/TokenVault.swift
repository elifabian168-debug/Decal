import Foundation
import Security

/// Where the Spotify sign-in is kept.
protocol TokenVault: AnyObject {
    func load() -> Data?
    @discardableResult func save(_ data: Data) -> Bool
    func delete()
}

/// The login keychain: an item only this Mac account can read, under Decal's own name.
final class KeychainVault: TokenVault {
    let service: String
    let account: String

    init(service: String, account: String = "tokens") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func load() -> Data? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    @discardableResult
    func save(_ data: Data) -> Bool {
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "Decal: Spotify sign-in"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// A vault that only lives in memory (for the self-test).
final class MemoryVault: TokenVault {
    var data: Data?

    func load() -> Data? { data }

    @discardableResult
    func save(_ data: Data) -> Bool {
        self.data = data
        return true
    }

    func delete() { data = nil }
}
