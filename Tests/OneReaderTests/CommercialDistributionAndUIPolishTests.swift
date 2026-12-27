import Foundation
import Security
import SwiftUI
@testable import OneReader
import XCTest

final class CommercialDistributionAndUIPolishTests: XCTestCase {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testPrivacyManifestAndStoreComplianceMetadata() throws {
        let privacyURL = repositoryRoot.appendingPathComponent("Resources/PrivacyInfo.xcprivacy")
        let privacyData = try Data(contentsOf: privacyURL)
        let privacy = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: privacyData, format: nil) as? [String: Any]
        )
        XCTAssertEqual(privacy["NSPrivacyTracking"] as? Bool, false)
        let apiTypes = try XCTUnwrap(privacy["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var reasonsByCategory: [String: Set<String>] = [:]
        for item in apiTypes {
            if let category = item["NSPrivacyAccessedAPIType"] as? String,
               let reasons = item["NSPrivacyAccessedAPITypeReasons"] as? [String] {
                reasonsByCategory[category] = Set(reasons)
            }
        }
        XCTAssertTrue(reasonsByCategory["NSPrivacyAccessedAPICategoryDiskSpace"]?.contains("E174.1") == true)
        XCTAssertTrue(reasonsByCategory["NSPrivacyAccessedAPICategoryFileTimestamp"]?.contains("C617.1") == true)
        XCTAssertTrue(reasonsByCategory["NSPrivacyAccessedAPICategoryUserDefaults"]?.contains("CA92.1") == true)

        for plistName in ["Resources/Info.plist", "Resources/Info-iOS.plist"] {
            let plistData = try Data(contentsOf: repositoryRoot.appendingPathComponent(plistName))
            let plist = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
            )
            XCTAssertEqual(plist["ITSAppUsesNonExemptEncryption"] as? Bool, false, plistName)
            XCTAssertEqual(
                plist["LSApplicationCategoryType"] as? String,
                "public.app-category.productivity",
                plistName
            )
        }
    }

    @MainActor
    func testProviderProfileDeletionPromotesReplacementAndDeletesSecret() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-ProviderDelete-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let secrets = InMemoryProviderSecretStore()
        let model = AppModel(
            libraryRootURL: root,
            defaults: UserDefaults(suiteName: "OneReader.ProviderDelete.\(UUID().uuidString)")!,
            secretStore: secrets,
            automaticBootstrap: false
        )
        await model.bootstrap()
        let database = try XCTUnwrap(model.database)

        let refA = await secrets.save(secret: "sk-secret-alpha", reference: nil)
        let refB = await secrets.save(secret: "sk-secret-beta", reference: nil)

        let primary = ProviderProfile(
            id: "provider-primary",
            displayName: "Primary Cloud",
            kind: .openAIResponses,
            modelID: "gpt-5-mini",
            keychainReference: refA,
            isDefault: true
        )
        let secondary = ProviderProfile(
            id: "provider-secondary",
            displayName: "Backup Claude",
            kind: .anthropicMessages,
            modelID: "claude-sonnet-4-5",
            keychainReference: refB,
            isDefault: false
        )
        try database.saveProviderProfile(primary)
        try database.saveProviderProfile(secondary)

        let sampleFile = root.appendingPathComponent("provider-space.md")
        try "# Space\n\nBody.".write(to: sampleFile, atomically: true, encoding: .utf8)
        let library = try XCTUnwrap(model.managedLibrary)
        let space = try await library.importLocalSource(at: sampleFile).space
        try database.setProviderOverride(profileID: primary.id, forSpaceID: space.id)
        try model.reloadLibraryState()
        XCTAssertEqual(model.providerProfiles.count, 2)

        model.deleteProviderProfile(primary.id)
        for _ in 0..<40 where model.providerProfiles.count != 1 {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(model.providerProfiles.map(\.id), [secondary.id])
        XCTAssertEqual(model.providerProfiles.first?.isDefault, true)
        let remainingSecretA = await secrets.secret(for: refA)
        let remainingSecretB = await secrets.secret(for: refB)
        XCTAssertNil(remainingSecretA)
        XCTAssertEqual(remainingSecretB, "sk-secret-beta")

        // Space override cascaded cleanly and now resolves to the promoted default.
        let resolvedForSpace = try database.providerProfile(forSpaceID: space.id)
        XCTAssertEqual(resolvedForSpace?.id, secondary.id)
    }

    func testSearchSnippetFormatterPreservesBracketsAndHighlightsMatches() throws {
        let raw = "See citation [1] and array[0] for \u{001E}CloudKit\u{001F} sync details."
        let plain = SearchSnippetFormatter.plainText(raw)
        XCTAssertEqual(plain, "See citation [1] and array[0] for CloudKit sync details.")

        let attributed = SearchSnippetFormatter.attributed(raw)
        XCTAssertEqual(String(attributed.characters), plain)

        var highlightedSegments: [String] = []
        for run in attributed.runs where run.inlinePresentationIntent == .stronglyEmphasized {
            highlightedSegments.append(String(attributed[run.range].characters))
        }
        XCTAssertEqual(highlightedSegments, ["CloudKit"])
    }

    func testFTSSearchPreservesLiteralBracketsInContextSnippets() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-SnippetBrackets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try LibraryDatabase(rootURL: root)
        let library = try ManagedLibrary(database: database)
        let registry = try AdapterRegistry.standard(database: database)
        let coordinator = AdapterCoordinator(database: database, registry: registry)

        let sourceFile = root.appendingPathComponent("brackets-note.md")
        try """
        # Bracket Preservation

        Citation [1] references items[0] while discussing quantumrelativity engines.
        """.write(to: sourceFile, atomically: true, encoding: .utf8)

        let imported = try await library.importLocalSource(at: sourceFile)
        _ = try await coordinator.prepareAndIndex(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id
        )

        let hits = try database.searchObservations(
            query: "quantumrelativity",
            snapshotID: imported.snapshot.id,
            limit: 10
        )
        XCTAssertFalse(hits.isEmpty)
        let plain = SearchSnippetFormatter.plainText(hits[0].context)
        XCTAssertTrue(plain.contains("[1]"), "Expected citation bracket [1] to remain intact: \(plain)")
        XCTAssertTrue(plain.contains("items[0]"), "Expected code bracket items[0] to remain intact: \(plain)")
        XCTAssertTrue(hits[0].context.contains(SearchSnippetFormatter.matchStart))
        XCTAssertTrue(hits[0].context.contains(SearchSnippetFormatter.matchEnd))
    }

    @MainActor
    func testSingleSourceSummaryAndEffectiveFavoriteParity() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-SidebarParity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let model = AppModel(
            libraryRootURL: root,
            defaults: UserDefaults(suiteName: "OneReader.SidebarParity.\(UUID().uuidString)")!,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        let library = try XCTUnwrap(model.managedLibrary)

        let mdFile = root.appendingPathComponent("guide.md")
        try "# Guide\n\nHello OneReader.".write(to: mdFile, atomically: true, encoding: .utf8)
        let imported = try await library.importLocalSource(at: mdFile)
        try model.reloadLibraryState()

        XCTAssertEqual(model.spaceSourceSummary(for: imported.space.id), "Markdown")
        XCTAssertFalse(model.isSpaceEffectivelyFavorite(imported.space.id))

        model.toggleSourceFavorite(imported.source.id)
        XCTAssertTrue(model.isSpaceEffectivelyFavorite(imported.space.id))

        model.selectedCollection = .favorites
        XCTAssertEqual(model.visibleSpaces.map(\.id), [imported.space.id])
    }

    @MainActor
    func testConfirmLargeImportForInboxRoutesThroughCaptureQueue() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-LargeInbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let model = AppModel(
            libraryRootURL: root,
            defaults: UserDefaults(suiteName: "OneReader.LargeInbox.\(UUID().uuidString)")!,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()

        let sampleFile = root.appendingPathComponent("large-sample.md")
        try "# Large Sample\n\nBody text.".write(to: sampleFile, atomically: true, encoding: .utf8)

        model.largeImportConfirmation = LargeImportConfirmation(
            request: .local(sampleFile),
            destination: .inbox,
            byteCount: 5 * 1_024 * 1_024 * 1_024
        )
        model.confirmLargeImport()
        XCTAssertNil(model.largeImportConfirmation)

        for _ in 0..<80 where model.captureJobs.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.captureJobs.count, 1)
        XCTAssertEqual(model.captureJobs.first?.receipt.displayName, "large-sample.md")
    }

    @MainActor
    func testManualStorageMaintenanceAndKeychainEntitlementProbe() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-StorageMaint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let model = AppModel(
            libraryRootURL: root,
            defaults: UserDefaults(suiteName: "OneReader.StorageMaint.\(UUID().uuidString)")!,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()

        await model.performManualStorageMaintenance()
        XCTAssertFalse(model.isRunningStorageMaintenance)
        XCTAssertNotNil(model.lastStorageMaintenanceMessage)
        XCTAssertGreaterThan(model.storageSummary.databaseBytes, 0)

        // Unsigned test host process safely detects absence of Data Protection Keychain entitlement on macOS.
#if os(macOS)
        XCTAssertFalse(KeychainProviderSecretStore.hasDataProtectionKeychainEntitlement())
#endif
    }

    func testKeychainProviderSecretStoreMigrationAndEntitlementFallback() async throws {
#if os(macOS)
        let mock = MockSecItemBackend()
        let legacyStore = KeychainProviderSecretStore(preferDataProtectionKeychain: false, backend: mock)
        let ref = try await legacyStore.save(secret: "sk-legacy-secret", reference: nil)
        XCTAssertEqual(mock.storedValue(account: ref, dataProtection: false), "sk-legacy-secret")
        XCTAssertNil(mock.storedValue(account: ref, dataProtection: true))

        // Entitled store transparently migrates legacy secret to Data Protection Keychain and removes legacy copy.
        let entitledStore = KeychainProviderSecretStore(preferDataProtectionKeychain: true, backend: mock)
        let migrated = try await entitledStore.secret(for: ref)
        XCTAssertEqual(migrated, "sk-legacy-secret")
        XCTAssertEqual(mock.storedValue(account: ref, dataProtection: true), "sk-legacy-secret")
        XCTAssertNil(mock.storedValue(account: ref, dataProtection: false))

        // Saving updates Data Protection copy without deleting it.
        _ = try await entitledStore.save(secret: "sk-rotated-secret", reference: ref)
        let rotated = try await entitledStore.secret(for: ref)
        XCTAssertEqual(rotated, "sk-rotated-secret")
        XCTAssertEqual(mock.storedValue(account: ref, dataProtection: true), "sk-rotated-secret")

        // Delete removes both stores cleanly.
        try await entitledStore.delete(reference: ref)
        let afterDelete = try await entitledStore.secret(for: ref)
        XCTAssertNil(afterDelete)

        // When Data Protection returns errSecMissingEntitlement (-34018), store falls back safely to standard keychain.
        let unentitledMock = MockSecItemBackend(rejectDataProtection: true)
        let fallbackStore = KeychainProviderSecretStore(preferDataProtectionKeychain: true, backend: unentitledMock)
        let fallbackRef = try await fallbackStore.save(secret: "sk-fallback-secret", reference: nil)
        let fallbackRead = try await fallbackStore.secret(for: fallbackRef)
        XCTAssertEqual(fallbackRead, "sk-fallback-secret")
        try await fallbackStore.delete(reference: fallbackRef)
        let afterFallbackDelete = try await fallbackStore.secret(for: fallbackRef)
        XCTAssertNil(afterFallbackDelete)
#endif
    }

    func testReadingToolSearchContentStripsSnippetHighlightMarkersAndKeepsBrackets() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-ToolSearchClean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try LibraryDatabase(rootURL: root)
        let library = try ManagedLibrary(database: database)
        let registry = try AdapterRegistry.standard(database: database)
        let coordinator = AdapterCoordinator(database: database, registry: registry)
        let toolHost = ReadingToolHost(database: database, coordinator: coordinator, registry: registry)

        let sourceFile = root.appendingPathComponent("agent-search.md")
        try """
        # Evidence

        See citation [1] and items[0] about astrodynamics verification.
        """.write(to: sourceFile, atomically: true, encoding: .utf8)

        let imported = try await library.importLocalSource(at: sourceFile)
        _ = try await coordinator.prepareAndIndex(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id
        )
        let manifest = try database.currentSnapshotManifest(spaceID: imported.space.id)
        let result = try await toolHost.execute(
            .searchContent,
            arguments: ReadingToolArguments(
                sourceID: imported.source.id,
                snapshotID: imported.snapshot.id,
                query: "astrodynamics",
                limit: 5
            ),
            spaceID: imported.space.id,
            snapshotManifest: manifest,
            runID: "test-run-search",
            limits: .standard
        )
        XCTAssertTrue(result.content.contains("[1]"))
        XCTAssertTrue(result.content.contains("items[0]"))
        XCTAssertTrue(result.content.contains("astrodynamics"))
        XCTAssertFalse(result.content.contains(SearchSnippetMarkers.matchStart))
        XCTAssertFalse(result.content.contains(SearchSnippetMarkers.matchEnd))
    }

    @MainActor
    func testDeleteProviderProfileSkipsRetiredOllamaRowAndCompactSheetDefersSettings() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-ProviderOllamaSkip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let model = AppModel(
            libraryRootURL: root,
            defaults: UserDefaults(suiteName: "OneReader.ProviderOllamaSkip.\(UUID().uuidString)")!,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        let database = try XCTUnwrap(model.database)

        // Insert a retired legacy 'ollama' row directly to ensure default promotion ignores it.
        try await database.pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO provider_profiles
                        (id, display_name, provider_kind, endpoint, model_id,
                         keychain_reference, is_default, created_at, updated_at,
                         context_window, timeout_seconds, capabilities_json)
                    VALUES ('legacy-ollama', 'Legacy Ollama', 'ollama', NULL,
                            'llama3', NULL, 0, ?, ?, 32768, 120, X'5B5D')
                    """,
                arguments: [Date.now.addingTimeInterval(60), Date.now.addingTimeInterval(60)]
            )
        }
        let primary = ProviderProfile(
            id: "provider-a",
            displayName: "Primary",
            kind: .appleOnDevice,
            modelID: "apple-on-device",
            isDefault: true
        )
        let backup = ProviderProfile(
            id: "provider-b",
            displayName: "Backup",
            kind: .openAIResponses,
            modelID: "gpt-5-mini",
            keychainReference: "ref-b",
            isDefault: false,
            updatedAt: Date.now.addingTimeInterval(-60)
        )
        try database.saveProviderProfile(primary)
        try database.saveProviderProfile(backup)

        _ = try database.deleteProviderProfile(id: primary.id)
        let remaining = try database.fetchProviderProfiles()
        XCTAssertEqual(remaining.map(\.id), [backup.id])
        XCTAssertEqual(remaining.first?.isDefault, true)

        // Compact navigation sheet handoff sets .provider tab and presents Settings only after dismissal.
        XCTAssertFalse(model.isSettingsSheetPresented)
        model.deferProviderSettingsUntilCompactSheetDismisses()
        XCTAssertEqual(model.selectedSettingsTab, .provider)
        XCTAssertFalse(model.isSettingsSheetPresented)
        model.completeCompactInspectorDismissal()
        XCTAssertTrue(model.isSettingsSheetPresented)
    }
}

private final class MockSecItemBackend: KeychainSecItemBackend, @unchecked Sendable {
    private let lock = NSLock()
    private let rejectDataProtection: Bool
    private var legacyItems: [String: Data] = [:]
    private var dataProtectionItems: [String: Data] = [:]

    init(rejectDataProtection: Bool = false) {
        self.rejectDataProtection = rejectDataProtection
    }

    func storedValue(account: String, dataProtection: Bool) -> String? {
        lock.withLock {
            let store = dataProtection ? dataProtectionItems : legacyItems
            return store[account].flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    private func isDataProtection(_ query: [String: Any]) -> Bool {
        (query[kSecUseDataProtectionKeychain as String] as? Bool) == true
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            let dp = isDataProtection(attributes)
            if dp && rejectDataProtection { return errSecMissingEntitlement }
            guard let account = attributes[kSecAttrAccount as String] as? String,
                  let data = attributes[kSecValueData as String] as? Data else {
                return errSecParam
            }
            if dp {
                if dataProtectionItems[account] != nil { return errSecDuplicateItem }
                dataProtectionItems[account] = data
            } else {
                if legacyItems[account] != nil { return errSecDuplicateItem }
                legacyItems[account] = data
            }
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            let dp = isDataProtection(query)
            if dp && rejectDataProtection { return errSecMissingEntitlement }
            guard let account = query[kSecAttrAccount as String] as? String,
                  let data = attributes[kSecValueData as String] as? Data else {
                return errSecParam
            }
            if dp {
                guard dataProtectionItems[account] != nil else { return errSecItemNotFound }
                dataProtectionItems[account] = data
            } else {
                guard legacyItems[account] != nil else { return errSecItemNotFound }
                legacyItems[account] = data
            }
            return errSecSuccess
        }
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        lock.withLock {
            let dp = isDataProtection(query)
            if dp && rejectDataProtection { return (errSecMissingEntitlement, nil) }
            guard let account = query[kSecAttrAccount as String] as? String else {
                return (errSecParam, nil)
            }
            let data = dp ? dataProtectionItems[account] : legacyItems[account]
            guard let data else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, data)
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            let dp = isDataProtection(query)
            if dp && rejectDataProtection { return errSecMissingEntitlement }
            guard let account = query[kSecAttrAccount as String] as? String else {
                return errSecParam
            }
            if dp {
                return dataProtectionItems.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
            } else {
                return legacyItems.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
            }
        }
    }
}
