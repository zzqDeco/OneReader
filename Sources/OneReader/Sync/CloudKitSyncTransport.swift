import CloudKit
import Foundation
import OSLog

/// Native Apple CloudKit `CKSyncEngine` transport bound to the user's private
/// database (`OneReaderLibraryZone`). Strictly gated by `CloudKitEntitlementChecker`
/// so ad-hoc macOS or Personal Team iOS builds never instantiate `CKContainer`.
final class CloudKitSyncTransport: NSObject, CloudSyncTransport, @unchecked Sendable {
    private static let logger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "CloudKitSyncTransport"
    )

    /// Per-generation delegate proxy bound to a single `start()` invocation so a retired
    /// `CKSyncEngine` from a prior `stop()` can never adopt or interfere with a new generation.
    private final class EngineDelegateProxy: NSObject, CKSyncEngineDelegate, @unchecked Sendable {
        private weak var owner: CloudKitSyncTransport?
        private let generation: UInt64

        init(owner: CloudKitSyncTransport, generation: UInt64) {
            self.owner = owner
            self.generation = generation
            super.init()
        }

        func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
            await owner?.handleEvent(event, syncEngine: syncEngine, generation: generation)
        }

        func nextRecordZoneChangeBatch(
            _ context: CKSyncEngine.SendChangesContext,
            syncEngine: CKSyncEngine
        ) async -> CKSyncEngine.RecordZoneChangeBatch? {
            await owner?.nextRecordZoneChangeBatch(context, syncEngine: syncEngine, generation: generation)
        }

        func nextFetchChangesOptions(
            _ context: CKSyncEngine.FetchChangesContext,
            syncEngine: CKSyncEngine
        ) async -> CKSyncEngine.FetchChangesOptions {
            guard let owner else { return context.options }
            return await owner.nextFetchChangesOptions(context, syncEngine: syncEngine, generation: generation)
        }
    }

    private let configuration: SyncConfiguration
    private let database: LibraryDatabase
    private let blobArchiver: SnapshotBlobArchiver
    private let stateQueue = DispatchQueue(label: "io.github.zzqDeco.OneReader.CloudKitSyncTransport")

    private struct InFlightSubmission: Sendable {
        let key: SyncRecordKey
        let mutationToken: String?
        let updatedAt: Date?
        let deviceID: String?
        let contentHash: String?
        let blobDigest: String?
        let blobUncompressedByteCount: Int64?
    }

    private var syncEngine: CKSyncEngine?
    private var activeDelegateProxy: EngineDelegateProxy?
    private var container: CKContainer?
    private var onRemoteBatch: (@Sendable (SyncRemoteBatch) async throws -> SyncApplyResult)?
    private var onStatusEvent: (@Sendable (SyncPhase, Date?, String?) async -> Void)?
    private var stagedUploadFiles: [CKRecord.ID: URL] = [:]
    private var inFlightSubmissions: [CKRecord.ID: InFlightSubmission] = [:]
    private var activeGeneration: UInt64 = 0
    private var fetchCycleError: String?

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
        try Task.checkCancellation()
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
            do {
                guard let data = try database.loadSyncEngineStateData() else { return nil }
                return try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
            } catch {
                Self.logger.error(
                    "Failed to restore persisted CKSyncEngine state; starting from fresh sync state: \(error.localizedDescription, privacy: .public)"
                )
                return nil
            }
        }()

        let (startGeneration, proxy): (UInt64, EngineDelegateProxy) = stateQueue.sync {
            self.activeGeneration &+= 1
            let generation = self.activeGeneration
            let delegateProxy = EngineDelegateProxy(owner: self, generation: generation)
            self.container = ckContainer
            self.syncEngine = nil
            self.activeDelegateProxy = delegateProxy
            self.onRemoteBatch = onRemoteBatch
            self.onStatusEvent = onStatusEvent
            return (generation, delegateProxy)
        }

        let engineConfig = CKSyncEngine.Configuration(
            database: ckContainer.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: proxy
        )
        let engine = CKSyncEngine(engineConfig)

        let isAdopted = stateQueue.sync { () -> Bool in
            guard self.activeGeneration == startGeneration else {
                return false
            }
            self.syncEngine = engine
            return true
        }
        guard isAdopted else { throw CancellationError() }

        let zone = CKRecordZone(zoneName: configuration.zoneName)
        engine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
        await enqueueDatabaseOutboxIntoEngine(engine, generation: startGeneration)
    }

    func stop() async {
        let filesToClean: [URL] = stateQueue.sync {
            activeGeneration &+= 1
            activeDelegateProxy = nil
            fetchCycleError = nil
            let files = Array(stagedUploadFiles.values)
            stagedUploadFiles.removeAll()
            inFlightSubmissions.removeAll()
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
        let active: (engine: CKSyncEngine, generation: UInt64)? = stateQueue.sync {
            guard let engine = syncEngine else { return nil }
            return (engine, activeGeneration)
        }
        guard let active else { return }
        await enqueueDatabaseOutboxIntoEngine(active.engine, generation: active.generation)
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

        await enqueueDatabaseOutboxIntoEngine(engine, generation: runGeneration)
        guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
        try await engine.fetchChanges()
        guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
        try await pullIncrementalZoneChangesDirectly(engine: engine, generation: runGeneration)
        guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
        await retryMissingBlobDownloadsIfNeeded(generation: runGeneration)
        // Loop sendChanges while database outbox tranches remain so initial backfills
        // exceeding 500 records complete without requiring additional manual triggers.
        var sendPass = 0
        while sendPass < 20 {
            guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
            sendPass += 1
            await enqueueDatabaseOutboxIntoEngine(engine, generation: runGeneration)
            guard isGenerationActive(runGeneration), !Task.isCancelled else { return }
            if engine.state.pendingRecordZoneChanges.isEmpty && engine.state.pendingDatabaseChanges.isEmpty { break }
            try await engine.sendChanges()
            let remaining = (try? database.pendingSyncChangeCount()) ?? 0
            if remaining == 0 { break }
        }
    }

    func resetState() async throws {
        try database.saveSyncEngineStateData(nil)
        try database.saveSyncZoneChangeTokenData(nil, zoneName: configuration.zoneName)
    }

    // MARK: - CKSyncEngineDelegate

    fileprivate func handleEvent(
        _ event: CKSyncEngine.Event,
        syncEngine: CKSyncEngine,
        generation: UInt64
    ) async {
        guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
        let handlers: (
            statusHandler: (@Sendable (SyncPhase, Date?, String?) async -> Void)?,
            batchHandler: (@Sendable (SyncRemoteBatch) async throws -> SyncApplyResult)?
        ) = stateQueue.sync {
            guard activeGeneration == generation else { return (nil, nil) }
            return (onStatusEvent, onRemoteBatch)
        }
        let statusHandler = handlers.statusHandler
        let batchHandler = handlers.batchHandler

        switch event {
        case .stateUpdate(let stateUpdate):
            do {
                let encoded = try JSONEncoder().encode(stateUpdate.stateSerialization)
                guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
                try database.saveSyncEngineStateData(encoded)
            } catch {
                Self.logger.error("Failed to persist CKSyncEngine state: \(error.localizedDescription)")
            }

        case .accountChange(let accountChange):
            switch accountChange.changeType {
            case .signIn:
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                do {
                    _ = try database.enqueueAllLocalRecordsForSync()
                } catch {
                    let message = "iCloud 登录后排队同步本地记录失败：\(error.localizedDescription)"
                    Self.logger.error("\(message, privacy: .public)")
                    persistSyncErrorBestEffort(message)
                    await statusHandler?(.error(message: message, retryable: true), nil, message)
                    return
                }
                await enqueueDatabaseOutboxIntoEngine(syncEngine, generation: generation)
                let lastSyncDate: Date?
                do {
                    lastSyncDate = try database.loadLastSyncDate()
                } catch {
                    Self.logger.error("Failed to load last sync date on sign-in: \(error.localizedDescription, privacy: .public)")
                    lastSyncDate = nil
                }
                await statusHandler?(.idle, lastSyncDate, nil)
            case .signOut:
                clearStagedUploadState()
                // Never delete local Library data on iCloud sign-out.
                do {
                    try database.resetCloudSyncMetadataPreservingLibrary()
                } catch {
                    let message = "退出 iCloud 时清理同步元数据失败：\(error.localizedDescription)"
                    Self.logger.error("\(message, privacy: .public)")
                    persistSyncErrorBestEffort(message)
                    await statusHandler?(.error(message: message, retryable: true), nil, message)
                    return
                }
                await statusHandler?(
                    .unavailable("已退出 iCloud 账号，本地阅读数据完整保留。"),
                    nil,
                    nil
                )
            case .switchAccounts:
                clearStagedUploadState()
                do {
                    try database.resetCloudSyncMetadataPreservingLibrary()
                } catch {
                    let message = "切换 iCloud 账户时清理旧同步元数据失败：\(error.localizedDescription)"
                    Self.logger.error("\(message, privacy: .public)")
                    persistSyncErrorBestEffort(message)
                    await statusHandler?(.error(message: message, retryable: true), nil, message)
                    return
                }
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                do {
                    _ = try database.enqueueAllLocalRecordsForSync()
                } catch {
                    let message = "切换 iCloud 账户后排队同步本地记录失败：\(error.localizedDescription)"
                    Self.logger.error("\(message, privacy: .public)")
                    persistSyncErrorBestEffort(message)
                    await statusHandler?(.error(message: message, retryable: true), nil, message)
                    return
                }
                await enqueueDatabaseOutboxIntoEngine(syncEngine, generation: generation)
                await statusHandler?(.idle, nil, nil)
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let fetchedDatabaseChanges):
            let targetZoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
            let wasDeleted = fetchedDatabaseChanges.deletions.contains { $0.zoneID == targetZoneID }
            if wasDeleted {
                do {
                    _ = try await batchHandler?(SyncRemoteBatch(zoneWasReset: true))
                } catch is CancellationError {
                    return
                } catch {
                    guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
                    let message = "处理云端同步分区重置失败：\(error.localizedDescription)"
                    Self.logger.error("\(message, privacy: .public)")
                    stateQueue.sync { fetchCycleError = message }
                    persistSyncErrorBestEffort(message)
                    await statusHandler?(.error(message: message, retryable: true), nil, message)
                    return
                }
                guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                await enqueueDatabaseOutboxIntoEngine(syncEngine, generation: generation)
            }

        case .fetchedRecordZoneChanges(let fetchedChanges):
            let targetZoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
            var upserts: [SyncEnvelope] = []
            var deletes: [SyncTombstone] = []
            var surfacedError: String?
            for modification in fetchedChanges.modifications where modification.record.recordID.zoneID == targetZoneID {
                do {
                    let envelope = try CloudKitRecordCodec.decode(record: modification.record)
                    upserts.append(envelope)
                } catch {
                    let message = error.localizedDescription
                    Self.logger.error(
                        "Rejected untrusted CloudKit record \(modification.record.recordID.recordName, privacy: .public): \(message, privacy: .public)"
                    )
                    surfacedError = surfacedError ?? message
                }
            }
            for deletion in fetchedChanges.deletions where deletion.recordID.zoneID == targetZoneID {
                do {
                    let key = try CloudKitRecordCodec.key(from: deletion.recordID)
                    // Compatibility with legacy hard-deleted CloudKit records that carry no
                    // embedded `(deletedAt, deviceID)` fields; new deletes upload as soft-delete
                    // (`isDeleted = 1`) envelopes.
                    deletes.append(
                        SyncTombstone(key: key, deletedAt: .now, deviceID: "cloudkit-server")
                    )
                } catch {
                    let message = error.localizedDescription
                    Self.logger.error(
                        "Rejected CloudKit deletion \(deletion.recordID.recordName, privacy: .public): \(message, privacy: .public)"
                    )
                    surfacedError = surfacedError ?? message
                }
            }
            if !upserts.isEmpty || !deletes.isEmpty {
                do {
                    let applyResult = try await batchHandler?(SyncRemoteBatch(upserts: upserts, deletes: deletes))
                    guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
                    if let firstError = applyResult?.errors.first {
                        surfacedError = surfacedError ?? firstError
                    }
                    await enqueueDatabaseOutboxIntoEngine(syncEngine, generation: generation)
                } catch is CancellationError {
                    return
                } catch {
                    surfacedError = surfacedError ?? error.localizedDescription
                }
            }
            guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
            if let surfacedError {
                try? database.saveLastSyncError(surfacedError)
                await statusHandler?(.error(message: surfacedError, retryable: true), nil, surfacedError)
            }

        case .sentRecordZoneChanges(let sentChanges):
            var needsOutboxRefill = false
            var needsZoneRecreate = false
            var serverConflictEnvelopes: [SyncEnvelope] = []
            var latestError: String?

            for savedRecord in sentChanges.savedRecords {
                defer { cleanupStagedUpload(for: savedRecord.recordID) }
                let submission = popInFlightSubmission(for: savedRecord.recordID)

                let resolvedKey: SyncRecordKey
                let resolvedUpdatedAt: Date
                let resolvedDeviceID: String
                let resolvedContentHash: String
                let resolvedBlob: (digest: String, uncompressedByteCount: Int64)?

                if let submission,
                   let updatedAt = submission.updatedAt,
                   let deviceID = submission.deviceID,
                   let contentHash = submission.contentHash {
                    resolvedKey = submission.key
                    resolvedUpdatedAt = updatedAt
                    resolvedDeviceID = deviceID
                    resolvedContentHash = contentHash
                    if let digest = submission.blobDigest,
                       let byteCount = submission.blobUncompressedByteCount {
                        resolvedBlob = (digest, byteCount)
                    } else {
                        resolvedBlob = nil
                    }
                } else {
                    do {
                        let envelope = try CloudKitRecordCodec.decode(record: savedRecord)
                        resolvedKey = envelope.key
                        resolvedUpdatedAt = envelope.updatedAt
                        resolvedDeviceID = envelope.modifiedByDeviceID
                        resolvedContentHash = try envelope.contentHash()
                        if case .snapshotBlob(let blob)? = envelope.payload {
                            resolvedBlob = (blob.digest, blob.uncompressedByteCount)
                        } else {
                            resolvedBlob = nil
                        }
                    } catch {
                        let message = "解析已保存的 CloudKit 记录失败（\(savedRecord.recordID.recordName)）：\(error.localizedDescription)"
                        Self.logger.error("\(message, privacy: .public)")
                        latestError = latestError ?? message
                        if let key = submission?.key ?? (try? CloudKitRecordCodec.key(from: savedRecord.recordID)) {
                            try? database.markPendingSyncChangeFailed(key, error: error.localizedDescription)
                        }
                        needsOutboxRefill = true
                        continue
                    }
                }

                do {
                    try database.saveSyncRecordVersion(
                        SyncRecordVersion(
                            key: resolvedKey,
                            updatedAt: resolvedUpdatedAt,
                            deviceID: resolvedDeviceID,
                            contentHash: resolvedContentHash,
                            systemFields: CloudKitRecordCodec.encodeSystemFields(of: savedRecord)
                        )
                    )
                    if let resolvedBlob {
                        try database.upsertSyncBlobState(
                            SyncBlobStateRecord(
                                digest: resolvedBlob.digest,
                                snapshotID: nil,
                                state: .uploaded,
                                byteCount: resolvedBlob.uncompressedByteCount,
                                updatedAt: .now,
                                lastError: nil
                            )
                        )
                    }
                    if let submittedToken = submission?.mutationToken {
                        let cleared = try database.clearPendingSyncChange(
                            resolvedKey,
                            expectedToken: submittedToken
                        )
                        if !cleared {
                            // A newer local edit or deletion arrived while this upload was in flight.
                            needsOutboxRefill = true
                        }
                    } else {
                        needsOutboxRefill = true
                    }
                } catch {
                    let message = "更新已保存记录的本地同步状态失败（\(savedRecord.recordID.recordName)）：\(error.localizedDescription)"
                    Self.logger.error("\(message, privacy: .public)")
                    latestError = latestError ?? message
                    needsOutboxRefill = true
                }
            }

            for deletedID in sentChanges.deletedRecordIDs {
                defer { cleanupStagedUpload(for: deletedID) }
                let submission = popInFlightSubmission(for: deletedID)
                do {
                    let key = try CloudKitRecordCodec.key(from: deletedID)
                    if let submittedToken = submission?.mutationToken {
                        let cleared = try database.clearPendingSyncChange(
                            key,
                            expectedToken: submittedToken
                        )
                        if !cleared {
                            needsOutboxRefill = true
                        }
                    } else {
                        needsOutboxRefill = true
                    }
                } catch {
                    let message = "更新已删除记录的本地同步状态失败（\(deletedID.recordName)）：\(error.localizedDescription)"
                    Self.logger.error("\(message, privacy: .public)")
                    latestError = latestError ?? message
                    needsOutboxRefill = true
                }
            }

            for failedSave in sentChanges.failedRecordSaves {
                let recordID = failedSave.record.recordID
                cleanupStagedUpload(for: recordID)
                _ = popInFlightSubmission(for: recordID)
                let error = failedSave.error
                switch error.code {
                case .serverRecordChanged:
                    if let serverRecord = error.serverRecord {
                        do {
                            let envelope = try CloudKitRecordCodec.decode(record: serverRecord)
                            // Reconcile all server conflicts (including retained soft-delete records
                            // colliding with pending upserts or deletes) atomically via
                            // `SyncMergeEngine.apply` below so `systemFields` are preserved and newer
                            // local upserts/tombstones win before re-enqueueing.
                            serverConflictEnvelopes.append(envelope)
                        } catch let decodeError {
                            let message = "解析冲突的服务端 CloudKit 记录失败（\(recordID.recordName)）：\(decodeError.localizedDescription)"
                            Self.logger.error("\(message, privacy: .public)")
                            latestError = latestError ?? message
                            if let key = try? CloudKitRecordCodec.key(from: recordID) {
                                try? database.markPendingSyncChangeFailed(key, error: decodeError.localizedDescription)
                            }
                        }
                    }
                case .zoneNotFound:
                    needsZoneRecreate = true
                case .quotaExceeded:
                    let message = "iCloud 存储空间不足，无法上传更多文档快照。"
                    latestError = message
                    if let key = try? CloudKitRecordCodec.key(from: recordID) {
                        try? database.markPendingSyncChangeFailed(key, error: message)
                    }
                case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited:
                    let message = "网络或 iCloud 服务暂时不可用，已排队等待自动重试。"
                    latestError = message
                    if let key = try? CloudKitRecordCodec.key(from: recordID) {
                        try? database.markPendingSyncChangeFailed(key, error: message)
                    }
                default:
                    let message = error.localizedDescription
                    latestError = message
                    if let key = try? CloudKitRecordCodec.key(from: recordID) {
                        try? database.markPendingSyncChangeFailed(key, error: message)
                    }
                }
            }

            for failedDelete in sentChanges.failedRecordDeletes {
                cleanupStagedUpload(for: failedDelete.key)
                _ = popInFlightSubmission(for: failedDelete.key)
                let message = failedDelete.value.localizedDescription
                Self.logger.error(
                    "CloudKit record delete failed for \(failedDelete.key.recordName, privacy: .public): \(message, privacy: .public)"
                )
                latestError = latestError ?? message
                if let key = try? CloudKitRecordCodec.key(from: failedDelete.key) {
                    try? database.markPendingSyncChangeFailed(key, error: message)
                }
            }

            if !serverConflictEnvelopes.isEmpty {
                do {
                    let applyResult = try await batchHandler?(SyncRemoteBatch(upserts: serverConflictEnvelopes))
                    guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
                    if let firstError = applyResult?.errors.first {
                        latestError = latestError ?? firstError
                    }
                } catch is CancellationError {
                    return
                } catch {
                    latestError = latestError ?? error.localizedDescription
                }
                needsOutboxRefill = true
            }
            guard isEngineGenerationActive(syncEngine, generation: generation) else { return }
            if needsZoneRecreate {
                let zone = CKRecordZone(zoneName: configuration.zoneName)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
                needsOutboxRefill = true
            }
            if needsOutboxRefill || ((try? database.pendingSyncChangeCount()) ?? 0) > 0 {
                await enqueueDatabaseOutboxIntoEngine(syncEngine, generation: generation)
            }
            if let latestError {
                try? database.saveLastSyncError(latestError)
                await statusHandler?(.error(message: latestError, retryable: true), nil, latestError)
            }

        case .willFetchChanges:
            stateQueue.sync { fetchCycleError = nil }
            try? database.saveLastSyncError(nil)
            await statusHandler?(.syncing(detail: "正在从 iCloud 拉取变更…"), nil, nil)

        case .didFetchChanges:
            let cycleErr = stateQueue.sync { () -> String? in
                let err = fetchCycleError
                fetchCycleError = nil
                return err
            }
            let lastErr = cycleErr ?? (try? database.loadLastSyncError())
            if let lastErr {
                let previousSyncDate = try? database.loadLastSyncDate()
                await statusHandler?(.error(message: lastErr, retryable: true), previousSyncDate, lastErr)
            } else {
                let now = Date.now
                try? database.saveLastSyncDate(now)
                await statusHandler?(.idle, now, nil)
            }

        case .willSendChanges:
            await statusHandler?(.syncing(detail: "正在向 iCloud 上传变更…"), nil, nil)

        case .didSendChanges:
            let lastErr = try? database.loadLastSyncError()
            if let lastErr {
                let previousSyncDate = try? database.loadLastSyncDate()
                await statusHandler?(.error(message: lastErr, retryable: true), previousSyncDate, lastErr)
            } else {
                let now = Date.now
                try? database.saveLastSyncDate(now)
                await statusHandler?(.idle, now, nil)
            }

        case .sentDatabaseChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break

        @unknown default:
            break
        }
    }

    fileprivate func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext,
        syncEngine: CKSyncEngine,
        generation: UInt64
    ) async -> CKSyncEngine.FetchChangesOptions {
        guard isEngineGenerationActive(syncEngine, generation: generation) else {
            return context.options
        }
        var options = context.options
        let targetZoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
        if !options.prioritizedZoneIDs.contains(targetZoneID) {
            options.prioritizedZoneIDs.insert(targetZoneID, at: 0)
        }
        return options
    }

    fileprivate func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine,
        generation: UInt64
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isEngineGenerationActive(syncEngine, generation: generation),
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

        // Record mutation tokens for any legacy pending hard deletes before handing the batch to CKSyncEngine.
        for change in selected {
            if case .deleteRecord(let recordID) = change,
               let key = try? CloudKitRecordCodec.key(from: recordID),
               let pending = try? database.pendingSyncChange(for: key) {
                recordInFlightSubmission(
                    InFlightSubmission(
                        key: key,
                        mutationToken: pending.mutationToken,
                        updatedAt: nil,
                        deviceID: nil,
                        contentHash: nil,
                        blobDigest: nil,
                        blobUncompressedByteCount: nil
                    ),
                    for: recordID
                )
            }
        }

        let zoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: selected) { recordID in
            guard self.isEngineGenerationActive(syncEngine, generation: generation),
                  (try? self.database.isCloudSyncEnabled()) == true else {
                return nil
            }
            guard let key = try? CloudKitRecordCodec.key(from: recordID) else {
                return nil
            }
            let pending = try? self.database.pendingSyncChange(for: key)
            var stagedURL: URL?
            do {
                let envelope: SyncEnvelope
                if let pending, pending.changeKind == .delete {
                    let tombstone = try self.database.syncTombstone(for: key)
                    let deviceID: String
                    if let tombstoneDeviceID = tombstone?.deviceID {
                        deviceID = tombstoneDeviceID
                    } else {
                        deviceID = try self.database.syncDeviceID()
                    }
                    let version = try self.database.syncRecordVersion(for: key)
                    envelope = SyncEnvelope(
                        key: key,
                        updatedAt: tombstone?.deletedAt ?? pending.enqueuedAt,
                        modifiedByDeviceID: deviceID,
                        isDeleted: true,
                        payload: nil,
                        systemFields: version?.systemFields
                    )
                } else {
                    let archiver = self.blobArchiver
                    guard let built = try self.database.buildOutgoingSyncEnvelope(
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
                    envelope = built
                }
                let blobInfo: (digest: String, byteCount: Int64)?
                if case .snapshotBlob(let blob)? = envelope.payload {
                    stagedURL = blob.assetFileURL
                    blobInfo = (blob.digest, blob.uncompressedByteCount)
                } else {
                    blobInfo = nil
                }
                let contentHash = try envelope.contentHash()
                let record = try CloudKitRecordCodec.encode(envelope: envelope, zoneID: zoneID)
                self.recordInFlightSubmission(
                    InFlightSubmission(
                        key: envelope.key,
                        mutationToken: pending?.mutationToken,
                        updatedAt: envelope.updatedAt,
                        deviceID: envelope.modifiedByDeviceID,
                        contentHash: contentHash,
                        blobDigest: blobInfo?.digest,
                        blobUncompressedByteCount: blobInfo?.byteCount
                    ),
                    for: record.recordID
                )
                if let stagedURL {
                    self.recordStagedUpload(stagedURL, for: record.recordID)
                }
                return record
            } catch {
                if let stagedURL {
                    try? FileManager.default.removeItem(at: stagedURL)
                }
                try? self.database.markPendingSyncChangeFailed(key, error: error.localizedDescription)
                Self.logger.error(
                    "Failed building outgoing record \(recordID.recordName, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                return nil
            }
        }
    }

    // MARK: - Helpers

    private func isEngineGenerationActive(_ engine: CKSyncEngine, generation: UInt64) -> Bool {
        stateQueue.sync {
            guard activeGeneration == generation else { return false }
            return syncEngine == nil || syncEngine === engine
        }
    }

    private static func zoneErrorCode(_ error: any Error, zoneID: CKRecordZone.ID) -> CKError.Code? {
        guard let ckError = error as? CKError else { return nil }
        if ckError.code == .partialFailure,
           let itemError = ckError.partialErrorsByItemID?[zoneID] as? CKError {
            return itemError.code
        }
        return ckError.code
    }

    private func isGenerationActive(_ generation: UInt64) -> Bool {
        stateQueue.sync {
            syncEngine != nil && activeGeneration == generation
        }
    }

    private func pullIncrementalZoneChangesDirectly(
        engine: CKSyncEngine,
        generation: UInt64
    ) async throws {
        let snapshot: (
            container: CKContainer,
            batchHandler: @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
            statusHandler: (@Sendable (SyncPhase, Date?, String?) async -> Void)?
        )? = stateQueue.sync {
            guard syncEngine != nil,
                  activeGeneration == generation,
                  let container,
                  let onRemoteBatch else {
                return nil
            }
            return (container, onRemoteBatch, onStatusEvent)
        }
        guard let snapshot else { return }
        let targetZoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)

        var currentToken: CKServerChangeToken? = {
            guard let data = try? database.loadSyncZoneChangeTokenData(zoneName: configuration.zoneName) else {
                return nil
            }
            return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
        }()

        let maxPages = 200
        var pageCount = 0
        var moreComing = true
        var didResetExpiredToken = false
        var surfacedError: String?

        while moreComing && pageCount < maxPages {
            guard isGenerationActive(generation), !Task.isCancelled else { return }
            pageCount += 1

            let page: (
                modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, any Error>],
                deletions: [CKDatabase.RecordZoneChange.Deletion],
                changeToken: CKServerChangeToken,
                moreComing: Bool
            )
            do {
                page = try await snapshot.container.privateCloudDatabase.recordZoneChanges(
                    inZoneWith: targetZoneID,
                    since: currentToken,
                    desiredKeys: CloudKitRecordCodec.metadataDesiredKeys
                )
            } catch {
                guard isGenerationActive(generation), !Task.isCancelled else { return }
                let errorCode = Self.zoneErrorCode(error, zoneID: targetZoneID)
                switch errorCode {
                case .changeTokenExpired where currentToken != nil && !didResetExpiredToken:
                    didResetExpiredToken = true
                    currentToken = nil
                    try database.saveSyncZoneChangeTokenData(nil, zoneName: configuration.zoneName)
                    moreComing = true
                    continue
                case .zoneNotFound, .userDeletedZone:
                    let shouldResetLocalSync = (currentToken != nil) || (errorCode == .userDeletedZone)
                    try database.saveSyncZoneChangeTokenData(nil, zoneName: configuration.zoneName)
                    if shouldResetLocalSync {
                        _ = try await snapshot.batchHandler(SyncRemoteBatch(zoneWasReset: true))
                        guard isGenerationActive(generation), !Task.isCancelled else { return }
                    }
                    engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: targetZoneID))])
                    await enqueueDatabaseOutboxIntoEngine(engine, generation: generation)
                    return
                default:
                    throw error
                }
            }

            guard isGenerationActive(generation), !Task.isCancelled else { return }

            var upserts: [SyncEnvelope] = []
            var deletes: [SyncTombstone] = []
            for (recordID, modResult) in page.modificationResultsByID where recordID.zoneID == targetZoneID {
                switch modResult {
                case .success(let modification):
                    if CloudKitRecordCodec.isLiveSnapshotBlobWithoutAsset(modification.record) {
                        // `metadataDesiredKeys` intentionally omits `payloadAsset` to avoid
                        // double-downloading or echoing large CKAssets; companion `ORSnapshot`
                        // records mark missing digests `.missingLocal` for on-demand download
                        // in `retryMissingBlobDownloadsIfNeeded`.
                        continue
                    }
                    do {
                        let envelope = try CloudKitRecordCodec.decode(record: modification.record)
                        upserts.append(envelope)
                    } catch {
                        let message = error.localizedDescription
                        Self.logger.error(
                            "Rejected untrusted CloudKit record \(recordID.recordName, privacy: .public): \(message, privacy: .public)"
                        )
                        surfacedError = surfacedError ?? message
                    }
                case .failure(let error):
                    let message = error.localizedDescription
                    Self.logger.error(
                        "Failed fetching CloudKit record \(recordID.recordName, privacy: .public): \(message, privacy: .public)"
                    )
                    surfacedError = surfacedError ?? message
                }
            }

            for deletion in page.deletions where deletion.recordID.zoneID == targetZoneID {
                do {
                    let key = try CloudKitRecordCodec.key(from: deletion.recordID)
                    deletes.append(
                        SyncTombstone(key: key, deletedAt: .now, deviceID: "cloudkit-server")
                    )
                } catch {
                    let message = error.localizedDescription
                    Self.logger.error(
                        "Rejected CloudKit deletion \(deletion.recordID.recordName, privacy: .public): \(message, privacy: .public)"
                    )
                    surfacedError = surfacedError ?? message
                }
            }

            if !upserts.isEmpty || !deletes.isEmpty {
                let applyResult = try await snapshot.batchHandler(SyncRemoteBatch(upserts: upserts, deletes: deletes))
                guard isGenerationActive(generation), !Task.isCancelled else { return }
                if let firstError = applyResult.errors.first {
                    surfacedError = surfacedError ?? firstError
                }
                await enqueueDatabaseOutboxIntoEngine(engine, generation: generation)
            }

            guard isGenerationActive(generation), !Task.isCancelled else { return }
            // Persist the new token only AFTER batchHandler succeeds and this generation is
            // still active so stopped/reset runs never advance past unapplied records.
            if surfacedError == nil,
               let tokenData = try? NSKeyedArchiver.archivedData(
                   withRootObject: page.changeToken,
                   requiringSecureCoding: true
               ) {
                try database.saveSyncZoneChangeTokenData(tokenData, zoneName: configuration.zoneName)
            }

            currentToken = page.changeToken
            moreComing = page.moreComing
        }

        guard isGenerationActive(generation), !Task.isCancelled else { return }
        if let surfacedError {
            try? database.saveLastSyncError(surfacedError)
            let previousSyncDate = try? database.loadLastSyncDate()
            await snapshot.statusHandler?(.error(message: surfacedError, retryable: true), previousSyncDate, surfacedError)
        } else if let existingError = try? database.loadLastSyncError(), !existingError.isEmpty {
            let previousSyncDate = try? database.loadLastSyncDate()
            await snapshot.statusHandler?(.error(message: existingError, retryable: true), previousSyncDate, existingError)
        } else if !moreComing {
            let now = Date.now
            try? database.saveLastSyncDate(now)
            await snapshot.statusHandler?(.idle, now, nil)
        }
    }

    private func retryMissingBlobDownloadsIfNeeded(generation: UInt64) async {
        let snapshot: (
            container: CKContainer,
            batchHandler: @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult
        )? = stateQueue.sync {
            guard syncEngine != nil,
                  activeGeneration == generation,
                  let container,
                  let onRemoteBatch else {
                return nil
            }
            return (container, onRemoteBatch)
        }
        guard let snapshot else { return }

        let zoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
        var pass = 0
        while pass < 16 {
            guard isGenerationActive(generation), !Task.isCancelled else { return }
            pass += 1
            guard let digests = try? database.retryableMissingBlobDigests(), !digests.isEmpty else {
                return
            }
            let recordIDs = digests.map {
                CloudKitRecordCodec.recordID(
                    for: SyncRecordKey(type: .snapshotBlob, recordID: $0),
                    zoneID: zoneID
                )
            }
            do {
                let results = try await snapshot.container.privateCloudDatabase.records(for: recordIDs)
                guard isGenerationActive(generation), !Task.isCancelled else { return }
                var recovered: [SyncEnvelope] = []
                for (_, outcome) in results {
                    if case .success(let record) = outcome,
                       let envelope = try? CloudKitRecordCodec.decode(record: record) {
                        recovered.append(envelope)
                    }
                }
                guard !recovered.isEmpty else { return }
                let applyResult = try await snapshot.batchHandler(SyncRemoteBatch(upserts: recovered))
                guard isGenerationActive(generation), !Task.isCancelled else { return }
                if let firstError = applyResult.errors.first {
                    try? database.saveLastSyncError(firstError)
                    return
                }
                if applyResult.appliedCount == 0 {
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                Self.logger.error("Retry fetch for missing snapshot blobs failed: \(error.localizedDescription)")
                return
            }
        }
    }

    private func enqueueDatabaseOutboxIntoEngine(_ engine: CKSyncEngine, generation: UInt64) async {
        guard isEngineGenerationActive(engine, generation: generation) else {
            return
        }
        guard let pending = try? database.pendingSyncChanges(limit: 500), !pending.isEmpty else {
            return
        }
        let zoneID = CloudKitRecordCodec.zoneID(zoneName: configuration.zoneName)
        let alreadyQueued = Set(engine.state.pendingRecordZoneChanges)
        let ordered = pending.sorted { $0.key.type.applyOrder < $1.key.type.applyOrder }
        var staleDeletes: [CKSyncEngine.PendingRecordZoneChange] = []
        let changes: [CKSyncEngine.PendingRecordZoneChange] = ordered.compactMap { item in
            let recordID = CloudKitRecordCodec.recordID(for: item.key, zoneID: zoneID)
            let legacyDelete: CKSyncEngine.PendingRecordZoneChange = .deleteRecord(recordID)
            if alreadyQueued.contains(legacyDelete) {
                staleDeletes.append(legacyDelete)
            }
            // Upload both upserts and deletes as `.saveRecord` so deletions persist as
            // `isDeleted = 1` soft-delete envelopes carrying authentic `(deletedAt, deviceID)`.
            let candidate: CKSyncEngine.PendingRecordZoneChange = .saveRecord(recordID)
            return alreadyQueued.contains(candidate) ? nil : candidate
        }
        if !staleDeletes.isEmpty {
            engine.state.remove(pendingRecordZoneChanges: staleDeletes)
        }
        if !changes.isEmpty {
            engine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    private func recordInFlightSubmission(_ submission: InFlightSubmission, for recordID: CKRecord.ID) {
        stateQueue.sync {
            inFlightSubmissions[recordID] = submission
        }
    }

    private func popInFlightSubmission(for recordID: CKRecord.ID) -> InFlightSubmission? {
        stateQueue.sync {
            inFlightSubmissions.removeValue(forKey: recordID)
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
        let previous: URL? = stateQueue.sync {
            let existing = stagedUploadFiles[recordID]
            stagedUploadFiles[recordID] = url
            return existing
        }
        if let previous, previous != url {
            try? FileManager.default.removeItem(at: previous)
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

    private func clearStagedUploadState() {
        let filesToClean: [URL] = stateQueue.sync {
            let files = Array(stagedUploadFiles.values)
            stagedUploadFiles.removeAll()
            inFlightSubmissions.removeAll()
            fetchCycleError = nil
            return files
        }
        for url in filesToClean {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func persistSyncErrorBestEffort(_ message: String) {
        do {
            try database.saveLastSyncError(message)
        } catch {
            Self.logger.error(
                "Failed to persist CloudKit sync error: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}
