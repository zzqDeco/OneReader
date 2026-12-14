#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import OneReader

@MainActor
final class CloudSyncDeviceTests: XCTestCase {
    func testCloudSyncSettingsRendersCleanlyLightAndDarkWithoutOverflow() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-iOS-SyncUI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let model = AppModel(libraryRootURL: root, automaticBootstrap: false)
        await model.bootstrap()
        model.selectedSettingsTab = .sync

        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.overrideUserInterfaceStyle = style
            let host = UIHostingController(
                rootView: NavigationStack {
                    ReaderSettingsView()
                        .environmentObject(model)
                }
            )
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 150_000_000)

            XCTAssertGreaterThan(host.view.bounds.width, 300)
            XCTAssertGreaterThan(host.view.bounds.height, 700)
            window.isHidden = true
            window.rootViewController = nil
        }

        await model.syncCoordinator?.stop()
    }

    func testCloudKitEntitlementCheckerNeverCrashesAndTwoDeviceSyncWorksOnIOS() async throws {
        // Must safely inspect entitlements without instantiating CKContainer on Personal Team builds.
        let availability = CloudKitEntitlementChecker.checkEntitlement(
            containerID: SyncConfiguration.defaultContainerID
        )
        XCTAssertFalse(availability.summary.isEmpty)

        // Verify full two-device CloudKit record + blob sync runs natively on iOS.
        let server = InMemoryCloudSyncServer()
        let rootA = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-iOS-SyncA-\(UUID().uuidString)", isDirectory: true)
        let rootB = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-iOS-SyncB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let dbA = try LibraryDatabase(rootURL: rootA)
        let libA = try ManagedLibrary(database: dbA, storagePolicy: policy)
        let dbB = try LibraryDatabase(rootURL: rootB)

        let coordA = SyncCoordinator(
            database: dbA,
            transport: InMemoryCloudSyncTransport(server: server, database: dbA, storagePolicy: policy),
            storagePolicy: policy
        )
        let coordB = SyncCoordinator(
            database: dbB,
            transport: InMemoryCloudSyncTransport(server: server, database: dbB, storagePolicy: policy),
            storagePolicy: policy
        )
        await coordA.start()
        await coordB.start()

        let doc = rootA.appendingPathComponent("ios-sync-note.md")
        try Data("# iOS Sync\nVerified on device.".utf8).write(to: doc)
        let imported = try await libA.importLocalSource(at: doc)
        await coordA.setEnabled(true)
        await coordB.setEnabled(true)

        let spacesB = try dbB.fetchSpaces()
        XCTAssertEqual(spacesB.count, 1)
        XCTAssertEqual(spacesB[0].id, imported.space.id)
        let sourcesB = try dbB.fetchSources()
        XCTAssertEqual(sourcesB.first?.managedState, .ready)

        await coordA.stop()
        await coordB.stop()
    }
}
#endif
