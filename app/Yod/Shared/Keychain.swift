import Foundation
import Security

/// The AnkiWeb sign-in: a sync key, never the password.
nonisolated struct SyncAccount: Codable, Equatable, Sendable {
    var username: String
    var key: String
    /// Set for a self-hosted server, or when AnkiWeb moves the account to another host.
    var endpoint: String?
    /// The address the person typed, for a self-hosted server.
    var customServer: String?
}

nonisolated enum Keychain {
    private static var service: String {
        #if DEBUG
        if Demo.isOn { return "yod.sync.demo" }
        #endif
        return "yod.sync"
    }
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "account"]
    }

    static func load() -> SyncAccount? {
        var request = query
        request[kSecReturnData] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(SyncAccount.self, from: data)
    }

    static func save(_ account: SyncAccount?) {
        SecItemDelete(query as CFDictionary)
        guard let account, let data = try? JSONEncoder().encode(account) else { return }
        var item = query
        item[kSecValueData] = data
        // Background refresh runs while the phone is locked.
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
