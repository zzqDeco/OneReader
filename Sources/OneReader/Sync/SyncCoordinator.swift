import Foundation

extension Notification.Name {
    static let oneReaderDidReceiveCloudKitPush = Notification.Name(
        "io.github.zzqDeco.OneReader.didReceiveCloudKitPush"
    )
}

actor SyncCoordinator {
    let database: LibraryDatabase
    let configuration: SyncConfiguration
    private let mergeEngine: SyncMergeEngine
    private let transport: any CloudSyncTransport
    private let onStatusUpdated: @Sendable (SyncStatusSnapshot) async -> Void
    private let onRemoteApplied: @Sendable (SyncApplyResult) async -> Void

    private var availability: SyncAvailability = .missingEntitlement(reason: "正在检查 iCloud 同步能力…")
    private var phase: SyncPhase = .disabled
    private var isTransportStarted = false
    private var isSyncInFlight = false
    private var needsFollowUpSync = false
    private var debounceTask: Task<Void, Never>?
    private var pushObserverTask: Task<Void, Never>?

    init(
        database: LibraryDatabase,
        transport: any CloudSyncTransport,
        configuration: SyncConfiguration = .fromMainBundle(),
        storagePolicy: LibraryStoragePolicy = .production,
        onStatusUpdated: @escaping @Sendable (SyncStatusSnapshot) async -> Void = { _ in },
        onRemoteApplied: @escaping @Sendable (SyncApplyResult) async -> Void = { _ in }
    ) {
        self.database = database
        self.transport = transport
        self.configuration = configuration
        self.mergeEngine = SyncMergeEngine(database: database, storagePolicy: storagePolicy)
        self.onStatusUpdated = onStatusUpdated
        self.onRemoteApplied = onRemoteApplied
    }

    deinit {
        debounceTask?.cancel()
        pushObserverTask?.cancel()
    }

    func start() async {
        database.setSyncMutationObserver { [weak self] in
            Task {
                await self?.handleLocalMutation()
            }
        }

        pushObserverTask?.cancel()
        pushObserverTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .oneReaderDidReceiveCloudKitPush) {
                guard !Task.isCancelled else { break }
                await self?.handleRemotePushNotification()
            }
        }

        availability = await transport.checkAvailability()
        let enabled = (try? database.isCloudSyncEnabled()) ?? false

        if !enabled {
            phase = .disabled
            await publishStatus()
            return
        }

        guard availability.isUsable else {
            phase = .unavailable(availability.summary)
            await publishStatus()
            return
        }

        await startTransportAndSync(backfillLocal: false)
    }

    func stop() async {
        debounceTask?.cancel()
        debounceTask = nil
        pushObserverTask?.cancel()
        pushObserverTask = nil
        database.setSyncMutationObserver(nil)
        if isTransportStarted {
            await transport.stop()
            isTransportStarted = false
        }
    }

    func setEnabled(_ enabled: Bool) async {
        do {
            try database.setCloudSyncEnabled(enabled)
        } catch {
            phase = .error(message: "无法保存同步开关：\(error.localizedDescription)", retryable: true)
            await publishStatus()
            return
        }

        availability = await transport.checkAvailability()

        if !enabled {
            debounceTask?.cancel()
            debounceTask = nil
            if isTransportStarted {
                await transport.stop()
                isTransportStarted = false
            }
            phase = .disabled
            await publishStatus()
            return
        }

        guard availability.isUsable else {
            phase = .unavailable(availability.summary)
            await publishStatus()
            return
        }

        await startTransportAndSync(backfillLocal: true)
    }

    func handleLocalMutation() async {
        let enabled = (try? database.isCloudSyncEnabled()) ?? false
        guard enabled else { return }

        await publishStatus()
        guard availability.isUsable else { return }

        debounceTask?.cancel()
        let delayNanos = UInt64(max(0.05, configuration.debounceSeconds) * 1_000_000_000)
        debounceTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanos)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.runDebouncedPush()
        }
    }

    func handleSceneBecameActive() async {
        availability = await transport.checkAvailability()
        let enabled = (try? database.isCloudSyncEnabled()) ?? false
        guard enabled else {
            phase = .disabled
            await publishStatus()
            return
        }
        guard availability.isUsable else {
            if isTransportStarted {
                await transport.stop()
                isTransportStarted = false
            }
            phase = .unavailable(availability.summary)
            await publishStatus()
            return
        }
        if !isTransportStarted {
            await startTransportAndSync(backfillLocal: false)
        } else {
            await syncNow()
        }
    }

    func handleRemotePushNotification() async {
        let enabled = (try? database.isCloudSyncEnabled()) ?? false
        guard enabled, availability.isUsable, isTransportStarted else { return }
        await syncNow()
    }

    func syncNow() async {
        availability = await transport.checkAvailability()
        let enabled = (try? database.isCloudSyncEnabled()) ?? false
        guard enabled else {
            phase = .disabled
            await publishStatus()
            return
        }
        guard availability.isUsable else {
            phase = .unavailable(availability.summary)
            await publishStatus()
            return
        }

        if !isTransportStarted {
            await startTransportAndSync(backfillLocal: false)
            return
        }

        if isSyncInFlight {
            needsFollowUpSync = true
            return
        }

        isSyncInFlight = true
        repeat {
            needsFollowUpSync = false
            phase = .syncing(detail: "正在同步资料库…")
            await publishStatus()

            do {
                await transport.notifyPendingLocalChanges()
                try await transport.syncNow()
                let lastErr = try? database.loadLastSyncError()
                if let lastErr {
                    phase = .error(message: lastErr, retryable: true)
                } else {
                    phase = .idle
                }
            } catch {
                let message = error.localizedDescription
                try? database.saveLastSyncError(message)
                phase = .error(message: message, retryable: true)
            }
            await publishStatus()
        } while needsFollowUpSync
        isSyncInFlight = false
    }

    func resetSyncState() async {
        debounceTask?.cancel()
        debounceTask = nil
        do {
            try database.resetCloudSyncMetadataPreservingLibrary()
            try await transport.resetState()
            let enabled = (try? database.isCloudSyncEnabled()) ?? false
            if enabled {
                _ = try database.enqueueAllLocalRecordsForSync()
                if isTransportStarted {
                    await transport.stop()
                    isTransportStarted = false
                }
                availability = await transport.checkAvailability()
                if availability.isUsable {
                    await startTransportAndSync(backfillLocal: false)
                } else {
                    phase = .unavailable(availability.summary)
                    await publishStatus()
                }
            } else {
                phase = .disabled
                await publishStatus()
            }
        } catch {
            phase = .error(message: "重建同步状态失败：\(error.localizedDescription)", retryable: true)
            await publishStatus()
        }
    }

    func currentStatus() -> SyncStatusSnapshot {
        let isEnabled = (try? database.isCloudSyncEnabled()) ?? false
        let deviceID = (try? database.syncDeviceID()) ?? ""
        let lastSyncedAt = try? database.loadLastSyncDate()
        let pendingUploads = (try? database.pendingSyncChangeCount()) ?? 0
        let blobStats = (try? database.syncBlobStats()) ?? (pendingCount: 0, syncedCount: 0, syncedBytes: 0)
        let deferredCount = (try? database.deferredSyncRecordCount()) ?? 0
        let lastError = try? database.loadLastSyncError()

        return SyncStatusSnapshot(
            isEnabled: isEnabled,
            availability: availability,
            phase: phase,
            containerID: configuration.containerID,
            deviceID: deviceID,
            lastSyncedAt: lastSyncedAt,
            pendingUploadCount: pendingUploads,
            pendingBlobCount: blobStats.pendingCount,
            syncedBlobCount: blobStats.syncedCount,
            syncedBlobBytes: blobStats.syncedBytes,
            deferredRecordCount: deferredCount,
            lastError: lastError
        )
    }

    // MARK: - Private

    private func startTransportAndSync(backfillLocal: Bool) async {
        if backfillLocal {
            _ = try? database.enqueueAllLocalRecordsForSync()
        }
        do {
            if !isTransportStarted {
                try await transport.start(
                    onRemoteBatch: { [weak self] batch in
                        guard let self else { return SyncApplyResult() }
                        return try await self.applyRemoteBatch(batch)
                    },
                    onStatusEvent: { [weak self] newPhase, _, _ in
                        await self?.handleTransportStatusEvent(newPhase)
                    }
                )
                isTransportStarted = true
            }
            await syncNow()
        } catch {
            let message = error.localizedDescription
            try? database.saveLastSyncError(message)
            phase = availability.isUsable
                ? .error(message: message, retryable: true)
                : .unavailable(message)
            await publishStatus()
        }
    }

    private func runDebouncedPush() async {
        debounceTask = nil
        await syncNow()
    }

    private func applyRemoteBatch(_ batch: SyncRemoteBatch) async throws -> SyncApplyResult {
        let result = try mergeEngine.apply(batch: batch)
        await publishStatus()
        if result.appliedCount > 0
            || !result.newlyMaterializedSnapshotIDs.isEmpty
            || !result.affectedSpaceIDs.isEmpty
            || batch.zoneWasReset {
            await onRemoteApplied(result)
        }
        return result
    }

    private func handleTransportStatusEvent(_ newPhase: SyncPhase) async {
        phase = newPhase
        await publishStatus()
    }

    private func publishStatus() async {
        let snapshot = currentStatus()
        await onStatusUpdated(snapshot)
    }
}
