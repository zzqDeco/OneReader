import Foundation
import Security

protocol ProviderSecretStore: Sendable {
    func save(secret: String, reference: String?) async throws -> String
    func secret(for reference: String) async throws -> String?
    func delete(reference: String) async throws
}

enum ProviderSecretStoreError: LocalizedError, Equatable {
    case keychain(OSStatus)
    case invalidEncoding

    var errorDescription: String? {
        switch self {
        case let .keychain(status): "Keychain 操作失败（\(status)）。"
        case .invalidEncoding: "Keychain 密钥不是有效的 UTF-8。"
        }
    }
}

actor KeychainProviderSecretStore: ProviderSecretStore {
    static let service = "com.onereader.provider-api-key"

    private let preferDataProtectionKeychain: Bool

    init(preferDataProtectionKeychain: Bool? = nil) {
        self.preferDataProtectionKeychain = preferDataProtectionKeychain
            ?? Self.hasDataProtectionKeychainEntitlement()
    }

    static func hasDataProtectionKeychainEntitlement() -> Bool {
#if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        if let appID = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.application-identifier" as CFString,
            nil
        ) as? String, !appID.isEmpty {
            return true
        }
        if let groups = SecTaskCopyValueForEntitlement(
            task,
            "keychain-access-groups" as CFString,
            nil
        ) as? [String], !groups.isEmpty {
            return true
        }
        return false
#else
        return true
#endif
    }

    func save(secret: String, reference: String? = nil) throws -> String {
        let account = reference ?? "provider:\(UUID().uuidString.lowercased())"
        let encoded = Data(secret.utf8)

        if preferDataProtectionKeychain {
            let status = upsert(account: account, data: encoded, useDataProtection: true)
            if status == errSecSuccess {
                // Clean up any pre-migration legacy file-keychain entry for the same reference.
                _ = deleteItem(account: account, useDataProtection: false)
                return account
            }
            if status != errSecMissingEntitlement {
                throw ProviderSecretStoreError.keychain(status)
            }
        }

        let fallbackStatus = upsert(account: account, data: encoded, useDataProtection: false)
        guard fallbackStatus == errSecSuccess else {
            throw ProviderSecretStoreError.keychain(fallbackStatus)
        }
        return account
    }

    func secret(for reference: String) throws -> String? {
        if preferDataProtectionKeychain {
            let result = fetchItem(account: reference, useDataProtection: true)
            switch result {
            case .found(let secret):
                return secret
            case .notFound:
                // Transparently migrate any legacy file-keychain item saved prior to paid-team signing.
                let legacy = fetchItem(account: reference, useDataProtection: false)
                switch legacy {
                case .found(let secret):
                    if upsert(account: reference, data: Data(secret.utf8), useDataProtection: true) == errSecSuccess {
                        _ = deleteItem(account: reference, useDataProtection: false)
                    }
                    return secret
                case .notFound:
                    return nil
                case .error(let error):
                    throw error
                }
            case .error(let error):
                if case .keychain(errSecMissingEntitlement) = error {
                    break
                }
                throw error
            }
        }

        switch fetchItem(account: reference, useDataProtection: false) {
        case .found(let secret):
            return secret
        case .notFound:
            return nil
        case .error(let error):
            throw error
        }
    }

    func delete(reference: String) throws {
        if preferDataProtectionKeychain {
            let dpStatus = deleteItem(account: reference, useDataProtection: true)
            if dpStatus != errSecSuccess
                && dpStatus != errSecItemNotFound
                && dpStatus != errSecMissingEntitlement {
                throw ProviderSecretStoreError.keychain(dpStatus)
            }
        }
        let legacyStatus = deleteItem(account: reference, useDataProtection: false)
        guard legacyStatus == errSecSuccess || legacyStatus == errSecItemNotFound else {
            throw ProviderSecretStoreError.keychain(legacyStatus)
        }
    }

    // MARK: - Helpers

    private enum FetchOutcome {
        case found(String)
        case notFound
        case error(ProviderSecretStoreError)
    }

    private func baseQuery(account: String, useDataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
#if os(macOS)
        if useDataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
#endif
        return query
    }

    private func upsert(account: String, data: Data, useDataProtection: Bool) -> OSStatus {
        let query = baseQuery(account: account, useDataProtection: useDataProtection)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return errSecSuccess }
        guard updateStatus == errSecItemNotFound else { return updateStatus }

        var insertion = query
        attributes.forEach { insertion[$0.key] = $0.value }
        return SecItemAdd(insertion as CFDictionary, nil)
    }

    private func fetchItem(account: String, useDataProtection: Bool) -> FetchOutcome {
        var query = baseQuery(account: account, useDataProtection: useDataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess, let data = result as? Data else {
            return .error(.keychain(status))
        }
        guard let secret = String(data: data, encoding: .utf8) else {
            return .error(.invalidEncoding)
        }
        return .found(secret)
    }

    private func deleteItem(account: String, useDataProtection: Bool) -> OSStatus {
        let query = baseQuery(account: account, useDataProtection: useDataProtection)
        return SecItemDelete(query as CFDictionary)
    }
}
