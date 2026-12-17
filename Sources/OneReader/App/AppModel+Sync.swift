#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation

extension AppModel {
    func configureSync(database: LibraryDatabase) {
        let configuration = SyncConfiguration.fromMainBundle()
        let transport: any CloudSyncTransport
        if let factory = syncTransportFactory {
            transport = factory(database)
        } else if libraryRootURL != nil {
            // Isolated test or acceptance Libraries never touch production iCloud containers
            // unless a test injects an explicit transport factory.
            transport = InMemoryCloudSyncTransport(
                server: InMemoryCloudSyncServer(),
                database: database,
                availability: .missingEntitlement(
                    reason: "当前为隔离测试资料库，已禁用真实 iCloud 连接。"
                )
            )
        } else {
            transport = CloudKitSyncTransport(
                configuration: configuration,
                database: database
            )
        }

        let coordinator = SyncCoordinator(
            database: database,
            transport: transport,
            configuration: configuration,
            onStatusUpdated: { [weak self] status in
                await MainActor.run {
                    self?.applySyncStatusUpdate(status)
                }
            },
            onRemoteApplied: { [weak self] result in
                await MainActor.run {
                    self?.handleSyncRemoteApplied(result)
                }
            }
        )
        self.syncCoordinator = coordinator
        syncLifecycleTask?.cancel()
        syncLifecycleTask = Task { [weak self] in
            await coordinator.start()
            await self?.registerForCloudKitRemoteNotificationsIfNeeded()
        }
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        guard let syncCoordinator else { return }
        syncLifecycleTask?.cancel()
        syncLifecycleTask = Task { [weak self] in
            await syncCoordinator.setEnabled(enabled)
            await self?.registerForCloudKitRemoteNotificationsIfNeeded()
        }
    }

    func triggerManualSync() {
        guard let syncCoordinator else { return }
        syncLifecycleTask?.cancel()
        syncLifecycleTask = Task { [weak self] in
            await syncCoordinator.syncNow()
            await self?.registerForCloudKitRemoteNotificationsIfNeeded()
        }
    }

    func resetCloudSyncState() {
        guard let syncCoordinator else { return }
        syncLifecycleTask?.cancel()
        syncLifecycleTask = Task {
            await syncCoordinator.resetSyncState()
        }
    }

    func handleForegroundSync() {
        guard let syncCoordinator else { return }
        syncLifecycleTask?.cancel()
        syncLifecycleTask = Task { [weak self] in
            await syncCoordinator.handleSceneBecameActive()
            await self?.registerForCloudKitRemoteNotificationsIfNeeded()
        }
    }

    private func applySyncStatusUpdate(_ status: SyncStatusSnapshot) {
        syncStatus = status
    }

    private func registerForCloudKitRemoteNotificationsIfNeeded() async {
        guard syncStatus.isEnabled, syncStatus.availability.isUsable else { return }
        guard libraryRootURL == nil else { return }
#if os(macOS)
        NSApplication.shared.registerForRemoteNotifications()
#else
        UIApplication.shared.registerForRemoteNotifications()
#endif
    }

    private func handleSyncRemoteApplied(_ result: SyncApplyResult) {
        let previousOpenSnapshotID = presentationDocument?.locator.snapshotID
            ?? adapterPlan?.snapshotID
            ?? currentPositionLocator?.snapshotID
        do {
            try reloadLibraryState(preservingSelection: true)
            if let selectedSpaceID, result.affectedSpaceIDs.contains(selectedSpaceID) {
                try? loadSpaceState(spaceID: selectedSpaceID)
            }
            reconcileOpenSourceAfterSync(
                previousOpenSnapshotID: previousOpenSnapshotID,
                newlyMaterializedSnapshotIDs: result.newlyMaterializedSnapshotIDs
            )
        } catch {
            notice = AppNotice(title: "同步后刷新资料库失败", message: error.localizedDescription)
        }

        // Automatically prepare deterministic adapter plans and rebuild local FTS5 search
        // projections only for active (latest) snapshots whose immutable blobs just finished syncing.
        guard !result.newlyMaterializedSnapshotIDs.isEmpty else {
            return
        }
        let snapshotIDs = result.newlyMaterializedSnapshotIDs
        Task { [weak self] in
            guard let self else { return }
            await self.indexNewlyMaterializedSyncSnapshots(snapshotIDs)
        }
    }

    func indexNewlyMaterializedSyncSnapshots(_ snapshotIDs: [String]) async {
        guard let database, let adapterCoordinator = coordinator else { return }
        for snapshotID in snapshotIDs {
            guard let snapshot = (try? database.fetchSnapshots())?.first(where: { $0.id == snapshotID }),
                  let source = (try? database.fetchSources())?.first(where: { $0.id == snapshot.sourceID }),
                  source.latestSnapshotID == snapshot.id,
                  (try? database.spaceIDs(containing: source.id))?.first != nil else {
                continue
            }
            let plan: AdapterPlan?
            if let existing = try? database.fetchAdapterPlan(snapshotID: snapshotID) {
                plan = existing
            } else {
                plan = try? await adapterCoordinator.prepare(
                    sourceID: source.id,
                    snapshotID: snapshot.id
                )
            }
            guard let plan,
                  let currentSource = (try? database.fetchSources())?.first(where: { $0.id == source.id }),
                  currentSource.latestSnapshotID == plan.snapshotID,
                  let activeSpaceID = (try? database.spaceIDs(containing: source.id))?.first else {
                continue
            }
            self.startIndexing(plan: plan, spaceID: activeSpaceID)
        }
    }
}
