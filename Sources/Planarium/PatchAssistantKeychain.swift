import Foundation
import Security
import PlanariumPatchAssistant

/// The patch assistant's keys in the user's login keychain (file-based on
/// this ad-hoc signed app): one generic password per endpoint profile, no
/// synchronisation, no sharing group, no access attribute that only the data
/// protection keychain honours. A refusal is reported, never replaced by
/// another place to keep the key.
struct KeychainSecretStore: PatchSecretStore {
    static let productionService = "de.planarium.patch-assistant"
    let service: String
    init(service: String = Self.productionService) { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func exists(account: String) throws -> Bool {
        var q = query(account)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw PatchSecretError(status: status) }
        return true
    }

    func read(account: String) throws -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw PatchSecretError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    func write(_ secret: String, account: String) throws {
        let data = Data(secret.utf8)
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw PatchSecretError(status: update) }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Planarium patch assistant key"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw PatchSecretError(status: status) }
    }

    func delete(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PatchSecretError(status: status) }
    }
}
