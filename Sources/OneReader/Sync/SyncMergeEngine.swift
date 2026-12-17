import Foundation
import GRDB
import OSLog

struct SyncMergeEngine: Sendable {
    private static let logger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "SyncMergeEngine"
    )

    let database: LibraryDatabase
    let blobArchiver: SnapshotBlobArchiver

    init(
        database: LibraryDatabase,
        storagePolicy: LibraryStoragePolicy = .production
    ) {
        self.database = database
        self.blobArchiver = SnapshotBlobArchiver(
            layout: database.layout,
            storagePolicy: storagePolicy
        )
    }

    func apply(batch: SyncRemoteBatch) throws -> SyncApplyResult {
        var result = SyncApplyResult()

        if batch.zoneWasReset {
            try database.resetCloudSyncMetadataPreservingLibrary()
            _ = try database.enqueueAllLocalRecordsForSync()
            return result
        }

        // 1. Install incoming snapshot blobs first (outside the SQLite write lock so
        //    large ZIP extraction and SHA-256 verification never block DB readers).
        var installedBlobEnvelopes: [(SyncEnvelope, SyncSnapshotBlobPayload, String)] = []
        var metadataUpserts: [SyncEnvelope] = []
        for envelope in batch.upserts {
            guard envelope.schemaVersion == SyncEnvelope.currentSchemaVersion else {
                result.errors.append(SyncError.unsupportedSchema(envelope.schemaVersion).localizedDescription)
                continue
            }
            if case .snapshotBlob(let blobPayload)? = envelope.payload, !envelope.isDeleted {
                guard let assetURL = blobPayload.assetFileURL else {
                    result.errors.append("快照资产 \(blobPayload.digest.prefix(12)) 缺少本地临时文件")
                    continue
                }
                do {
                    let relativePath = try blobArchiver.install(blob: blobPayload, from: assetURL)
                    installedBlobEnvelopes.append((envelope, blobPayload, relativePath))
                } catch {
                    let retryable = Self.isRetryableBlobInstallError(error)
                    try? database.upsertSyncBlobState(
                        SyncBlobStateRecord(
                            digest: blobPayload.digest,
                            snapshotID: nil,
                            state: .failed,
                            byteCount: blobPayload.uncompressedByteCount,
                            updatedAt: .now,
                            lastError: error.localizedDescription,
                            isRetryable: retryable
                        )
                    )
                    result.errors.append(error.localizedDescription)
                }
            } else {
                metadataUpserts.append(envelope)
            }
        }

        // Load previously deferred records so they retry alongside newly arrived parents.
        let deferred = try database.fetchDeferredSyncEnvelopes()
        var combinedByKey: [SyncRecordKey: SyncEnvelope] = [:]
        for env in deferred {
            combinedByKey[env.key] = env
        }
        for env in metadataUpserts {
            if let existing = combinedByKey[env.key] {
                if SyncEnvelope.isNewer(
                    candidateDate: env.updatedAt,
                    candidateDeviceID: env.modifiedByDeviceID,
                    than: existing.updatedAt,
                    existingDeviceID: existing.modifiedByDeviceID
                ) {
                    combinedByKey[env.key] = env
                }
            } else {
                combinedByKey[env.key] = env
            }
        }

        let orderedUpserts = combinedByKey.values.sorted { lhs, rhs in
            if lhs.key.type.applyOrder != rhs.key.type.applyOrder {
                return lhs.key.type.applyOrder < rhs.key.type.applyOrder
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt < rhs.updatedAt
            }
            return lhs.key.recordID < rhs.key.recordID
        }

        let orderedDeletes = batch.deletes.sorted { lhs, rhs in
            lhs.key.type.applyOrder > rhs.key.type.applyOrder
        }

        // Pre-verify any local managed snapshot blobs outside the SQLite write lock so
        // SHA-256 hashing of large containers never stalls DB writers/readers.
        var preverifiedDigests = Set(installedBlobEnvelopes.map(\.1.digest))
        var candidateBlobDigests = Set<String>()
        var referencedSnapshotIDs = Set<String>()
        for envelope in orderedUpserts where !envelope.isDeleted {
            switch envelope.payload {
            case .snapshot(let snapshot)? where SnapshotBlobArchiver.isValidHexDigest(snapshot.digest):
                candidateBlobDigests.insert(snapshot.digest)
            case .source(let source)? where source.managedState != .removed:
                if let snapshotID = source.latestSnapshotID {
                    referencedSnapshotIDs.insert(snapshotID)
                }
            default:
                break
            }
        }
        if !referencedSnapshotIDs.isEmpty {
            let snapshotIDsToLookup = referencedSnapshotIDs
            let existingDigests: [String] = try database.pool.read { db in
                var digests: [String] = []
                for snapshotID in snapshotIDsToLookup {
                    if let digest = try String.fetchOne(
                        db,
                        sql: "SELECT digest FROM snapshots WHERE id = ?",
                        arguments: [snapshotID]
                    ) {
                        digests.append(digest)
                    }
                }
                return digests
            }
            candidateBlobDigests.formUnion(existingDigests)
        }
        for digest in candidateBlobDigests where !preverifiedDigests.contains(digest) {
            if SnapshotBlobArchiver.isValidHexDigest(digest),
               blobArchiver.hasVerifiedLocalBlob(digest: digest) {
                preverifiedDigests.insert(digest)
            }
        }
        let verifiedLocalBlobDigests = preverifiedDigests

        try database.pool.write { db in
            let localDeviceID = try LibraryDatabase.syncDeviceID(in: db)
            var resolvedDeferredKeys: [SyncRecordKey] = []
            var tagIDRemap: [String: String] = [:]

            // 1b. Commit installed blob states and promote waiting snapshots/sources to ready.
            for (envelope, blobPayload, relativePath) in installedBlobEnvelopes {
                let hash = try envelope.contentHash()
                try LibraryDatabase.upsertSyncBlobState(
                    SyncBlobStateRecord(
                        digest: blobPayload.digest,
                        snapshotID: nil,
                        state: .available,
                        byteCount: blobPayload.uncompressedByteCount,
                        updatedAt: .now,
                        lastError: nil
                    ),
                    in: db
                )
                try LibraryDatabase.saveSyncRecordVersion(
                    SyncRecordVersion(
                        key: envelope.key,
                        updatedAt: envelope.updatedAt,
                        deviceID: envelope.modifiedByDeviceID,
                        contentHash: hash,
                        systemFields: envelope.systemFields
                    ),
                    in: db
                )
                let matchingSnapshots = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT sn.id, sn.source_id
                        FROM snapshots sn
                        JOIN sources s ON s.id = sn.source_id
                        WHERE sn.digest = ? AND s.managed_state != 'removed'
                        """,
                    arguments: [blobPayload.digest]
                )
                for row in matchingSnapshots {
                    let snapshotID: String = row["id"]
                    let sourceID: String = row["source_id"]
                    try db.execute(
                        sql: "UPDATE snapshots SET managed_relative_path = ? WHERE id = ?",
                        arguments: [relativePath, snapshotID]
                    )
                    try db.execute(
                        sql: """
                            UPDATE sources
                            SET managed_state = 'ready'
                            WHERE id = ? AND latest_snapshot_id = ? AND managed_state = 'processing'
                            """,
                        arguments: [sourceID, snapshotID]
                    )
                    result.newlyMaterializedSnapshotIDs.append(snapshotID)
                    let spaces = try String.fetchAll(
                        db,
                        sql: "SELECT space_id FROM space_sources WHERE source_id = ?",
                        arguments: [sourceID]
                    )
                    result.affectedSpaceIDs.formUnion(spaces)
                }
                result.appliedCount += 1
            }

            let batchDeletedTagIDs = Set(
                orderedDeletes.compactMap { $0.key.type == .annotationTag ? $0.key.recordID : nil }
                + orderedUpserts.compactMap {
                    ($0.isDeleted && $0.key.type == .annotationTag) ? $0.key.recordID : nil
                }
            )
            var batchUpsertedCanonicalTagLinks = Set<String>()

            // 2. Apply metadata upserts in topological dependency order.
            for envelope in orderedUpserts {
                if envelope.isDeleted {
                    let tombstone = SyncTombstone(
                        key: envelope.key,
                        deletedAt: envelope.updatedAt,
                        deviceID: envelope.modifiedByDeviceID
                    )
                    try applyDelete(
                        tombstone,
                        remoteSystemFields: envelope.systemFields,
                        localDeviceID: localDeviceID,
                        upsertedCanonicalTagLinks: batchUpsertedCanonicalTagLinks,
                        batchDeletedTagIDs: batchDeletedTagIDs,
                        in: db,
                        result: &result
                    )
                    resolvedDeferredKeys.append(envelope.key)
                    continue
                }

                guard let payload = envelope.payload,
                      payload.recordType == envelope.key.type else {
                    result.errors.append(
                        SyncError.invalidRecord("记录类型与载荷不匹配：\(envelope.key.cloudRecordName)").localizedDescription
                    )
                    resolvedDeferredKeys.append(envelope.key)
                    continue
                }

                // Tombstone precedence: never resurrect a record whose delete is newer.
                if let tombstone = try LibraryDatabase.syncTombstone(for: envelope.key, in: db),
                   SyncEnvelope.isNewer(
                    candidateDate: tombstone.deletedAt,
                    candidateDeviceID: tombstone.deviceID,
                    than: envelope.updatedAt,
                    existingDeviceID: envelope.modifiedByDeviceID
                   ) {
                    if let systemFields = envelope.systemFields {
                        let existing = try LibraryDatabase.syncRecordVersion(for: envelope.key, in: db)
                        try LibraryDatabase.saveSyncRecordVersion(
                            SyncRecordVersion(
                                key: envelope.key,
                                updatedAt: tombstone.deletedAt,
                                deviceID: tombstone.deviceID,
                                contentHash: existing?.contentHash ?? "",
                                systemFields: systemFields
                            ),
                            in: db
                        )
                    }
                    result.skippedCount += 1
                    resolvedDeferredKeys.append(envelope.key)
                    continue
                }

                let outcome = try applyUpsert(
                    envelope: envelope,
                    payload: payload,
                    localDeviceID: localDeviceID,
                    verifiedLocalBlobDigests: verifiedLocalBlobDigests,
                    tagIDRemap: &tagIDRemap,
                    upsertedCanonicalTagLinks: &batchUpsertedCanonicalTagLinks,
                    in: db,
                    result: &result
                )

                switch outcome {
                case .applied:
                    result.appliedCount += 1
                    resolvedDeferredKeys.append(envelope.key)
                case .skipped:
                    result.skippedCount += 1
                    resolvedDeferredKeys.append(envelope.key)
                case .deferred:
                    let data = try LibraryDatabase.syncJSONEncoder.encode(envelope)
                    try LibraryDatabase.saveDeferredSyncEnvelopeData(data, key: envelope.key, in: db)
                    result.deferredCount += 1
                }
            }

            for key in resolvedDeferredKeys {
                try db.execute(
                    sql: "DELETE FROM sync_deferred_records WHERE record_type = ? AND record_id = ?",
                    arguments: [key.type.rawValue, key.recordID]
                )
            }

            // 3. Apply explicit record deletions in reverse dependency order.
            for tombstone in orderedDeletes {
                try applyDelete(
                    tombstone,
                    remoteSystemFields: nil,
                    localDeviceID: localDeviceID,
                    upsertedCanonicalTagLinks: batchUpsertedCanonicalTagLinks,
                    batchDeletedTagIDs: batchDeletedTagIDs,
                    in: db,
                    result: &result
                )
            }
        }

        // Deduplicate newly materialized snapshot IDs while preserving order.
        var seen = Set<String>()
        result.newlyMaterializedSnapshotIDs = result.newlyMaterializedSnapshotIDs.filter {
            seen.insert($0).inserted
        }
        return result
    }

    /// Deterministic field-level merge of two `ReadingProgress` values for the same Space.
    static func mergeReadingProgress(
        local: ReadingProgress,
        remote: ReadingProgress,
        localDeviceID: String,
        remoteDeviceID: String,
        validSnapshotBySourceID: [String: String]
    ) -> ReadingProgress {
        let remoteIsNewer = SyncEnvelope.isNewer(
            candidateDate: remote.lastActiveAt,
            candidateDeviceID: remoteDeviceID,
            than: local.lastActiveAt,
            existingDeviceID: localDeviceID
        )

        func isValidCurrentPosition(_ position: SourcePosition, for sourceID: String) -> Bool {
            position.sourceID == sourceID
                && position.locator.sourceID == sourceID
                && position.locator.schemaVersion == Locator.currentSchemaVersion
                && validSnapshotBySourceID[sourceID] == position.locator.snapshotID
        }

        // Validate candidates against each source's active snapshot BEFORE comparing timestamps
        // so an offline stale-snapshot position cannot overwrite a valid current-snapshot position.
        var mergedPositions: [String: SourcePosition] = [:]
        let allSourceIDs = Set(local.sourcePositions.keys).union(remote.sourcePositions.keys)
        for sourceID in allSourceIDs {
            let localPos = local.sourcePositions[sourceID].flatMap {
                isValidCurrentPosition($0, for: sourceID) ? $0 : nil
            }
            let remotePos = remote.sourcePositions[sourceID].flatMap {
                isValidCurrentPosition($0, for: sourceID) ? $0 : nil
            }
            switch (localPos, remotePos) {
            case (let l?, let r?):
                mergedPositions[sourceID] = SyncEnvelope.isNewer(
                    candidateDate: r.updatedAt,
                    candidateDeviceID: remoteDeviceID,
                    than: l.updatedAt,
                    existingDeviceID: localDeviceID
                ) ? r : l
            case (let l?, nil):
                mergedPositions[sourceID] = l
            case (nil, let r?):
                mergedPositions[sourceID] = r
            case (nil, nil):
                break
            }
        }

        var mergedUnits: [String: UnitProgress] = [:]
        let allUnitIDs = Set(local.units.keys).union(remote.units.keys)
        for unitID in allUnitIDs {
            switch (local.units[unitID], remote.units[unitID]) {
            case (let l?, let r?):
                mergedUnits[unitID] = SyncEnvelope.isNewer(
                    candidateDate: r.updatedAt,
                    candidateDeviceID: remoteDeviceID,
                    than: l.updatedAt,
                    existingDeviceID: localDeviceID
                ) ? r : l
            case (let l?, nil):
                mergedUnits[unitID] = l
            case (nil, let r?):
                mergedUnits[unitID] = r
            case (nil, nil):
                break
            }
        }

        var mergedRoles: [String: SpaceSourceRole] = [:]
        let allRoleSourceIDs = Set(local.sourceRoles.keys).union(remote.sourceRoles.keys)
        for sourceID in allRoleSourceIDs {
            let localRole = local.sourceRoles[sourceID] ?? .primary
            let remoteRole = remote.sourceRoles[sourceID] ?? .primary
            let winner: SpaceSourceRole
            if localRole == remoteRole {
                winner = localRole
            } else {
                winner = remoteIsNewer ? remoteRole : localRole
            }
            if winner != .primary {
                mergedRoles[sourceID] = winner
            }
        }

        // Reading graphs and frozen plans are strictly device-local and require explicit
        // user adoption. Never let remote sync adopt an unresolvable graphVersion or clear
        // this device's locally adopted graph route.
        return ReadingProgress(
            schemaVersion: ReadingProgress.currentSchemaVersion,
            graphVersion: local.graphVersion,
            activeGoal: remoteIsNewer ? remote.activeGoal : local.activeGoal,
            currentUnitID: local.currentUnitID,
            currentPlanStepID: local.currentPlanStepID,
            units: mergedUnits,
            sourcePositions: mergedPositions,
            sourceRoles: mergedRoles,
            lastActiveAt: max(local.lastActiveAt, remote.lastActiveAt)
        )
    }

    // MARK: - Record Apply Handlers

    private enum UpsertOutcome {
        case applied
        case skipped
        case deferred
    }

    private func applyUpsert(
        envelope: SyncEnvelope,
        payload: SyncPayload,
        localDeviceID: String,
        verifiedLocalBlobDigests: Set<String>,
        tagIDRemap: inout [String: String],
        upsertedCanonicalTagLinks: inout Set<String>,
        in db: Database,
        result: inout SyncApplyResult
    ) throws -> UpsertOutcome {
        let incomingHash = try envelope.contentHash()
        let existingVersion = try LibraryDatabase.syncRecordVersion(for: envelope.key, in: db)

        if let existingVersion,
           existingVersion.contentHash == incomingHash,
           payload.recordType != .readingProgress,
           payload.recordType != .annotationTag,
           payload.recordType != .annotationTagLink {
            if let systemFields = envelope.systemFields {
                try LibraryDatabase.saveSyncRecordVersion(
                    SyncRecordVersion(
                        key: existingVersion.key,
                        updatedAt: existingVersion.updatedAt,
                        deviceID: existingVersion.deviceID,
                        contentHash: existingVersion.contentHash,
                        systemFields: systemFields
                    ),
                    in: db
                )
            }
            return .skipped
        }

        switch payload {
        case .readingSpace(let space):
            guard space.id == envelope.key.recordID,
                  !space.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                result.errors.append(SyncError.invalidRecord("无效 ReadingSpace：\(envelope.key.recordID)").localizedDescription)
                return .skipped
            }
            if let existingRow = try Row.fetchOne(
                db,
                sql: "SELECT * FROM reading_spaces WHERE id = ?",
                arguments: [space.id]
            ) {
                let localSpace = LibraryDatabase.decodeSpaceForSync(existingRow)
                let localDevice = existingVersion?.deviceID ?? localDeviceID
                if SyncEnvelope.isNewer(
                    candidateDate: localSpace.updatedAt,
                    candidateDeviceID: localDevice,
                    than: envelope.updatedAt,
                    existingDeviceID: envelope.modifiedByDeviceID
                ) {
                    try preserveLocalWinner(
                        key: envelope.key,
                        localUpdatedAt: localSpace.updatedAt,
                        localDeviceID: localDevice,
                        remoteSystemFields: envelope.systemFields,
                        in: db,
                        result: &result
                    )
                    return .skipped
                }
                let mergedLastOpened = [localSpace.lastOpenedAt, space.lastOpenedAt].compactMap { $0 }.max()
                try db.execute(
                    sql: """
                        UPDATE reading_spaces
                        SET title = ?, is_favorite = ?, updated_at = ?, last_opened_at = ?, organization_state = ?
                        WHERE id = ?
                        """,
                    arguments: [
                        space.title,
                        space.isFavorite,
                        space.updatedAt,
                        mergedLastOpened,
                        space.organizationState.rawValue,
                        space.id,
                    ]
                )
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO reading_spaces
                            (id, title, is_favorite, created_at, updated_at, last_opened_at, organization_state)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        space.id,
                        space.title,
                        space.isFavorite,
                        space.createdAt,
                        space.updatedAt,
                        space.lastOpenedAt,
                        space.organizationState.rawValue,
                    ]
                )
            }
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            result.affectedSpaceIDs.insert(space.id)
            return .applied

        case .source(let source):
            guard source.id == envelope.key.recordID,
                  !source.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                result.errors.append(SyncError.invalidRecord("无效 Source：\(envelope.key.recordID)").localizedDescription)
                return .skipped
            }
            if source.managedState == .removed {
                try applyDelete(
                    SyncTombstone(key: envelope.key, deletedAt: envelope.updatedAt, deviceID: envelope.modifiedByDeviceID),
                    remoteSystemFields: envelope.systemFields,
                    localDeviceID: localDeviceID,
                    in: db,
                    result: &result
                )
                return .applied
            }
            let effectiveManagedState: SourceManagedState
            if let snapshotID = source.latestSnapshotID,
               let digest = try String.fetchOne(
                db,
                sql: "SELECT digest FROM snapshots WHERE id = ?",
                arguments: [snapshotID]
               ),
               verifiedLocalBlobDigests.contains(digest) {
                effectiveManagedState = source.managedState
            } else {
                effectiveManagedState = .processing
            }

            if let existingRow = try Row.fetchOne(
                db,
                sql: "SELECT * FROM sources WHERE id = ?",
                arguments: [source.id]
            ) {
                let localSource = try LibraryDatabase.decodeSourceForSync(existingRow)
                let localDevice = existingVersion?.deviceID ?? localDeviceID
                if localSource.managedState != .removed,
                   SyncEnvelope.isNewer(
                    candidateDate: localSource.updatedAt,
                    candidateDeviceID: localDevice,
                    than: envelope.updatedAt,
                    existingDeviceID: envelope.modifiedByDeviceID
                   ) {
                    try preserveLocalWinner(
                        key: envelope.key,
                        localUpdatedAt: localSource.updatedAt,
                        localDeviceID: localDevice,
                        remoteSystemFields: envelope.systemFields,
                        in: db,
                        result: &result
                    )
                    return .skipped
                }
                let finalState: SourceManagedState = (localSource.managedState == .ready
                    && localSource.latestSnapshotID == source.latestSnapshotID)
                    ? .ready
                    : effectiveManagedState
                try db.execute(
                    sql: """
                        UPDATE sources
                        SET display_name = ?, origin_kind = ?, origin_url = ?, managed_state = ?,
                            latest_snapshot_id = ?, failure_reason = ?, is_favorite = ?, updated_at = ?
                        WHERE id = ?
                        """,
                    arguments: [
                        source.displayName,
                        source.originKind.rawValue,
                        source.originURL?.absoluteString,
                        finalState.rawValue,
                        source.latestSnapshotID,
                        source.failureReason,
                        source.isFavorite,
                        source.updatedAt,
                        source.id,
                    ]
                )
                if localSource.latestSnapshotID != source.latestSnapshotID {
                    try pruneStalePositionsForSource(
                        sourceID: source.id,
                        activeSnapshotID: source.latestSnapshotID,
                        in: db,
                        result: &result
                    )
                }
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO sources
                            (id, display_name, origin_kind, origin_url, managed_state,
                             latest_snapshot_id, failure_reason, is_favorite, created_at, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        source.id,
                        source.displayName,
                        source.originKind.rawValue,
                        source.originURL?.absoluteString,
                        effectiveManagedState.rawValue,
                        source.latestSnapshotID,
                        source.failureReason,
                        source.isFavorite,
                        source.createdAt,
                        source.updatedAt,
                    ]
                )
            }
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            let spaces = try String.fetchAll(
                db,
                sql: "SELECT space_id FROM space_sources WHERE source_id = ?",
                arguments: [source.id]
            )
            result.affectedSpaceIDs.formUnion(spaces)
            return .applied

        case .snapshot(let snapshot):
            guard snapshot.id == envelope.key.recordID,
                  !snapshot.sourceID.isEmpty,
                  SnapshotBlobArchiver.isValidHexDigest(snapshot.digest) else {
                result.errors.append(SyncError.invalidRecord("无效 Snapshot：\(envelope.key.recordID)").localizedDescription)
                return .skipped
            }
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM sources WHERE id = ? AND managed_state != 'removed')",
                arguments: [snapshot.sourceID]
            ) == true else {
                return .deferred
            }

            let canonicalPath = try SnapshotBlobArchiver.canonicalManagedRelativePath(forDigest: snapshot.digest)
            let hasLocalBlob = verifiedLocalBlobDigests.contains(snapshot.digest)

            try db.execute(
                sql: """
                    INSERT INTO snapshots
                        (id, source_id, revision_kind, revision, digest, origin_url,
                         managed_relative_path, byte_count, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        managed_relative_path = COALESCE(excluded.managed_relative_path, snapshots.managed_relative_path)
                    """,
                arguments: [
                    snapshot.id,
                    snapshot.sourceID,
                    snapshot.revisionKind.rawValue,
                    snapshot.revision,
                    snapshot.digest,
                    snapshot.origin?.absoluteString,
                    hasLocalBlob ? canonicalPath : nil,
                    snapshot.byteCount,
                    snapshot.observedAt,
                ]
            )

            if hasLocalBlob {
                try LibraryDatabase.upsertSyncBlobState(
                    SyncBlobStateRecord(
                        digest: snapshot.digest,
                        snapshotID: snapshot.id,
                        state: .available,
                        byteCount: snapshot.byteCount,
                        updatedAt: .now,
                        lastError: nil
                    ),
                    in: db
                )
                try db.execute(
                    sql: """
                        UPDATE sources
                        SET managed_state = 'ready'
                        WHERE id = ? AND latest_snapshot_id = ? AND managed_state = 'processing'
                        """,
                    arguments: [snapshot.sourceID, snapshot.id]
                )
                result.newlyMaterializedSnapshotIDs.append(snapshot.id)
            } else {
                let existingState = try String.fetchOne(
                    db,
                    sql: "SELECT state FROM sync_blob_states WHERE digest = ?",
                    arguments: [snapshot.digest]
                )
                if existingState == nil {
                    try LibraryDatabase.upsertSyncBlobState(
                        SyncBlobStateRecord(
                            digest: snapshot.digest,
                            snapshotID: snapshot.id,
                            state: .missingLocal,
                            byteCount: snapshot.byteCount,
                            updatedAt: .now,
                            lastError: nil
                        ),
                        in: db
                    )
                }
            }
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            return .applied

        case .snapshotBlob:
            // Already handled in step 1 above.
            return .skipped

        case .spaceSource(let membership):
            let expectedID = SyncRecordKey.spaceSourceID(
                spaceID: membership.spaceID,
                sourceID: membership.sourceID
            )
            guard expectedID == envelope.key.recordID else {
                result.errors.append(SyncError.invalidRecord("SpaceSource ID 不一致").localizedDescription)
                return .skipped
            }
            let spaceExists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [membership.spaceID]
            ) == true
            let sourceExists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM sources WHERE id = ? AND managed_state != 'removed')",
                arguments: [membership.sourceID]
            ) == true
            guard spaceExists && sourceExists else {
                return .deferred
            }
            try db.execute(
                sql: """
                    INSERT INTO space_sources (space_id, source_id, position, added_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(space_id, source_id) DO UPDATE SET
                        position = excluded.position
                    """,
                arguments: [membership.spaceID, membership.sourceID, membership.position, membership.addedAt]
            )
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            result.affectedSpaceIDs.insert(membership.spaceID)
            return .applied

        case .readingProgress(let progressPayload):
            guard progressPayload.spaceID == envelope.key.recordID,
                  progressPayload.progress.schemaVersion == ReadingProgress.currentSchemaVersion else {
                result.errors.append(SyncError.invalidRecord("ReadingProgress schema 无效").localizedDescription)
                return .skipped
            }
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [progressPayload.spaceID]
            ) == true else {
                return .deferred
            }

            // Build active snapshot map for sources currently belonging to this Space.
            let activeRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT s.id, s.latest_snapshot_id
                    FROM space_sources ss
                    JOIN sources s ON s.id = ss.source_id
                    WHERE ss.space_id = ? AND s.managed_state != 'removed'
                    """,
                arguments: [progressPayload.spaceID]
            )
            var validSnapshotBySourceID: [String: String] = [:]
            for row in activeRows {
                let sourceID: String = row["id"]
                if let snapID: String = row["latest_snapshot_id"] {
                    validSnapshotBySourceID[sourceID] = snapID
                }
            }

            // If incoming progress references any non-tombstoned source or snapshot not yet
            // materialized in this space, defer the entire progress record instead of truncating it.
            var hasMissingParent = false
            for pos in progressPayload.progress.sourcePositions.values {
                if let activeSnapshotID = validSnapshotBySourceID[pos.sourceID] {
                    if pos.locator.snapshotID != activeSnapshotID {
                        let snapshotExists = try Bool.fetchOne(
                            db,
                            sql: "SELECT EXISTS(SELECT 1 FROM snapshots WHERE id = ? AND source_id = ?)",
                            arguments: [pos.locator.snapshotID, pos.sourceID]
                        ) ?? false
                        if !snapshotExists {
                            hasMissingParent = true
                            break
                        }
                    }
                } else {
                    let sourceDeleted = try LibraryDatabase.syncTombstone(
                        for: SyncRecordKey(type: .source, recordID: pos.sourceID),
                        in: db
                    ) != nil
                    let membershipDeleted = try LibraryDatabase.syncTombstone(
                        for: SyncRecordKey(
                            type: .spaceSource,
                            recordID: SyncRecordKey.spaceSourceID(
                                spaceID: progressPayload.spaceID,
                                sourceID: pos.sourceID
                            )
                        ),
                        in: db
                    ) != nil
                    if !sourceDeleted && !membershipDeleted {
                        hasMissingParent = true
                        break
                    }
                }
            }
            if hasMissingParent {
                return .deferred
            }

            let localProgress: ReadingProgress?
            if let existingRow = try Row.fetchOne(
                db,
                sql: "SELECT payload_json FROM reading_progress WHERE space_id = ?",
                arguments: [progressPayload.spaceID]
            ) {
                let data: Data = existingRow["payload_json"]
                do {
                    localProgress = try LibraryDatabase.syncJSONDecoder.decode(ReadingProgress.self, from: data)
                } catch {
                    Self.logger.error(
                        "Failed to decode local ReadingProgress for space \(progressPayload.spaceID, privacy: .public); preserving local row without overwriting: \(error.localizedDescription, privacy: .public)"
                    )
                    result.errors.append(
                        LibraryDatabaseError.corruptValue(
                            table: "reading_progress",
                            column: "payload_json",
                            value: progressPayload.spaceID
                        ).localizedDescription
                    )
                    return .skipped
                }
            } else {
                localProgress = nil
            }

            let merged: ReadingProgress
            if let localProgress {
                merged = Self.mergeReadingProgress(
                    local: localProgress,
                    remote: progressPayload.progress,
                    localDeviceID: existingVersion?.deviceID ?? localDeviceID,
                    remoteDeviceID: envelope.modifiedByDeviceID,
                    validSnapshotBySourceID: validSnapshotBySourceID
                )
            } else {
                var filteredPositions: [String: SourcePosition] = [:]
                for (sourceID, pos) in progressPayload.progress.sourcePositions {
                    if pos.sourceID == sourceID,
                       pos.locator.sourceID == sourceID,
                       pos.locator.schemaVersion == Locator.currentSchemaVersion,
                       validSnapshotBySourceID[sourceID] == pos.locator.snapshotID {
                        filteredPositions[sourceID] = pos
                    }
                }
                let canonicalRoles = progressPayload.progress.sourceRoles.filter { $0.value != .primary }
                merged = ReadingProgress(
                    schemaVersion: ReadingProgress.currentSchemaVersion,
                    graphVersion: nil,
                    activeGoal: progressPayload.progress.activeGoal,
                    currentUnitID: nil,
                    currentPlanStepID: nil,
                    units: progressPayload.progress.units,
                    sourcePositions: filteredPositions,
                    sourceRoles: canonicalRoles,
                    lastActiveAt: progressPayload.progress.lastActiveAt
                )
            }
            let mergedData = try LibraryDatabase.syncJSONEncoder.encode(merged)
            try db.execute(
                sql: """
                    INSERT INTO reading_progress (space_id, schema_version, payload_json, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(space_id) DO UPDATE SET
                        schema_version = excluded.schema_version,
                        payload_json = excluded.payload_json,
                        updated_at = excluded.updated_at
                    """,
                arguments: [progressPayload.spaceID, merged.schemaVersion, mergedData, merged.lastActiveAt]
            )

            // Compare only the cross-device synced projections so device-local graphVersion
            // differences never cause ping-pong re-uploads.
            let incomingSyncedHash = try SyncEnvelope(
                key: envelope.key,
                updatedAt: progressPayload.progress.lastActiveAt,
                modifiedByDeviceID: envelope.modifiedByDeviceID,
                payload: .readingProgress(
                    SyncReadingProgressPayload(
                        spaceID: progressPayload.spaceID,
                        progress: progressPayload.progress.cloudSyncedProjection()
                    )
                ),
                systemFields: envelope.systemFields
            ).contentHash()
            let mergedSyncedHash = try SyncEnvelope(
                key: envelope.key,
                updatedAt: merged.lastActiveAt,
                modifiedByDeviceID: localDeviceID,
                payload: .readingProgress(
                    SyncReadingProgressPayload(
                        spaceID: progressPayload.spaceID,
                        progress: merged.cloudSyncedProjection()
                    )
                ),
                systemFields: envelope.systemFields
            ).contentHash()
            try LibraryDatabase.saveSyncRecordVersion(
                SyncRecordVersion(
                    key: envelope.key,
                    updatedAt: merged.lastActiveAt,
                    deviceID: mergedSyncedHash == incomingSyncedHash ? envelope.modifiedByDeviceID : localDeviceID,
                    contentHash: mergedSyncedHash,
                    systemFields: envelope.systemFields
                ),
                in: db
            )
            if mergedSyncedHash != incomingSyncedHash {
                result.conflictsResolved += 1
                if try LibraryDatabase.isCloudSyncEnabled(in: db) {
                    try LibraryDatabase.enqueuePendingSyncChange(
                        in: db,
                        key: envelope.key,
                        kind: .upsert,
                        at: merged.lastActiveAt
                    )
                }
            } else {
                try db.execute(
                    sql: "DELETE FROM sync_pending_changes WHERE record_type = ? AND record_id = ?",
                    arguments: [envelope.key.type.rawValue, envelope.key.recordID]
                )
            }
            result.affectedSpaceIDs.insert(progressPayload.spaceID)
            return .applied

        case .readingHistory(let entry):
            guard entry.id == envelope.key.recordID else {
                result.errors.append(SyncError.invalidRecord("ReadingHistory ID 不一致").localizedDescription)
                return .skipped
            }
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [entry.spaceID]
            ) == true else {
                return .deferred
            }
            if let locator = entry.locator {
                guard locator.schemaVersion == Locator.currentSchemaVersion,
                      locator.sourceID == entry.sourceID,
                      locator.snapshotID == entry.snapshotID else {
                    result.errors.append(SyncError.invalidRecord("ReadingHistory Locator 不一致").localizedDescription)
                    return .skipped
                }
            }
            if let sourceID = entry.sourceID {
                guard try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM sources WHERE id = ?)",
                    arguments: [sourceID]
                ) == true else {
                    return .deferred
                }
            }
            if let snapshotID = entry.snapshotID {
                guard try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM snapshots WHERE id = ?)",
                    arguments: [snapshotID]
                ) == true else {
                    return .deferred
                }
            }
            let locatorData = try entry.locator.map { try LibraryDatabase.syncJSONEncoder.encode($0) }
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO reading_history
                        (id, space_id, source_id, snapshot_id, locator_json, opened_at, duration_seconds)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    entry.id,
                    entry.spaceID,
                    entry.sourceID,
                    entry.snapshotID,
                    locatorData,
                    entry.openedAt,
                    max(0, entry.durationSeconds),
                ]
            )
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            result.affectedSpaceIDs.insert(entry.spaceID)
            return .applied

        case .annotationTag(let tag):
            guard tag.id == envelope.key.recordID,
                  !tag.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !tag.normalizedName.isEmpty else {
                result.errors.append(SyncError.invalidRecord("AnnotationTag 无效").localizedDescription)
                return .skipped
            }
            // Handle offline duplicate normalized_name collision AND competing renames on the same ID.
            let existingByID = try Row.fetchOne(
                db,
                sql: "SELECT id, name, normalized_name, created_at, updated_at FROM annotation_tags WHERE id = ?",
                arguments: [tag.id]
            )
            if let existingByID {
                let localCreatedAt: Date = existingByID["created_at"]
                let localUpdatedAt: Date = existingByID["updated_at"] ?? localCreatedAt
                let localDevice = existingVersion?.deviceID ?? localDeviceID
                if SyncEnvelope.isNewer(
                    candidateDate: localUpdatedAt,
                    candidateDeviceID: localDevice,
                    than: max(envelope.updatedAt, tag.updatedAt),
                    existingDeviceID: envelope.modifiedByDeviceID
                ) {
                    try preserveLocalWinner(
                        key: envelope.key,
                        localUpdatedAt: localUpdatedAt,
                        localDeviceID: localDevice,
                        remoteSystemFields: envelope.systemFields,
                        in: db,
                        result: &result
                    )
                    return .skipped
                }
            }

            if let existingRow = try Row.fetchOne(
                db,
                sql: "SELECT id, name, created_at, updated_at FROM annotation_tags WHERE normalized_name = ?",
                arguments: [tag.normalizedName]
            ) {
                let localID: String = existingRow["id"]
                if localID != tag.id {
                    let localCreatedAt: Date = existingRow["created_at"]
                    let remoteWinsCanonical = tag.createdAt < localCreatedAt
                        || (tag.createdAt == localCreatedAt && tag.id < localID)
                    if remoteWinsCanonical {
                        // Promote remote ID as canonical and redirect existing links + pending
                        // link uploads + transitive aliases BEFORE deleting `localID` so
                        // ON DELETE CASCADE never drops them.
                        try db.execute(
                            sql: "UPDATE annotation_tags SET normalized_name = ? WHERE id = ?",
                            arguments: ["__sync_tmp_\(localID)", localID]
                        )
                        try db.execute(
                            sql: """
                                INSERT INTO annotation_tags (id, name, normalized_name, created_at, updated_at)
                                VALUES (?, ?, ?, ?, ?)
                                ON CONFLICT(id) DO UPDATE SET
                                    name = excluded.name,
                                    normalized_name = excluded.normalized_name,
                                    updated_at = excluded.updated_at
                                """,
                            arguments: [tag.id, tag.name, tag.normalizedName, tag.createdAt, tag.updatedAt]
                        )
                        try db.execute(
                            sql: "DELETE FROM sync_tag_aliases WHERE alias_tag_id = ?",
                            arguments: [tag.id]
                        )
                        try migrateTagLinksAndPendingUploads(
                            from: localID,
                            to: tag.id,
                            in: db,
                            at: max(envelope.updatedAt, tag.updatedAt)
                        )
                        try LibraryDatabase.saveSyncTagAlias(
                            aliasTagID: localID,
                            canonicalTagID: tag.id,
                            in: db
                        )
                        try db.execute(sql: "DELETE FROM annotation_tags WHERE id = ?", arguments: [localID])
                        tagIDRemap[localID] = tag.id
                        result.conflictsResolved += 1
                    } else {
                        // Local tag remains canonical; if `tag.id` also existed locally under an
                        // older name, migrate its links and pending uploads before aliasing.
                        if existingByID != nil {
                            try migrateTagLinksAndPendingUploads(
                                from: tag.id,
                                to: localID,
                                in: db,
                                at: max(envelope.updatedAt, tag.updatedAt)
                            )
                        }
                        // Persist alias BEFORE deleting any superseded local row so ON DELETE CASCADE
                        // never drops transitive aliases.
                        try LibraryDatabase.saveSyncTagAlias(
                            aliasTagID: tag.id,
                            canonicalTagID: localID,
                            in: db
                        )
                        if existingByID != nil {
                            try db.execute(sql: "DELETE FROM annotation_tags WHERE id = ?", arguments: [tag.id])
                        }
                        tagIDRemap[tag.id] = localID
                        result.conflictsResolved += 1
                    }
                    try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
                    return .applied
                }
                try db.execute(
                    sql: "UPDATE annotation_tags SET name = ?, normalized_name = ?, updated_at = ? WHERE id = ?",
                    arguments: [tag.name, tag.normalizedName, tag.updatedAt, tag.id]
                )
                try db.execute(
                    sql: "DELETE FROM sync_tag_aliases WHERE alias_tag_id = ?",
                    arguments: [tag.id]
                )
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO annotation_tags (id, name, normalized_name, created_at, updated_at)
                        VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET
                            name = excluded.name,
                            normalized_name = excluded.normalized_name,
                            updated_at = excluded.updated_at
                        """,
                    arguments: [tag.id, tag.name, tag.normalizedName, tag.createdAt, tag.updatedAt]
                )
                // Reconcile any persisted alias pointing away from a tag ID that has now
                // been materialized under a distinct normalized_name so future links stay bound.
                try db.execute(
                    sql: "DELETE FROM sync_tag_aliases WHERE alias_tag_id = ?",
                    arguments: [tag.id]
                )
            }
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            return .applied

        case .annotation(let annotation):
            guard annotation.id == envelope.key.recordID,
                  annotation.locator.schemaVersion == Locator.currentSchemaVersion,
                  annotation.locator.sourceID == annotation.sourceID,
                  annotation.locator.snapshotID == annotation.snapshotID else {
                result.errors.append(SyncError.invalidRecord("Annotation Locator 校验失败：\(envelope.key.recordID)").localizedDescription)
                return .skipped
            }
            let parentsExist = try Bool.fetchOne(
                db,
                sql: """
                    SELECT
                        EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)
                        AND EXISTS(SELECT 1 FROM sources WHERE id = ? AND managed_state != 'removed')
                        AND EXISTS(SELECT 1 FROM snapshots WHERE id = ? AND source_id = ?)
                    """,
                arguments: [annotation.spaceID, annotation.sourceID, annotation.snapshotID, annotation.sourceID]
            ) == true
            guard parentsExist else {
                return .deferred
            }

            if let existingRow = try Row.fetchOne(
                db,
                sql: "SELECT * FROM annotations WHERE id = ?",
                arguments: [annotation.id]
            ) {
                let localAnnotation = try LibraryDatabase.decodeAnnotationForSync(existingRow)
                // Source and Snapshot identity of an annotation are immutable.
                guard localAnnotation.sourceID == annotation.sourceID,
                      localAnnotation.snapshotID == annotation.snapshotID else {
                    result.errors.append(SyncError.invalidRecord("远端标注企图改写不可变来源身份").localizedDescription)
                    return .skipped
                }
                let localDevice = existingVersion?.deviceID ?? localDeviceID
                if SyncEnvelope.isNewer(
                    candidateDate: localAnnotation.updatedAt,
                    candidateDeviceID: localDevice,
                    than: envelope.updatedAt,
                    existingDeviceID: envelope.modifiedByDeviceID
                ) {
                    try preserveLocalWinner(
                        key: envelope.key,
                        localUpdatedAt: localAnnotation.updatedAt,
                        localDeviceID: localDevice,
                        remoteSystemFields: envelope.systemFields,
                        in: db,
                        result: &result
                    )
                    return .skipped
                }
            }

            let locatorData = try LibraryDatabase.syncJSONEncoder.encode(annotation.locator)
            try db.execute(
                sql: """
                    INSERT INTO annotations
                        (id, space_id, source_id, snapshot_id, kind, locator_json,
                         anchor_state, selected_text, note, color, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        space_id = excluded.space_id,
                        kind = excluded.kind,
                        locator_json = excluded.locator_json,
                        anchor_state = excluded.anchor_state,
                        selected_text = excluded.selected_text,
                        note = excluded.note,
                        color = excluded.color,
                        updated_at = excluded.updated_at
                    """,
                arguments: [
                    annotation.id,
                    annotation.spaceID,
                    annotation.sourceID,
                    annotation.snapshotID,
                    annotation.kind.rawValue,
                    locatorData,
                    annotation.anchorState.rawValue,
                    annotation.selectedText,
                    annotation.note,
                    annotation.color,
                    annotation.createdAt,
                    annotation.updatedAt,
                ]
            )
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            result.affectedSpaceIDs.insert(annotation.spaceID)
            return .applied

        case .annotationTagLink(let link):
            let resolvedTagID = try LibraryDatabase.resolveCanonicalTagID(
                tagIDRemap[link.tagID] ?? link.tagID,
                in: db
            )
            let bothExist = try Bool.fetchOne(
                db,
                sql: """
                    SELECT
                        EXISTS(SELECT 1 FROM annotations WHERE id = ?)
                        AND EXISTS(SELECT 1 FROM annotation_tags WHERE id = ?)
                    """,
                arguments: [link.annotationID, resolvedTagID]
            ) == true
            guard bothExist else {
                return .deferred
            }
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO annotation_tag_links (annotation_id, tag_id)
                    VALUES (?, ?)
                    """,
                arguments: [link.annotationID, resolvedTagID]
            )
            upsertedCanonicalTagLinks.insert(
                SyncRecordKey.tagLinkID(annotationID: link.annotationID, tagID: resolvedTagID)
            )
            try finishSyncedVersion(envelope: envelope, contentHash: incomingHash, in: db)
            return .applied
        }
    }

    private static func isRetryableBlobInstallError(_ error: Error) -> Bool {
        if let syncError = error as? SyncError {
            switch syncError {
            case .blobDigestMismatch, .unsafeBlobPath, .invalidRecord, .blobArchiveLimitExceeded, .unsupportedSchema:
                return false
            case .missingEntitlement, .accountUnavailable, .missingManagedContent, .transportFailure:
                return true
            }
        }
        return true
    }

    private func applyDelete(
        _ tombstone: SyncTombstone,
        remoteSystemFields: Data? = nil,
        localDeviceID: String,
        upsertedCanonicalTagLinks: Set<String> = [],
        batchDeletedTagIDs: Set<String> = [],
        in db: Database,
        result: inout SyncApplyResult
    ) throws {
        let existingVersion = try LibraryDatabase.syncRecordVersion(for: tombstone.key, in: db)

        // Reconcile any newer pending local upsert (e.g., an offline edit or re-added
        // annotation-tag link that raced a retained remote soft-delete) before replaying
        // the tombstone, while refreshing `systemFields` so the retry overwrites CloudKit.
        if let pending = try LibraryDatabase.pendingSyncChange(for: tombstone.key, in: db),
           pending.changeKind == .upsert,
           let localUpdatedAt = try LibraryDatabase.localRecordUpdatedAt(for: tombstone.key, in: db),
           SyncEnvelope.isNewer(
            candidateDate: localUpdatedAt,
            candidateDeviceID: localDeviceID,
            than: tombstone.deletedAt,
            existingDeviceID: tombstone.deviceID
           ) {
            try preserveLocalWinner(
                key: tombstone.key,
                localUpdatedAt: localUpdatedAt,
                localDeviceID: localDeviceID,
                remoteSystemFields: remoteSystemFields,
                in: db,
                result: &result
            )
            result.skippedCount += 1
            return
        }

        if let localTombstone = try LibraryDatabase.syncTombstone(for: tombstone.key, in: db),
           SyncEnvelope.isNewer(
            candidateDate: localTombstone.deletedAt,
            candidateDeviceID: localTombstone.deviceID,
            than: tombstone.deletedAt,
            existingDeviceID: tombstone.deviceID
           ) {
            if let remoteSystemFields {
                try LibraryDatabase.saveSyncRecordVersion(
                    SyncRecordVersion(
                        key: tombstone.key,
                        updatedAt: localTombstone.deletedAt,
                        deviceID: localTombstone.deviceID,
                        contentHash: existingVersion?.contentHash ?? "",
                        systemFields: remoteSystemFields
                    ),
                    in: db
                )
            }
            result.skippedCount += 1
            return
        }

        if let version = existingVersion,
           SyncEnvelope.isNewer(
            candidateDate: version.updatedAt,
            candidateDeviceID: version.deviceID,
            than: tombstone.deletedAt,
            existingDeviceID: tombstone.deviceID
           ) {
            if let remoteSystemFields {
                try LibraryDatabase.saveSyncRecordVersion(
                    SyncRecordVersion(
                        key: version.key,
                        updatedAt: version.updatedAt,
                        deviceID: version.deviceID,
                        contentHash: version.contentHash,
                        systemFields: remoteSystemFields
                    ),
                    in: db
                )
            }
            result.skippedCount += 1
            return
        }

        try LibraryDatabase.saveSyncTombstone(tombstone, in: db)
        if let remoteSystemFields {
            // Preserve the CloudKit change tag of the retained soft-delete record so a
            // subsequent re-add (such as re-attaching a tag link) overwrites cleanly.
            // Use an empty `contentHash` so a live upsert can never be skipped as identical.
            try LibraryDatabase.saveSyncRecordVersion(
                SyncRecordVersion(
                    key: tombstone.key,
                    updatedAt: tombstone.deletedAt,
                    deviceID: tombstone.deviceID,
                    contentHash: "",
                    systemFields: remoteSystemFields
                ),
                in: db
            )
        }
        try db.execute(
            sql: "DELETE FROM sync_pending_changes WHERE record_type = ? AND record_id = ?",
            arguments: [tombstone.key.type.rawValue, tombstone.key.recordID]
        )

        switch tombstone.key.type {
        case .annotationTagLink:
            if let (annotationID, tagID) = SyncRecordKey.parseTagLinkID(tombstone.key.recordID) {
                try db.execute(
                    sql: "DELETE FROM annotation_tag_links WHERE annotation_id = ? AND tag_id = ?",
                    arguments: [annotationID, tagID]
                )
                let canonicalTagID = try LibraryDatabase.resolveCanonicalTagID(tagID, in: db)
                if canonicalTagID != tagID {
                    let canonicalLinkID = SyncRecordKey.tagLinkID(
                        annotationID: annotationID,
                        tagID: canonicalTagID
                    )
                    let canonicalLinkKey = SyncRecordKey(
                        type: .annotationTagLink,
                        recordID: canonicalLinkID
                    )
                    let upsertedInBatch = upsertedCanonicalTagLinks.contains(canonicalLinkID)
                    let hasTagTombstone = try LibraryDatabase.syncTombstone(
                        for: SyncRecordKey(type: .annotationTag, recordID: tagID),
                        in: db
                    ) != nil
                    let aliasTagWasDeleted = batchDeletedTagIDs.contains(tagID) || hasTagTombstone
                    let canonicalHasActiveOrNewerVersion: Bool
                    if let version = try LibraryDatabase.syncRecordVersion(for: canonicalLinkKey, in: db) {
                        canonicalHasActiveOrNewerVersion = SyncDateCoding.microseconds(from: version.updatedAt)
                            >= SyncDateCoding.microseconds(from: tombstone.deletedAt)
                    } else {
                        canonicalHasActiveOrNewerVersion = false
                    }
                    let canonicalHasPendingLocalUpsert = try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT EXISTS(
                                SELECT 1 FROM sync_pending_changes
                                WHERE record_type = ? AND record_id = ? AND change_kind = ?
                            )
                            """,
                        arguments: [
                            SyncRecordType.annotationTagLink.rawValue,
                            canonicalLinkID,
                            SyncChangeKind.upsert.rawValue,
                        ]
                    ) ?? true
                    if !upsertedInBatch
                        && !aliasTagWasDeleted
                        && !canonicalHasActiveOrNewerVersion
                        && !canonicalHasPendingLocalUpsert {
                        try db.execute(
                            sql: "DELETE FROM annotation_tag_links WHERE annotation_id = ? AND tag_id = ?",
                            arguments: [annotationID, canonicalTagID]
                        )
                    }
                }
            }
        case .annotation:
            if let spaceID = try String.fetchOne(
                db,
                sql: "SELECT space_id FROM annotations WHERE id = ?",
                arguments: [tombstone.key.recordID]
            ) {
                result.affectedSpaceIDs.insert(spaceID)
            }
            try db.execute(
                sql: "DELETE FROM annotations WHERE id = ?",
                arguments: [tombstone.key.recordID]
            )
        case .annotationTag:
            try db.execute(
                sql: "DELETE FROM annotation_tags WHERE id = ?",
                arguments: [tombstone.key.recordID]
            )
        case .readingHistory:
            try db.execute(
                sql: "DELETE FROM reading_history WHERE id = ?",
                arguments: [tombstone.key.recordID]
            )
        case .readingProgress:
            try db.execute(
                sql: "DELETE FROM reading_progress WHERE space_id = ?",
                arguments: [tombstone.key.recordID]
            )
            result.affectedSpaceIDs.insert(tombstone.key.recordID)
        case .spaceSource:
            if let (spaceID, sourceID) = SyncRecordKey.parseSpaceSourceID(tombstone.key.recordID) {
                try db.execute(
                    sql: "DELETE FROM space_sources WHERE space_id = ? AND source_id = ?",
                    arguments: [spaceID, sourceID]
                )
                try invalidateRoutesAndPruneProgressForRemovedSource(
                    sourceID: sourceID,
                    spaceIDs: [spaceID],
                    in: db,
                    result: &result
                )
                result.affectedSpaceIDs.insert(spaceID)
            }
        case .readingSpace:
            let cascadedAnnotations = try String.fetchAll(
                db,
                sql: "SELECT id FROM annotations WHERE space_id = ?",
                arguments: [tombstone.key.recordID]
            )
            let cascadedTagLinks = try Row.fetchAll(
                db,
                sql: """
                    SELECT l.annotation_id, l.tag_id
                    FROM annotation_tag_links l
                    JOIN annotations a ON a.id = l.annotation_id
                    WHERE a.space_id = ?
                    """,
                arguments: [tombstone.key.recordID]
            )
            try db.execute(
                sql: "DELETE FROM reading_spaces WHERE id = ?",
                arguments: [tombstone.key.recordID]
            )
            for annotationID in cascadedAnnotations {
                try db.execute(
                    sql: "DELETE FROM sync_record_versions WHERE record_type = ? AND record_id = ?",
                    arguments: [SyncRecordType.annotation.rawValue, annotationID]
                )
            }
            for row in cascadedTagLinks {
                let annotationID: String = row["annotation_id"]
                let tagID: String = row["tag_id"]
                try db.execute(
                    sql: "DELETE FROM sync_record_versions WHERE record_type = ? AND record_id = ?",
                    arguments: [
                        SyncRecordType.annotationTagLink.rawValue,
                        SyncRecordKey.tagLinkID(annotationID: annotationID, tagID: tagID),
                    ]
                )
            }
            result.affectedSpaceIDs.insert(tombstone.key.recordID)
        case .source:
            let spaceIDs = try String.fetchAll(
                db,
                sql: "SELECT space_id FROM space_sources WHERE source_id = ?",
                arguments: [tombstone.key.recordID]
            )
            try db.execute(sql: "DELETE FROM annotations WHERE source_id = ?", arguments: [tombstone.key.recordID])
            try db.execute(sql: "DELETE FROM reading_history WHERE source_id = ?", arguments: [tombstone.key.recordID])
            try db.execute(sql: "DELETE FROM source_access_bookmarks WHERE source_id = ?", arguments: [tombstone.key.recordID])
            try db.execute(sql: "DELETE FROM space_sources WHERE source_id = ?", arguments: [tombstone.key.recordID])
            try db.execute(
                sql: """
                    UPDATE sources
                    SET managed_state = 'removed', latest_snapshot_id = NULL, updated_at = ?
                    WHERE id = ?
                    """,
                arguments: [tombstone.deletedAt, tombstone.key.recordID]
            )
            try invalidateRoutesAndPruneProgressForRemovedSource(
                sourceID: tombstone.key.recordID,
                spaceIDs: spaceIDs,
                scanAllSpaces: true,
                in: db,
                result: &result
            )
            result.affectedSpaceIDs.formUnion(spaceIDs)
        case .snapshot, .snapshotBlob:
            // Snapshots and content-addressed blobs are immutable historical evidence.
            break
        }
        result.appliedCount += 1
    }

    private func migrateTagLinksAndPendingUploads(
        from oldTagID: String,
        to canonicalTagID: String,
        in db: Database,
        at date: Date
    ) throws {
        let linkedAnnotationIDs = try String.fetchAll(
            db,
            sql: "SELECT annotation_id FROM annotation_tag_links WHERE tag_id = ?",
            arguments: [oldTagID]
        )
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO annotation_tag_links (annotation_id, tag_id)
                SELECT annotation_id, ? FROM annotation_tag_links WHERE tag_id = ?
                """,
            arguments: [canonicalTagID, oldTagID]
        )
        // Clear stale outbox entries keyed by the superseded tag ID and re-enqueue canonical
        // tag-link upserts so unuploaded local associations propagate under the canonical ID.
        try db.execute(
            sql: "DELETE FROM sync_pending_changes WHERE record_type = ? AND record_id = ?",
            arguments: [SyncRecordType.annotationTag.rawValue, oldTagID]
        )
        let pendingOldLinks = try Row.fetchAll(
            db,
            sql: "SELECT record_id, change_kind FROM sync_pending_changes WHERE record_type = ?",
            arguments: [SyncRecordType.annotationTagLink.rawValue]
        )
        var annotationIDsToEnqueue = Set(linkedAnnotationIDs)
        for row in pendingOldLinks {
            let recordID: String = row["record_id"]
            if let (annotationID, tagID) = SyncRecordKey.parseTagLinkID(recordID), tagID == oldTagID {
                try db.execute(
                    sql: "DELETE FROM sync_pending_changes WHERE record_type = ? AND record_id = ?",
                    arguments: [SyncRecordType.annotationTagLink.rawValue, recordID]
                )
                let kind: String = row["change_kind"]
                if kind == SyncChangeKind.upsert.rawValue {
                    annotationIDsToEnqueue.insert(annotationID)
                }
            }
        }
        if try LibraryDatabase.isCloudSyncEnabled(in: db) {
            for annotationID in annotationIDsToEnqueue {
                let linkExists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM annotation_tag_links WHERE annotation_id = ? AND tag_id = ?)",
                    arguments: [annotationID, canonicalTagID]
                ) == true
                guard linkExists else { continue }
                try LibraryDatabase.enqueuePendingSyncChange(
                    in: db,
                    key: SyncRecordKey(
                        type: .annotationTagLink,
                        recordID: SyncRecordKey.tagLinkID(annotationID: annotationID, tagID: canonicalTagID)
                    ),
                    kind: .upsert,
                    at: date
                )
            }
        }
    }

    private func pruneStalePositionsForSource(
        sourceID: String,
        activeSnapshotID: String?,
        in db: Database,
        result: inout SyncApplyResult
    ) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT space_id, payload_json FROM reading_progress")
        for row in rows {
            let spaceID: String = row["space_id"]
            let payloadData: Data = row["payload_json"]
            guard var progress = try? LibraryDatabase.syncJSONDecoder.decode(ReadingProgress.self, from: payloadData),
                  let position = progress.sourcePositions[sourceID],
                  position.locator.snapshotID != activeSnapshotID else {
                continue
            }
            progress.sourcePositions.removeValue(forKey: sourceID)
            let encoded = try LibraryDatabase.syncJSONEncoder.encode(progress)
            try db.execute(
                sql: "UPDATE reading_progress SET payload_json = ? WHERE space_id = ?",
                arguments: [encoded, spaceID]
            )
            result.affectedSpaceIDs.insert(spaceID)
        }
    }

    private func invalidateRoutesAndPruneProgressForRemovedSource(
        sourceID: String,
        spaceIDs: [String],
        scanAllSpaces: Bool = false,
        in db: Database,
        result: inout SyncApplyResult
    ) throws {
        var affectedSpaces = Set(spaceIDs)

        if scanAllSpaces {
            let graphRows = try Row.fetchAll(db, sql: "SELECT space_id, payload_json FROM reading_graphs")
            for row in graphRows {
                let spaceID: String = row["space_id"]
                let payloadData: Data = row["payload_json"]
                if let graph = try? LibraryDatabase.syncJSONDecoder.decode(ReadingGraph.self, from: payloadData),
                   graph.sourceSnapshots.contains(where: { $0.sourceID == sourceID }) {
                    affectedSpaces.insert(spaceID)
                }
            }
            let allProgressRows = try Row.fetchAll(db, sql: "SELECT space_id, payload_json FROM reading_progress")
            for row in allProgressRows {
                let spaceID: String = row["space_id"]
                let payloadData: Data = row["payload_json"]
                if let progress = try? LibraryDatabase.syncJSONDecoder.decode(ReadingProgress.self, from: payloadData),
                   progress.sourcePositions[sourceID] != nil || progress.sourceRoles[sourceID] != nil {
                    affectedSpaces.insert(spaceID)
                }
            }
        }

        for spaceID in affectedSpaces {
            // Match `LibraryDatabase.commitRemoval`: invalidate device-local reading graphs/plans
            // and reset graph/unit activation so deleted source units never remain selectable.
            try db.execute(sql: "DELETE FROM reading_plans WHERE space_id = ?", arguments: [spaceID])
            try db.execute(sql: "DELETE FROM reading_graphs WHERE space_id = ?", arguments: [spaceID])

            if let row = try Row.fetchOne(
                db,
                sql: "SELECT payload_json FROM reading_progress WHERE space_id = ?",
                arguments: [spaceID]
            ) {
                let payloadData: Data = row["payload_json"]
                if var progress = try? LibraryDatabase.syncJSONDecoder.decode(ReadingProgress.self, from: payloadData) {
                    let hadPosition = progress.sourcePositions.removeValue(forKey: sourceID) != nil
                    let hadRole = progress.sourceRoles.removeValue(forKey: sourceID) != nil
                    let hadRoute = progress.graphVersion != nil
                        || progress.currentUnitID != nil
                        || progress.currentPlanStepID != nil
                        || !progress.units.isEmpty
                    if hadPosition || hadRole || hadRoute {
                        progress.graphVersion = nil
                        progress.currentUnitID = nil
                        progress.currentPlanStepID = nil
                        progress.units = [:]
                        let encoded = try LibraryDatabase.syncJSONEncoder.encode(progress)
                        try db.execute(
                            sql: "UPDATE reading_progress SET payload_json = ? WHERE space_id = ?",
                            arguments: [encoded, spaceID]
                        )
                    }
                }
            }
            result.affectedSpaceIDs.insert(spaceID)
        }
    }

    private func finishSyncedVersion(
        envelope: SyncEnvelope,
        contentHash: String,
        in db: Database
    ) throws {
        try LibraryDatabase.saveSyncRecordVersion(
            SyncRecordVersion(
                key: envelope.key,
                updatedAt: envelope.updatedAt,
                deviceID: envelope.modifiedByDeviceID,
                contentHash: contentHash,
                systemFields: envelope.systemFields
            ),
            in: db
        )
        try db.execute(
            sql: "DELETE FROM sync_pending_changes WHERE record_type = ? AND record_id = ?",
            arguments: [envelope.key.type.rawValue, envelope.key.recordID]
        )
    }

    private func preserveLocalWinner(
        key: SyncRecordKey,
        localUpdatedAt: Date,
        localDeviceID: String,
        remoteSystemFields: Data?,
        in db: Database,
        result: inout SyncApplyResult
    ) throws {
        result.conflictsResolved += 1
        if let remoteSystemFields {
            let existing = try LibraryDatabase.syncRecordVersion(for: key, in: db)
            try LibraryDatabase.saveSyncRecordVersion(
                SyncRecordVersion(
                    key: key,
                    updatedAt: localUpdatedAt,
                    deviceID: localDeviceID,
                    contentHash: existing?.contentHash ?? "",
                    systemFields: remoteSystemFields
                ),
                in: db
            )
        }
        if try LibraryDatabase.isCloudSyncEnabled(in: db) {
            try LibraryDatabase.enqueuePendingSyncChange(
                in: db,
                key: key,
                kind: .upsert,
                at: localUpdatedAt
            )
        }
    }
}
