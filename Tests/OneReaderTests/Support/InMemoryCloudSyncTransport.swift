import CloudKit
import Foundation
@testable import OneReader

// MARK: - Deterministic Multi-Device In-Memory Transport (for Automated Testing)

actor InMemoryCloudSyncServer {
    struct StoredEntry: Sendable {
        let key: SyncRecordKey
        let record: CKRecord
        let changeTag: String
        let copiedAssetURL: URL?
        let sequence: Int64
    }

    private var entries: [SyncRecordKey: StoredEntry] = [:]
    private var tombstones: [SyncRecordKey: (SyncTombstone, Int64)] = [:]
    private var nextSequence: Int64 = 1
    private let assetDirectory: URL
    var deliverOutOfOrder = false

    init() {
        assetDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-InMemoryCloudKit-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: assetDirectory)
    }

    func setDeliverOutOfOrder(_ enabled: Bool) {
        deliverOutOfOrder = enabled
    }

    func allStoredKeys() -> Set<SyncRecordKey> {
        Set(entries.keys)
    }

    var onBeforeUpsert: (@Sendable (SyncRecordKey) async -> Void)?

    func setOnBeforeUpsert(_ hook: (@Sendable (SyncRecordKey) async -> Void)?) {
        onBeforeUpsert = hook
    }

    func fetchRecords(keys: [SyncRecordKey]) throws -> [SyncEnvelope] {
        keys.compactMap { key in
            guard let entry = entries[key] else { return nil }
            return try? CloudKitRecordCodec.decode(record: entry.record)
        }
    }

    func upsert(record: CKRecord, key: SyncRecordKey) async throws -> CKRecord {
        if let hook = onBeforeUpsert {
            await hook(key)
        }
        var copiedAssetURL: URL?
        if let asset = record["payloadAsset"] as? CKAsset, let sourceURL = asset.fileURL {
            let dest = assetDirectory.appendingPathComponent("\(UUID().uuidString).asset")
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            record["payloadAsset"] = CKAsset(fileURL: dest)
            copiedAssetURL = dest
        }
        let seq = nextSequence
        nextSequence += 1
        let tag = "tag-\(seq)"
        entries[key] = StoredEntry(
            key: key,
            record: record,
            changeTag: tag,
            copiedAssetURL: copiedAssetURL,
            sequence: seq
        )
        tombstones.removeValue(forKey: key)
        return record
    }

    func delete(key: SyncRecordKey, deviceID: String, at date: Date) throws {
        let seq = nextSequence
        nextSequence += 1
        entries.removeValue(forKey: key)
        tombstones[key] = (SyncTombstone(key: key, deletedAt: date, deviceID: deviceID), seq)
    }

    func fetchChanges(
        sinceSequence: Int64
    ) throws -> (batch: SyncRemoteBatch, newSequence: Int64) {
        var upserts: [SyncEnvelope] = []
        for entry in entries.values where entry.sequence > sinceSequence {
            if let envelope = try? CloudKitRecordCodec.decode(record: entry.record) {
                upserts.append(envelope)
            }
        }
        if deliverOutOfOrder {
            upserts.sort { $0.key.type.applyOrder > $1.key.type.applyOrder }
        }
        let deletes = tombstones.values
            .filter { $0.1 > sinceSequence }
            .map(\.0)
        return (
            SyncRemoteBatch(upserts: upserts, deletes: deletes, zoneWasReset: false),
            nextSequence - 1
        )
    }
}

