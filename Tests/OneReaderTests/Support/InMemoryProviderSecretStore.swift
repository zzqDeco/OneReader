import Foundation
@testable import OneReader

actor InMemoryProviderSecretStore: ProviderSecretStore {
    private var values: [String: String] = [:]

    func save(secret: String, reference: String? = nil) -> String {
        let account = reference ?? "provider:\(UUID().uuidString.lowercased())"
        values[account] = secret
        return account
    }

    func secret(for reference: String) -> String? {
        values[reference]
    }

    func delete(reference: String) {
        values[reference] = nil
    }
}
