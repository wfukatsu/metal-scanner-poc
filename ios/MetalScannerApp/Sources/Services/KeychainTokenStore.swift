import Foundation
import MetalScannerCore
import Security

public enum KeychainTokenStoreError: Error {
    case unexpectedStatus(OSStatus)
}

/// Keychain-backed storage for the external AI gateway bearer token (NFR-04).
/// Never logs token values in plaintext.
public final class KeychainTokenStore: SecretTokenStore, @unchecked Sendable {
    private let service: String
    private let account: String

    public init(
        service: String = "com.example.metalscanner.poc.gateway",
        account: String = "gateway_auth_token"
    ) {
        self.service = service
        self.account = account
    }

    public func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    public func saveToken(_ token: String?) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // Always delete previous item first to avoid duplicate-item issues.
        SecItemDelete(baseQuery as CFDictionary)

        guard let cleaned = token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cleaned.isEmpty,
              let data = cleaned.data(using: .utf8) else {
            return
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainTokenStoreError.unexpectedStatus(status)
        }
    }
}