actor InMemoryCloudSyncTransport: CloudSyncTransport {
    private let server: InMemoryCloudSyncServer
    private let database: LibraryDatabase
    private let blobArchiver: SnapshotBlobArchiver
    private let availabilityOverride: SyncAvailability
    private var onRemoteBatch: (@Sendable (SyncRemoteBatch) async throws -> SyncApplyResult)?
    private var onStatusEvent: (@Sendable (SyncPhase, Date?, String?) async -> Void)?
    private var lastFetchedSequence: Int64 = 0
    private var isStarted = false
    private var activeGeneration: UInt64 = 0

    init(
        server: InMemoryCloudSyncServer,
        database: LibraryDatabase,
        storagePolicy: LibraryStoragePolicy = .production,
        availability: SyncAvailability = .available(containerID: SyncConfiguration.defaultContainerID)
    ) {
        self.server = server
        self.database = database
        self.blobArchiver = SnapshotBlobArchiver(layout: database.layout, storagePolicy: storagePolicy)
        self.availabilityOverride = availability
    }

    func checkAvailability() async -> SyncAvailability {
        availabilityOverride
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        guard availabilityOverride.isUsable else {
            throw SyncError.missingEntitlement(availabilityOverride.summary)
        }
        self.onRemoteBatch = onRemoteBatch
        self.onStatusEvent = onStatusEvent
        self.activeGeneration &+= 1
        self.isStarted = true
    }

    func stop() async {
        activeGeneration &+= 1
        isStarted = false
    }

    func notifyPendingLocalChanges() async {
        // Explicit syncNow() or SyncCoordinator debounce drives push/pull deterministically.
    }

    func resetState() async throws {
        lastFetchedSequence = 0
    }

    func syncNow() async throws {
        guard availabilityOverride.isUsable else {
            throw SyncError.missingEntitlement(availabilityOverride.summary)
        }
        guard isStarted, let onRemoteBatch else { return }
        let runGeneration = activeGeneration

        func isStillActive() -> Bool {
            isStarted && activeGeneration == runGeneration && !Task.isCancelled
        }

        await onStatusEvent?(.syncing(detail: "正在拉取远端变更…"), nil, nil)
        guard isStillActive() else { return }
        let fetched = try await server.fetchChanges(sinceSequence: lastFetchedSequence)
        guard isStillActive() else { return }
        lastFetchedSequence = fetched.newSequence
        var lastApplyError: String?
        if fetched.batch.zoneWasReset || !fetched.batch.upserts.isEmpty || !fetched.batch.deletes.isEmpty {
            let applyResult = try await onRemoteBatch(fetched.batch)
            if let firstError = applyResult.errors.first {
                lastApplyError = firstError
            }
        }
        guard isStillActive() else { return }

        // Explicitly retry any immutable snapshot blobs whose previous download/install failed
        // transiently (e.g. disk full) even though the zone change sequence already advanced.
        let retryDigests = (try? database.retryableMissingBlobDigests()) ?? []
        if !retryDigests.isEmpty {
            let retryKeys = retryDigests.map { SyncRecordKey(type: .snapshotBlob, recordID: $0) }
            let retryEnvelopes = try await server.fetchRecords(keys: retryKeys)
            guard isStillActive() else { return }
            if !retryEnvelopes.isEmpty {
                let retryResult = try await onRemoteBatch(SyncRemoteBatch(upserts: retryEnvelopes))
                if let firstError = retryResult.errors.first {
                    lastApplyError = firstError
                }
            }
        }
        guard isStillActive() else { return }

        await onStatusEvent?(.syncing(detail: "正在上传本地变更…"), nil, nil)
        guard isStillActive() else { return }
        let deviceID = try database.syncDeviceID()

        var tempFiles: [URL] = []
        defer {
            for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        }

        // Drain the entire outbox across bounded tranches, preserving any mutation that arrives
        // while an upload is in flight by verifying `mutationToken` before clearing.
        var pass = 0
        while pass < 20 {
            guard isStillActive() else { return }
            pass += 1
            let pending = try database.pendingSyncChanges(limit: 500)
            guard !pending.isEmpty else { break }
            let orderedPending = pending.sorted { lhs, rhs in
                lhs.key.type.applyOrder < rhs.key.type.applyOrder
            }
            var madeProgress = false

            for change in orderedPending {
                guard isStillActive() else { return }
                switch change.changeKind {
                case .delete:
                    let tombstone = try database.syncTombstone(for: change.key)
                    try await server.delete(
                        key: change.key,
                        deviceID: tombstone?.deviceID ?? deviceID,
                        at: tombstone?.deletedAt ?? change.enqueuedAt
                    )
                    _ = try database.clearPendingSyncChange(change.key, expectedToken: change.mutationToken)
                    madeProgress = true

                case .upsert:
                    let archiver = self.blobArchiver
                    guard let envelope = try database.buildOutgoingSyncEnvelope(
                        for: change.key,
                        blobProvider: { snapshot in
                            try archiver.pack(snapshot: snapshot)
                        }
                    ) else {
                        if try database.clearPendingSyncChange(change.key, expectedToken: change.mutationToken) {
                            madeProgress = true
                        }
                        continue
                    }
                    if case .snapshotBlob(let blob)? = envelope.payload, let assetURL = blob.assetFileURL {
                        tempFiles.append(assetURL)
                    }
                    let record = try CloudKitRecordCodec.encode(envelope: envelope)
                    let savedRecord = try await server.upsert(record: record, key: change.key)
                    let hash = try envelope.contentHash()
                    try database.saveSyncRecordVersion(
                        SyncRecordVersion(
                            key: change.key,
                            updatedAt: envelope.updatedAt,
                            deviceID: envelope.modifiedByDeviceID,
                            contentHash: hash,
                            systemFields: CloudKitRecordCodec.encodeSystemFields(of: savedRecord)
                        )
                    )
                    if case .snapshotBlob(let blob)? = envelope.payload {
                        try database.upsertSyncBlobState(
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
                    _ = try database.clearPendingSyncChange(change.key, expectedToken: change.mutationToken)
                    madeProgress = true
                }
            }
            if !madeProgress { break }
        }

        // Pull again in case any server sequence advanced while we pushed.
        guard isStillActive() else { return }
        let postPush = try await server.fetchChanges(sinceSequence: lastFetchedSequence)
        guard isStillActive() else { return }
        lastFetchedSequence = postPush.newSequence
        let foreignUpserts = postPush.batch.upserts.filter { $0.modifiedByDeviceID != deviceID }
        let foreignDeletes = postPush.batch.deletes.filter { $0.deviceID != deviceID }
        if postPush.batch.zoneWasReset || !foreignUpserts.isEmpty || !foreignDeletes.isEmpty {
            let postResult = try await onRemoteBatch(
                SyncRemoteBatch(
                    upserts: foreignUpserts,
                    deletes: foreignDeletes,
                    zoneWasReset: postPush.batch.zoneWasReset
                )
            )
            if let firstError = postResult.errors.first {
                lastApplyError = firstError
            }
        }

        guard isStillActive() else { return }
        let now = Date.now
        try database.saveLastSyncDate(now)
        try database.saveLastSyncError(lastApplyError)
        if let lastApplyError {
            await onStatusEvent?(.error(message: lastApplyError, retryable: true), now, lastApplyError)
        } else {
            await onStatusEvent?(.idle, now, nil)
        }
    }
}
