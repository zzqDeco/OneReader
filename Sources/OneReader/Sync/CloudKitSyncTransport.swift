import CloudKit
import Foundation
import OSLog

/// Native Apple CloudKit `CKSyncEngine` transport bound to the user's private
/// database (`OneReaderLibraryZone`). Strictly gated by `CloudKitEntitlementChecker`
/// so ad-hoc macOS or Personal Team iOS builds never instantiate `CKContainer`.
final class CloudKitSyncTransport: NSObject, CloudSyncTransport, CKSyncEngineDelegate, @unchecked Sendable {
    private static let logger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "CloudKitSyncTransport"
    )

    private let configuration: SyncConfiguration
    private let database: LibraryDatabase
    private let blobArchiver: SnapshotBlobArchiver
    private let stateQueue = DispatchQueue(label: "io.github.zzqDeco.OneReader.CloudKitSyncTransport")

    private var syncEngine: CKSyncEngine?
    private var container: CKContainer?
    private var onRemoteBatch: (@Sendable (SyncRemoteBatch) async throws -> SyncApplyResult)?
    private var onStatusEvent: (@Sendable (SyncPhase, Date?, String?) async -> Void)?
    private var stagedUploadFiles: [CKRecord.ID: URL] = [:]
    private var inFlightMutationTokens: [CKRecord.ID: String] = [:]
    private var activeGeneration: UInt64 = 0

    init(
        configuration: SyncConfiguration = .fromMainBundle(),
        database: LibraryDatabase,
        storagePolicy: LibraryStoragePolicy = .production
    ) {
        self.configuration = configuration
        self.database = database
        self.blobArchiver = SnapshotBlobArchiver(
            layout: database.layout,
            storagePolicy: storagePolicy
        )
        super.init()
    }

    func checkAvailability() async -> SyncAvailability {
        let entitlement = CloudKitEntitlementChecker.checkEntitlement(
            containerID: configuration.containerID
        )
        guard entitlement.isUsable else {
            return entitlement
        }
        do {
            let ckContainer = CKContainer(identifier: configuration.containerID)
            let status = try await ckContainer.accountStatus()
            switch status {
            case .available:
                return .available(containerID: configuration.containerID)
            case .noAccount:
                return .accountUnavailable(reason: "当前设备未登录 iCloud 账号，本地阅读不受影响。")
            case .restricted:
                return .accountUnavailable(reason: "当前设备的 iCloud 同步受系统策略限制。")
            case .temporarilyUnavailable:
                return .accountUnavailable(reason: "iCloud 账户暂时不可用，请稍后重试。")
            case .couldNotDetermine:
                return .accountUnavailable(reason: "无法确认 iCloud 账户状态，请检查网络与系统设置。")
            @unknown default:
                return .accountUnavailable(reason: "当前 iCloud 账户状态暂不可用。")
            }
        } catch {
            return .accountUnavailable(reason: "检查 iCloud 状态失败：\(error.localizedDescription)")
        }
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        let availability = await checkAvailability()
        switch availability {
        case .available:
            break
        case .missingEntitlement(let reason):
            throw SyncError.missingEntitlement(reason)
        case .accountUnavailable(let reason):
            throw SyncError.accountUnavailable(reason)
        }

        let ckContainer = CKContainer(identifier: configuration.containerID)
        let savedState: CKSyncEngine.State.Serialization? = {
            guard let data = try? database.loadSyncEngineStateData() else { return nil }
            return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }()

        let engineConfig = CKSyncEngine.Configuration(
            database: ckContainer.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: self
        )
        let engine = CKSyncEngine(engineConfig)

        stateQueue.sync {
            self.activeGeneration &+= 1
            self.container = ckContainer
            self.syncEngine = engine
            self.onRemoteBatch = onRemoteBatch
            self.onStatusEvent = onStatusEvent
        }

        let zone = CKRecordZone(zoneName: configuration.zoneName)
        engine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
        await enqueueDatabaseOutboxIntoEngine(engine)
    }

    func stop() async {
        let filesToClean: [URL] = stateQueue.sync {
            activeGeneration &+= 1
            let files = Array(stagedUploadFiles.values)
            stagedUploadFiles.removeAll()
            inFlightMutationTokens.removeAll()
            syncEngine = nil
            container = nil
            onRemoteBatch = nil
            onStatusEvent = nil
            return files
        }
        for url in filesToClean {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func notifyPendingLocalChanges() async {
        guard let engine = stateQueue.sync(execute: { syncEngine }) else { return }
        await enqueueDatabaseOutboxIntoEngine(engine)
    }

    func syncNow() async throws {
        let active: (engine: CKSyncEngine, generation: UInt64)? = stateQueue.sync {
            guard let engine = syncEngine else { return nil }
            return (engine, activeGeneration)
        }
        guard let active else {
            let availability = await checkAvailability()
            throw SyncError.missingEntitlement(availability.summary)
        }
        let (engine, runGeneration) = active
        guard isGenerationActive(runGeneration) else { return }

        await enqueueDatabaseOutboxIntoEngine(engine)
        guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
        try await engine.fetchChanges()
        guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
        await retryMissingBlobDownloadsIfNeeded(generation: runGeneration)
        // Loop sendChanges while database outbox tranches remain so initial backfills
        // exceeding 500 records complete without requiring additional manual triggers.
        var sendPass = 0
        while sendPass < 20 {
            guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
            sendPass += 1
            await enqueueDatabaseOutboxIntoEngine(engine)
            guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
            if engine.state.pendingRecordZoneChanges.isEmpty { break }
            try await engine.sendChanges()
            let remaining = (try? database.pendingSyncChangeCount()) ?? 0
            if remaining == 0 { break }
        }
    }

    func resetState() async throws {
        try database.saveSyncEngineStateData(nil)
    }

    // MARK: - CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        let isStillActive = stateQueue.sync { self.syncEngine === syncEngine }
        guard isStillActive else { return }
        let statusHandler = stateQueue.sync { onStatusEvent }
        let batchHandler = stateQueue.sync { onRemoteBatch }

        switch event {
        case .stateUpdate(let stateUpdate):
            do {
                let encoded = try JSONEncoder().encode(stateUpdate.stateSerialization)
                try database.saveSyncEngineStateData(encoded)
            } catch {
                Self.logger.error("Failed to persist CKSyncEngine state: \(error.localizedDescription)")
            }

        case .accountChange(let accountChange):
            switch accountChange.changeType {
            case .signIn:
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                _ = try? database.enqueueAllLocalRecordsForSync()
                await enqueueDatabaseOutboxIntoEngine(syncEngine)
                await statusHandler?(.idle, try? database.loadLastSyncDate(), nil)
            case .signOut:
                // Never delete local Library data on iCloud sign-out.
                try? database.resetCloudSyncMetadataPreservingLibrary()
                await statusHandler?(
                    .unavailable("已退出 iCloud 账号，本地阅读数据完整保留。"),
                    nil,
                    nil
                )
            case .switchAccounts:
                try? database.resetCloudSyncMetadataPreservingLibrary()
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                _ = try? database.enqueueAllLocalRecordsForSync()
                await enqueueDatabaseOutboxIntoEngine(syncEngine)
                await statusHandler?(.idle, nil, nil)
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let fetchedDatabaseChanges):
            let targetZoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
            let wasDeleted = fetchedDatabaseChanges.deletions.contains { $0.zoneID == targetZoneID }
            if wasDeleted {
                _ = try? await batchHandler?(SyncRemoteBatch(zoneWasReset: true))
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                await enqueueDatabaseOutboxIntoEngine(syncEngine)
            }

        case .fetchedRecordZoneChanges(let fetchedChanges):
            var upserts: [SyncEnvelope] = []
            var deletes: [SyncTombstone] = []
            for modification in fetchedChanges.modifications {
                do {
                    let envelope = try CloudKitRecordCodec.decode(record: modification.record)
                    upserts.append(envelope)
                } catch {
                    Self.logger.error("Rejected untrusted CloudKit record: \(error.localizedDescription)")
                }
            }
            for deletion in fetchedChanges.deletions {
                if let key = try? CloudKitRecordCodec.key(from: deletion.recordID) {
                    deletes.append(
                        SyncTombstone(key: key, deletedAt: .now, deviceID: "cloudkit-server")
                    )
                }
            }
            if !upserts.isEmpty || !deletes.isEmpty {
                do {
                    let applyResult = try await batchHandler?(SyncRemoteBatch(upserts: upserts, deletes: deletes))
                    if let firstError = applyResult?.errors.first {
                        try? database.saveLastSyncError(firstError)
                        await statusHandler?(.error(message: firstError, retryable: true), nil, firstError)
                    }
                    await enqueueDatabaseOutboxIntoEngine(syncEngine)
                } catch {
                    try? database.saveLastSyncError(error.localizedDescription)
                    await statusHandler?(.error(message: error.localizedDescription, retryable: true), nil, error.localizedDescription)
                }
            }

        case .sentRecordZoneChanges(let sentChanges):
            var needsOutboxRefill = false
            for savedRecord in sentChanges.savedRecords {
                cleanupStagedUpload(for: savedRecord.recordID)
                let submittedToken = popInFlightMutationToken(for: savedRecord.recordID)
                if let envelope = try? CloudKitRecordCodec.decode(record: savedRecord),
                   let hash = try? envelope.contentHash() {
                    try? database.saveSyncRecordVersion(
                        SyncRecordVersion(
                            key: envelope.key,
                            updatedAt: envelope.updatedAt,
                            deviceID: envelope.modifiedByDeviceID,
                            contentHash: hash,
                            systemFields: CloudKitRecordCodec.encodeSystemFields(of: savedRecord)
                        )
                    )
                    if case .snapshotBlob(let blob)? = envelope.payload {
                        try? database.upsertSyncBlobState(
                            SyncBlobStateRecord(
                                digest: blob.digest,
                                snapshotID: nil,
                                state: .uploaded,
                                byteCount: blob.uncompressedByteCount,
                                updatedAt: .now,
                                lastError: nil
                            )
                        )
                    }
                    if let submittedToken {
                        let cleared = (try? database.clearPendingSyncChange(
                            envelope.key,
                            expectedToken: submittedToken
                        )) ?? false
                        if !cleared {
                            // A newer local edit or deletion arrived while this upload was in flight.
                            needsOutboxRefill = true
                        }
                    } else {
                        needsOutboxRefill = true
                    }
                }
            }

            for deletedID in sentChanges.deletedRecordIDs {
                cleanupStagedUpload(for: deletedID)
                let submittedToken = popInFlightMutationToken(for: deletedID)
                if let key = try? CloudKitRecordCodec.key(from: deletedID) {
                    if let submittedToken {
                        let cleared = (try? database.clearPendingSyncChange(
                            key,
                            expectedToken: submittedToken
                        )) ?? false
                        if !cleared {
                            needsOutboxRefill = true
                        }
                    } else {
                        needsOutboxRefill = true
                    }
                }
            }

            var needsZoneRecreate = false
            var serverConflictEnvelopes: [SyncEnvelope] = []
            var latestError: String?

            for failedSave in sentChanges.failedRecordSaves {
                let recordID = failedSave.record.recordID
                cleanupStagedUpload(for: recordID)
                _ = popInFlightMutationToken(for: recordID)
                let error = failedSave.error
                switch error.code {
                case .serverRecordChanged:
                    if let serverRecord = error.serverRecord,
                       let envelope = try? CloudKitRecordCodec.decode(record: serverRecord) {
                        serverConflictEnvelopes.append(envelope)
                    }
                case .zoneNotFound:
                    needsZoneRecreate = true
                case .quotaExceeded:
                    latestError = "iCloud 存储空间不足，无法上传更多文档快照。"
                    if let key = try? CloudKitRecordCodec.key(from: recordID) {
                        try? database.markPendingSyncChangeFailed(key, error: latestError!)
                    }
                case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited:
                    latestError = "网络或 iCloud 服务暂时不可用，已排队等待自动重试。"
                    if let key = try? CloudKitRecordCodec.key(from: recordID) {
                        try? database.markPendingSyncChangeFailed(key, error: latestError!)
                    }
                default:
                    latestError = error.localizedDescription
                    if let key = try? CloudKitRecordCodec.key(from: recordID) {
                        try? database.markPendingSyncChangeFailed(key, error: error.localizedDescription)
                    }
                }
            }

            for failedDelete in sentChanges.failedRecordDeletes {
                cleanupStagedUpload(for: failedDelete.key)
                _ = popInFlightMutationToken(for: failedDelete.key)
                if let key = try? CloudKitRecordCodec.key(from: failedDelete.key) {
                    try? database.markPendingSyncChangeFailed(key, error: failedDelete.value.localizedDescription)
                }
            }

            if !serverConflictEnvelopes.isEmpty {
                _ = try? await batchHandler?(SyncRemoteBatch(upserts: serverConflictEnvelopes))
                needsOutboxRefill = true
            }
            if needsZoneRecreate {
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                needsOutboxRefill = true
            }
            if needsOutboxRefill || ((try? database.pendingSyncChangeCount()) ?? 0) > 0 {
                await enqueueDatabaseOutboxIntoEngine(syncEngine)
            }
            if let latestError {
                try? database.saveLastSyncError(latestError)
                await statusHandler?(.error(message: latestError, retryable: true), nil, latestError)
            }

        case .willFetchChanges:
            try? database.saveLastSyncError(nil)
            await statusHandler?(.syncing(detail: "正在从 iCloud 拉取变更…"), nil, nil)

        case .didFetchChanges:
            let now = Date.now
            try? database.saveLastSyncDate(now)
            let lastErr = try? database.loadLastSyncError()
            if let lastErr {
                await statusHandler?(.error(message: lastErr, retryable: true), now, lastErr)
            } else {
                await statusHandler?(.idle, now, nil)
            }

        case .willSendChanges:
            await statusHandler?(.syncing(detail: "正在向 iCloud 上传变更…"), nil, nil)

        case .didSendChanges:
            let now = Date.now
            try? database.saveLastSyncDate(now)
            let lastErr = try? database.loadLastSyncError()
            if let lastErr {
                await statusHandler?(.error(message: lastErr, retryable: true), now, lastErr)
            } else {
                await statusHandler?(.idle, now, nil)
            }

        case .sentDatabaseChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break

        @unknown default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard stateQueue.sync(execute: { self.syncEngine === syncEngine }),
              (try? database.isCloudSyncEnabled()) == true else {
            return nil
        }
        let scope = context.options.scope
        let allPending = syncEngine.state.pendingRecordZoneChanges.filter { change in
            scope.contains(change)
        }
        guard !allPending.isEmpty else { return nil }

        // Prioritize lightweight metadata records ahead of heavy snapshot blobs so notes,
        // highlights, and reading positions sync rapidly without waiting behind large PDFs.
        let metadataChanges = allPending.filter { !isBlobChange($0) }
        let selected: [CKSyncEngine.PendingRecordZoneChange]
        if !metadataChanges.isEmpty {
            selected = Array(metadataChanges.prefix(SyncConfiguration.metadataBatchLimit))
        } else {
            selected = Array(allPending.prefix(SyncConfiguration.blobBatchLimit))
        }

        // Record mutation tokens for pending deletes before handing the batch to CKSyncEngine.
        for change in selected {
            if case .deleteRecord(let recordID) = change,
               let key = try? CloudKitRecordCodec.key(from: recordID),
               let pending = try? database.pendingSyncChange(for: key) {
                recordInFlightMutationToken(pending.mutationToken, for: recordID)
            }
        }

        let zoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: selected) { recordID in
            guard self.stateQueue.sync(execute: { self.syncEngine === syncEngine }),
                  (try? self.database.isCloudSyncEnabled()) == true else {
                return nil
            }
            guard let key = try? CloudKitRecordCodec.key(from: recordID) else {
                return nil
            }
            let pending = try? self.database.pendingSyncChange(for: key)
            do {
                let archiver = self.blobArchiver
                guard let envelope = try self.database.buildOutgoingSyncEnvelope(
                    for: key,
                    blobProvider: { snapshot in
                        try archiver.pack(snapshot: snapshot)
                    }
                ) else {
                    if let token = pending?.mutationToken {
                        _ = try? self.database.clearPendingSyncChange(key, expectedToken: token)
                    }
                    return nil
                }
                let record = try CloudKitRecordCodec.encode(envelope: envelope, zoneID: zoneID)
                if let token = pending?.mutationToken {
                    self.recordInFlightMutationToken(token, for: record.recordID)
                }
                if case .snapshotBlob(let blob)? = envelope.payload, let stagedURL = blob.assetFileURL {
                    self.recordStagedUpload(stagedURL, for: record.recordID)
                }
                return record
            } catch {
                try? self.database.markPendingSyncChangeFailed(key, error: error.localizedDescription)
                Self.logger.error("Failed building outgoing record \(recordID.recordName): \(error.localizedDescription)")
                return nil
            }
        }
    }

    // MARK: - Helpers

    private func isGenerationActive(_ generation: UInt64) -> Bool {
        stateQueue.sync {
            syncEngine != nil && activeGeneration == generation
        }
    }

    private func retryMissingBlobDownloadsIfNeeded(generation: UInt64) async {
        guard isGenerationActive(generation),
              let ckContainer = stateQueue.sync(execute: { container }),
              let batchHandler = stateQueue.sync(execute: { onRemoteBatch }) else {
            return
        }
        guard let digests = try? database.retryableMissingBlobDigests(), !digests.isEmpty else {
            return
        }
        let zoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
        let recordIDs = digests.map {
            CloudKitRecordCodec.recordID(
                for: SyncRecordKey(type: .snapshotBlob, recordID: $0),
                zoneID: zoneID
            )
        }
        do {
            let results = try await ckContainer.privateCloudDatabase.records(for: recordIDs)
            guard isGenerationActive(generation), !Task.isCancelled else { return }
            var recovered: [SyncEnvelope] = []
            for (_, outcome) in results {
                if case .success(let record) = outcome,
                   let envelope = try? CloudKitRecordCodec.decode(record: record) {
                    recovered.append(envelope)
                }
            }
            if !recovered.isEmpty {
                let applyResult = try await batchHandler(SyncRemoteBatch(upserts: recovered))
                if let firstError = applyResult.errors.first {
                    try? database.saveLastSyncError(firstError)
                }
            }
        } catch {
            Self.logger.error("Retry fetch for missing snapshot blobs failed: \(error.localizedDescription)")
        }
    }

    private func enqueueDatabaseOutboxIntoEngine(_ engine: CKSyncEngine) async {
        guard stateQueue.sync(execute: { self.syncEngine === engine }) else {
            return
        }
        guard let pending = try? database.pendingSyncChanges(limit: 500), !pending.isEmpty else {
            return
        }
        let zoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
        let alreadyQueued = Set(engine.state.pendingRecordZoneChanges)
        let ordered = pending.sorted { $0.key.type.applyOrder < $1.key.type.applyOrder }
        let changes: [CKSyncEngine.PendingRecordZoneChange] = ordered.compactMap { item in
            let recordID = CloudKitRecordCodec.recordID(for: item.key, zoneID: zoneID)
            let candidate: CKSyncEngine.PendingRecordZoneChange
            switch item.changeKind {
            case .upsert:
                candidate = .saveRecord(recordID)
            case .delete:
                candidate = .deleteRecord(recordID)
            }
            return alreadyQueued.contains(candidate) ? nil : candidate
        }
        if !changes.isEmpty {
            engine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    private func recordInFlightMutationToken(_ token: String, for recordID: CKRecord.ID) {
        stateQueue.sync {
            inFlightMutationTokens[recordID] = token
        }
    }

    private func popInFlightMutationToken(for recordID: CKRecord.ID) -> String? {
        stateQueue.sync {
            inFlightMutationTokens.removeValue(forKey: recordID)
        }
    }

    private func isBlobChange(_ change: CKSyncEngine.PendingRecordZoneChange) -> Bool {
        switch change {
        case .saveRecord(let recordID), .deleteRecord(let recordID):
            return recordID.recordName.hasPrefix("\(SyncRecordType.snapshotBlob.keyPrefix):")
        @unknown default:
            return false
        }
    }

    private func recordStagedUpload(_ url: URL, for recordID: CKRecord.ID) {
        stateQueue.sync {
            if let previous = stagedUploadFiles[recordID] {
                try? FileManager.default.removeItem(at: previous)
            }
            stagedUploadFiles[recordID] = url
        }
    }

    private func cleanupStagedUpload(for recordID: CKRecord.ID) {
        let removed = stateQueue.sync {
            stagedUploadFiles.removeValue(forKey: recordID)
        }
        if let removed {
            try? FileManager.default.removeItem(at: removed)
        }
    }
}
