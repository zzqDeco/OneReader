import Foundation
import OSLog

extension Notification.Name {
    static let oneReaderDidReceiveCloudKitPush = Notification.Name(
        "io.github.zzqDeco.OneReader.didReceiveCloudKitPush"
    )
}

actor SyncCoordinator {
    private static let logger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "SyncCoordinator"
    )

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
    private var startTask: Task<Bool, Error>?
    private var activeSyncTask: Task<String?, Never>?
    private var lifecycleGeneration: UInt64 = 0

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
        startTask?.cancel()
        activeSyncTask?.cancel()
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

        let entryGeneration = lifecycleGeneration
        availability = await transport.checkAvailability()
        guard lifecycleGeneration == entryGeneration else { return }
        let enabled: Bool
        do {
            enabled = try database.isCloudSyncEnabled()
        } catch {
            let message = "无法读取同步开关状态：\(error.localizedDescription)"
            Self.logger.error("\(message, privacy: .public)")
            phase = .error(message: message, retryable: true)
            await publishStatus()
            return
        }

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
        lifecycleGeneration &+= 1
        let shouldStopTransport = isTransportStarted || startTask != nil
        debounceTask?.cancel()
        debounceTask = nil
        pushObserverTask?.cancel()
        pushObserverTask = nil
        startTask?.cancel()
        startTask = nil
        activeSyncTask?.cancel()
        activeSyncTask = nil
        needsFollowUpSync = false
        database.setSyncMutationObserver(nil)
        if shouldStopTransport {
            isTransportStarted = false
            await transport.stop()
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

        if !enabled {
            lifecycleGeneration &+= 1
            let shouldStopTransport = isTransportStarted || startTask != nil
            debounceTask?.cancel()
            debounceTask = nil
            startTask?.cancel()
            startTask = nil
            activeSyncTask?.cancel()
            activeSyncTask = nil
            needsFollowUpSync = false
            if shouldStopTransport {
                isTransportStarted = false
                await transport.stop()
            }
            phase = .disabled
            await publishStatus()
            return
        }

        let entryGeneration = lifecycleGeneration
        availability = await transport.checkAvailability()

        guard lifecycleGeneration == entryGeneration,
              readSyncEnabled(context: "setEnabled") else {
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
        guard readSyncEnabled(context: "handleLocalMutation") else { return }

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
        let entryGeneration = lifecycleGeneration
        availability = await transport.checkAvailability()
        guard lifecycleGeneration == entryGeneration else { return }
        let enabled: Bool
        do {
            enabled = try database.isCloudSyncEnabled()
        } catch {
            let message = "无法读取同步开关状态：\(error.localizedDescription)"
            Self.logger.error("\(message, privacy: .public)")
            phase = .error(message: message, retryable: true)
            await publishStatus()
            return
        }
        guard enabled else {
            phase = .disabled
            await publishStatus()
            return
        }
        guard availability.isUsable else {
            lifecycleGeneration &+= 1
            let shouldStopTransport = isTransportStarted || startTask != nil
            startTask?.cancel()
            startTask = nil
            if shouldStopTransport {
                isTransportStarted = false
                await transport.stop()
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
        guard readSyncEnabled(context: "handleRemotePushNotification"),
              availability.isUsable,
              isTransportStarted else { return }
        await syncNow()
    }

    func syncNow() async {
        let entryGeneration = lifecycleGeneration
        availability = await transport.checkAvailability()
        guard lifecycleGeneration == entryGeneration else { return }
        let enabled: Bool
        do {
            enabled = try database.isCloudSyncEnabled()
        } catch {
            let message = "无法读取同步开关状态：\(error.localizedDescription)"
            Self.logger.error("\(message, privacy: .public)")
            persistLastSyncError(message)
            phase = .error(message: message, retryable: true)
            await publishStatus()
            return
        }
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
        defer { isSyncInFlight = false }
        let runGeneration = lifecycleGeneration
        repeat {
            needsFollowUpSync = false
            guard lifecycleGeneration == runGeneration,
                  readSyncEnabled(context: "syncNow.loop"),
                  isTransportStarted else {
                break
            }
            phase = .syncing(detail: "正在同步资料库…")
            await publishStatus()

            let transport = self.transport
            let syncTask = Task { () -> String? in
                do {
                    await transport.notifyPendingLocalChanges()
                    try Task.checkCancellation()
                    try await transport.syncNow()
                    return nil
                } catch is CancellationError {
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
            activeSyncTask = syncTask
            let runError = await syncTask.value
            if lifecycleGeneration == runGeneration {
                activeSyncTask = nil
            }

            guard lifecycleGeneration == runGeneration, isTransportStarted else {
                break
            }
            let stillEnabled: Bool
            do {
                stillEnabled = try database.isCloudSyncEnabled()
            } catch {
                let message = "同步完成后无法读取同步开关状态：\(error.localizedDescription)"
                Self.logger.error("\(message, privacy: .public)")
                persistLastSyncError(message)
                phase = .error(message: message, retryable: true)
                await publishStatus()
                break
            }
            guard stillEnabled else {
                phase = .disabled
                await publishStatus()
                break
            }

            if let runError {
                persistLastSyncError(runError)
                phase = .error(message: runError, retryable: true)
            } else if let lastErr = readLastSyncError() {
                phase = .error(message: lastErr, retryable: true)
            } else {
                phase = .idle
            }
            await publishStatus()
        } while needsFollowUpSync
    }

    func resetSyncState() async {
        lifecycleGeneration &+= 1
        let resetGeneration = lifecycleGeneration
        let shouldStopTransport = isTransportStarted || startTask != nil
        debounceTask?.cancel()
        debounceTask = nil
        startTask?.cancel()
        startTask = nil
        activeSyncTask?.cancel()
        activeSyncTask = nil
        needsFollowUpSync = false
        if shouldStopTransport {
            isTransportStarted = false
            await transport.stop()
        }
        do {
            try database.resetCloudSyncMetadataPreservingLibrary()
            try await transport.resetState()
            guard lifecycleGeneration == resetGeneration else { return }
            let enabled = try database.isCloudSyncEnabled()
            if enabled {
                _ = try database.enqueueAllLocalRecordsForSync()
                availability = await transport.checkAvailability()
                guard lifecycleGeneration == resetGeneration else { return }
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
        let isEnabled = readSyncEnabled(context: "currentStatus")
        let deviceID: String
        do {
            deviceID = try database.syncDeviceID()
        } catch {
            Self.logger.error("Failed to read sync device ID: \(error.localizedDescription, privacy: .public)")
            deviceID = ""
        }
        let lastSyncedAt: Date?
        do {
            lastSyncedAt = try database.loadLastSyncDate()
        } catch {
            Self.logger.error("Failed to read last sync date: \(error.localizedDescription, privacy: .public)")
            lastSyncedAt = nil
        }
        let pendingUploads: Int
        do {
            pendingUploads = try database.pendingSyncChangeCount()
        } catch {
            Self.logger.error("Failed to count pending sync changes: \(error.localizedDescription, privacy: .public)")
            pendingUploads = 0
        }
        let blobStats: (pendingCount: Int, syncedCount: Int, syncedBytes: Int64)
        do {
            blobStats = try database.syncBlobStats()
        } catch {
            Self.logger.error("Failed to read sync blob stats: \(error.localizedDescription, privacy: .public)")
            blobStats = (pendingCount: 0, syncedCount: 0, syncedBytes: 0)
        }
        let deferredCount: Int
        do {
            deferredCount = try database.deferredSyncRecordCount()
        } catch {
            Self.logger.error("Failed to count deferred sync records: \(error.localizedDescription, privacy: .public)")
            deferredCount = 0
        }
        let lastError = readLastSyncError()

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
        let runGeneration = lifecycleGeneration
        if backfillLocal {
            do {
                _ = try database.enqueueAllLocalRecordsForSync()
            } catch {
                let message = "排队同步本地资料库失败：\(error.localizedDescription)"
                Self.logger.error("\(message, privacy: .public)")
                persistLastSyncError(message)
                phase = .error(message: message, retryable: true)
                await publishStatus()
                return
            }
        }
        do {
            let started = try await ensureTransportStarted()
            guard started,
                  lifecycleGeneration == runGeneration,
                  readSyncEnabled(context: "startTransportAndSync.postStart") else {
                return
            }
            await syncNow()
        } catch is CancellationError {
            return
        } catch {
            guard lifecycleGeneration == runGeneration,
                  readSyncEnabled(context: "startTransportAndSync.catch") else {
                return
            }
            let message = error.localizedDescription
            persistLastSyncError(message)
            phase = availability.isUsable
                ? .error(message: message, retryable: true)
                : .unavailable(message)
            await publishStatus()
        }
    }

    private func ensureTransportStarted() async throws -> Bool {
        if isTransportStarted {
            return true
        }
        if let existing = startTask {
            do {
                let started = try await existing.value
                clearStartTaskIfMatching(existing)
                return started
            } catch {
                clearStartTaskIfMatching(existing)
                throw error
            }
        }
        let startGeneration = lifecycleGeneration
        let transport = self.transport
        let task = Task<Bool, Error> { [weak self] in
            try await transport.start(
                onRemoteBatch: { [weak self] batch in
                    guard let self else { throw CancellationError() }
                    return try await self.applyRemoteBatch(batch, generation: startGeneration)
                },
                onStatusEvent: { [weak self] newPhase, _, _ in
                    await self?.handleTransportStatusEvent(newPhase, generation: startGeneration)
                }
            )
            guard let self else {
                await transport.stop()
                return false
            }
            return await self.completeTransportStart(generation: startGeneration)
        }
        startTask = task
        do {
            let started = try await task.value
            clearStartTaskIfMatching(task)
            return started
        } catch {
            clearStartTaskIfMatching(task)
            throw error
        }
    }

    private func completeTransportStart(generation: UInt64) async -> Bool {
        guard lifecycleGeneration == generation else {
            if !isTransportStarted && startTask == nil {
                await transport.stop()
            }
            return false
        }
        let enabled: Bool
        do {
            enabled = try database.isCloudSyncEnabled()
        } catch {
            let message = "启动同步后无法读取同步开关状态：\(error.localizedDescription)"
            Self.logger.error("\(message, privacy: .public)")
            persistLastSyncError(message)
            phase = .error(message: message, retryable: true)
            if !isTransportStarted {
                await transport.stop()
            }
            await publishStatus()
            return false
        }
        guard enabled else {
            if !isTransportStarted {
                await transport.stop()
            }
            return false
        }
        isTransportStarted = true
        return true
    }

    private func clearStartTaskIfMatching(_ task: Task<Bool, Error>) {
        if startTask == task {
            startTask = nil
        }
    }

    private func runDebouncedPush() async {
        debounceTask = nil
        await syncNow()
    }

    private func applyRemoteBatch(_ batch: SyncRemoteBatch, generation: UInt64) async throws -> SyncApplyResult {
        guard lifecycleGeneration == generation,
              (isTransportStarted || startTask != nil),
              readSyncEnabled(context: "applyRemoteBatch") else {
            throw CancellationError()
        }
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

    private func handleTransportStatusEvent(_ newPhase: SyncPhase, generation: UInt64) async {
        guard lifecycleGeneration == generation,
              (isTransportStarted || startTask != nil),
              readSyncEnabled(context: "handleTransportStatusEvent") else {
            return
        }
        phase = newPhase
        await publishStatus()
    }

    private func readSyncEnabled(context: String) -> Bool {
        do {
            return try database.isCloudSyncEnabled()
        } catch {
            Self.logger.error("Failed to read sync_enabled in \(context, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func readLastSyncError() -> String? {
        do {
            return try database.loadLastSyncError()
        } catch {
            Self.logger.error("Failed to read last_error: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func persistLastSyncError(_ message: String?) {
        do {
            try database.saveLastSyncError(message)
        } catch {
            Self.logger.error("Failed to persist last_error: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func publishStatus() async {
        let snapshot = currentStatus()
        await onStatusUpdated(snapshot)
    }
}
