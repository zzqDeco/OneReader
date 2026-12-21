import Foundation
import GRDB
import os

enum LibraryDatabaseError: LocalizedError, Equatable {
    case corruptValue(table: String, column: String, value: String)
    case staleOCRPlan

    var errorDescription: String? {
        switch self {
        case let .corruptValue(table, column, value):
            "数据库字段无法解码：\(table).\(column)=\(value)"
        case .staleOCRPlan:
            "识别版本在探测或索引期间发生变化，请重新探测来源。"
        }
    }
}

final class LibraryDatabase: @unchecked Sendable {
    static let schemaVersion = 17
    static let adapterSchemaVersion = 1
    static let agentRuntimeSchemaVersion = 6

    let layout: ApplicationSupportLayout
    let pool: DatabasePool
    private let syncMutationObserverLock = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(
        initialState: nil
    )

    func setSyncMutationObserver(_ observer: (@Sendable () -> Void)?) {
        syncMutationObserverLock.withLock { $0 = observer }
    }

    func notifyLocalSyncMutation() {
        let observer = syncMutationObserverLock.withLock { $0 }
        observer?()
    }

    init(rootURL: URL? = nil) throws {
        layout = ApplicationSupportLayout(rootURL: rootURL)
        try layout.prepare()

        var configuration = Configuration()
        configuration.label = "OneReader.Library"
        configuration.maximumReaderCount = 4
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
        }

        pool = try DatabasePool(
            path: layout.databaseURL.path,
            configuration: configuration
        )

        let migrator = Self.makeMigrator()
        try migrator.migrate(pool)
        try recoverInterruptedObservationIndexes()
        try interruptIncompleteAgentRuns()
        try interruptIncompleteOCRJobs()
        try invalidateStaleOCRPlans()
        try LegacyProgressMigration.backUpIfNeeded(layout: layout, pool: pool)
    }

    func schemaMetadata() throws -> [String: String] {
        try pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT key, value FROM library_metadata ORDER BY key"
            )
            return Dictionary(uniqueKeysWithValues: rows.map { row in
                let key: String = row["key"]
                let value: String = row["value"]
                return (key, value)
            })
        }
    }

    func journalMode() throws -> String {
        try pool.read { db in
            try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? "unknown"
        }
    }

    func fetchSources(includeRemoved: Bool = false) throws -> [Source] {
        try pool.read { db in
            let predicate = includeRemoved ? "" : "WHERE managed_state != 'removed'"
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM sources
                    \(predicate)
                    ORDER BY updated_at DESC, id
                    """
            )
            return try rows.map(Self.decodeSource)
        }
    }

    func fetchSource(id: String, includeRemoved: Bool = false) throws -> Source? {
        try pool.read { db in
            let sql = includeRemoved
                ? "SELECT * FROM sources WHERE id = ? LIMIT 1"
                : "SELECT * FROM sources WHERE id = ? AND managed_state != 'removed' LIMIT 1"
            guard let row = try Row.fetchOne(db, sql: sql, arguments: [id]) else {
                return nil
            }
            return try Self.decodeSource(row)
        }
    }

    func fetchSpaces() throws -> [ReadingSpace] {
        try pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM reading_spaces ORDER BY updated_at DESC, id"
            )
            return rows.map(Self.decodeSpace)
        }
    }

    func fetchSpace(id: String) throws -> ReadingSpace? {
        try pool.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM reading_spaces WHERE id = ? LIMIT 1",
                arguments: [id]
            ) else {
                return nil
            }
            return Self.decodeSpace(row)
        }
    }

    func fetchSnapshots(sourceID: String? = nil) throws -> [SourceSnapshot] {
        try pool.read { db in
            let rows: [Row]
            if let sourceID {
                rows = try Row.fetchAll(
                    db,
                    sql: "SELECT * FROM snapshots WHERE source_id = ? ORDER BY created_at DESC",
                    arguments: [sourceID]
                )
            } else {
                rows = try Row.fetchAll(
                    db,
                    sql: "SELECT * FROM snapshots ORDER BY created_at DESC"
                )
            }
            return try rows.map(Self.decodeSnapshot)
        }
    }

    func fetchSnapshot(id: String, sourceID: String? = nil) throws -> SourceSnapshot? {
        try pool.read { db in
            let row: Row?
            if let sourceID {
                row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM snapshots WHERE id = ? AND source_id = ? LIMIT 1",
                    arguments: [id, sourceID]
                )
            } else {
                row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM snapshots WHERE id = ? LIMIT 1",
                    arguments: [id]
                )
            }
            return try row.map(Self.decodeSnapshot)
        }
    }

    func activeSnapshotIDs() throws -> Set<String> {
        try pool.read { db in
            Set(try String.fetchAll(
                db,
                sql: """
                    SELECT snapshots.id
                    FROM snapshots
                    JOIN sources ON sources.id = snapshots.source_id
                    WHERE sources.managed_state != 'removed'
                    """
            ))
        }
    }

    func sourceIDs(in spaceID: String) throws -> [String] {
        try pool.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT source_id
                    FROM space_sources
                    WHERE space_id = ?
                    ORDER BY position, added_at
                    """,
                arguments: [spaceID]
            )
        }
    }

    func spaceIDs(containing sourceID: String) throws -> [String] {
        try pool.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT space_id FROM space_sources WHERE source_id = ? ORDER BY space_id",
                arguments: [sourceID]
            )
        }
    }

    func existingManagedPath(forDigest digest: String) throws -> String? {
        try pool.read { db in
            try String.fetchOne(
                db,
                sql: """
                    SELECT snapshots.managed_relative_path
                    FROM snapshots
                    JOIN sources ON sources.id = snapshots.source_id
                    WHERE snapshots.digest = ?
                      AND snapshots.managed_relative_path IS NOT NULL
                      AND sources.managed_state != 'removed'
                    ORDER BY snapshots.created_at
                    LIMIT 1
                    """,
                arguments: [digest]
            )
        }
    }

    func containsSpace(_ id: String) throws -> Bool {
        try pool.read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [id]
            ) ?? false
        }
    }

    func commitImport(
        source: Source,
        snapshot: SourceSnapshot,
        space: ReadingSpace,
        createsSpace: Bool,
        accessBookmark: Data? = nil,
        capture: CaptureImportContext? = nil
    ) throws {
        try pool.write { db in
            if let capture {
                try Self.validateCaptureClaim(capture, in: db)
                guard try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM capture_jobs
                        WHERE id = ? AND phase = 'importing' AND source_id IS NULL)
                    """, arguments: [capture.jobID]) == true else {
                    throw CaptureError.noLongerActive
                }
            }
            if createsSpace {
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
            } else {
                let exists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                    arguments: [space.id]
                ) ?? false
                guard exists else {
                    throw LibraryStorageError.missingSpace(space.id)
                }
            }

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
                    source.managedState.rawValue,
                    source.latestSnapshotID,
                    source.failureReason,
                    source.isFavorite,
                    source.createdAt,
                    source.updatedAt,
                ]
            )

            if let accessBookmark {
                try db.execute(
                    sql: """
                        INSERT INTO source_access_bookmarks
                            (source_id, bookmark_data, updated_at)
                        VALUES (?, ?, ?)
                        """,
                    arguments: [source.id, accessBookmark, Date.now]
                )
            }

            try db.execute(
                sql: """
                    INSERT INTO snapshots
                        (id, source_id, revision_kind, revision, digest, origin_url,
                         managed_relative_path, byte_count, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    snapshot.id,
                    snapshot.sourceID,
                    snapshot.revisionKind.rawValue,
                    snapshot.revision,
                    snapshot.digest,
                    snapshot.origin?.absoluteString,
                    snapshot.managedRelativePath,
                    snapshot.byteCount,
                    snapshot.observedAt,
                ]
            )

            let position = try Int.fetchOne(
                db,
                sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM space_sources WHERE space_id = ?",
                arguments: [space.id]
            ) ?? 0
            try db.execute(
                sql: """
                    INSERT INTO space_sources (space_id, source_id, position, added_at)
                    VALUES (?, ?, ?, ?)
                    """,
                arguments: [space.id, source.id, position, Date.now]
            )
            if let capture {
                try db.execute(
                    sql: """
                        UPDATE capture_jobs SET source_id = ?, snapshot_id = ?, space_id = ?,
                            phase = 'preparing', updated_at = ?
                        WHERE id = ? AND attempt_id = ?
                        """,
                    arguments: [source.id, snapshot.id, space.id, Date.now, capture.jobID, capture.attemptID]
                )
            }
            if createsSpace {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .readingSpace, recordID: space.id)
                )
            }
            try Self.recordLocalSyncUpsert(
                in: db,
                key: SyncRecordKey(type: .source, recordID: source.id)
            )
            try Self.recordLocalSyncUpsert(
                in: db,
                key: SyncRecordKey(type: .snapshot, recordID: snapshot.id)
            )
            try Self.recordLocalSnapshotBlobIfNeeded(in: db, snapshot: snapshot)
            try Self.recordLocalSyncUpsert(
                in: db,
                key: SyncRecordKey(
                    type: .spaceSource,
                    recordID: SyncRecordKey.spaceSourceID(spaceID: space.id, sourceID: source.id)
                )
            )
        }
        notifyLocalSyncMutation()
    }

    func sourceAccessBookmark(sourceID: String) throws -> Data? {
        try pool.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT bookmark_data FROM source_access_bookmarks WHERE source_id = ?",
                arguments: [sourceID]
            )
        }
    }

    func saveSourceAccessBookmark(_ data: Data, sourceID: String) throws {
        try pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO source_access_bookmarks
                        (source_id, bookmark_data, updated_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(source_id) DO UPDATE SET
                        bookmark_data = excluded.bookmark_data,
                        updated_at = excluded.updated_at
                    """,
                arguments: [sourceID, data, Date.now]
            )
        }
    }

    func commitSnapshotRefreshAndInvalidateRuns(
        _ snapshot: SourceSnapshot,
        migrations: SourceRevisionMigrationBatch = .empty
    ) throws -> [String: Int] {
        let generations = try pool.write { db in
            guard let state = try String.fetchOne(
                db,
                sql: "SELECT managed_state FROM sources WHERE id = ?",
                arguments: [snapshot.sourceID]
            ), state == SourceManagedState.ready.rawValue else {
                throw LibraryStorageError.missingSource(snapshot.sourceID)
            }
            let spaceIDs = try String.fetchAll(
                db,
                sql: "SELECT space_id FROM space_sources WHERE source_id = ? ORDER BY space_id",
                arguments: [snapshot.sourceID]
            )
            try db.execute(
                sql: """
                    INSERT INTO snapshots
                        (id, source_id, revision_kind, revision, digest, origin_url,
                         managed_relative_path, byte_count, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    snapshot.id,
                    snapshot.sourceID,
                    snapshot.revisionKind.rawValue,
                    snapshot.revision,
                    snapshot.digest,
                    snapshot.origin?.absoluteString,
                    snapshot.managedRelativePath,
                    snapshot.byteCount,
                    snapshot.observedAt,
                ]
            )
            try db.execute(
                sql: """
                    UPDATE sources
                    SET latest_snapshot_id = ?, updated_at = ?
                    WHERE id = ? AND managed_state = 'ready'
                    """,
                arguments: [snapshot.id, snapshot.observedAt, snapshot.sourceID]
            )
            guard db.changesCount == 1 else {
                throw LibraryStorageError.missingSource(snapshot.sourceID)
            }

            for migration in migrations.annotations {
                guard migration.state != .current else {
                    throw ReaderPersistenceError.invalidAnnotation(
                        "刷新迁移不能把旧 Snapshot 标记为 current"
                    )
                }
                try db.execute(
                    sql: """
                        UPDATE annotations
                        SET anchor_state = ?, updated_at = ?
                        WHERE id = ? AND source_id = ?
                        """,
                    arguments: [
                        migration.state.rawValue,
                        snapshot.observedAt,
                        migration.annotationID,
                        snapshot.sourceID,
                    ]
                )
                guard db.changesCount == 1 else {
                    throw ReaderPersistenceError.invalidAnnotation(
                        "待迁移标注不存在或不属于刷新来源"
                    )
                }
            }

            for migration in migrations.positions {
                guard migration.sourceID == snapshot.sourceID,
                      spaceIDs.contains(migration.spaceID) else {
                    throw ReaderPersistenceError.invalidProgress(
                        "刷新位置不属于当前来源或 Reading Space"
                    )
                }
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT schema_version, payload_json FROM reading_progress WHERE space_id = ?",
                    arguments: [migration.spaceID]
                ) else { continue }
                let schema: Int = row["schema_version"]
                guard schema == ReadingProgress.currentSchemaVersion else {
                    throw ReaderPersistenceError.unsupportedProgressSchema(schema)
                }
                let payload: Data = row["payload_json"]
                var progress = try JSONDecoder.databaseDecoder.decode(
                    ReadingProgress.self,
                    from: payload
                )
                if let resolved = migration.resolvedLocator {
                    guard resolved.sourceID == snapshot.sourceID,
                          resolved.snapshotID == snapshot.id else {
                        throw ReaderPersistenceError.invalidProgress(
                            "刷新后的阅读位置未绑定新 Snapshot"
                        )
                    }
                    progress.sourcePositions[snapshot.sourceID] = SourcePosition(
                        sourceID: snapshot.sourceID,
                        locator: resolved,
                        updatedAt: snapshot.observedAt
                    )
                } else {
                    progress.sourcePositions[snapshot.sourceID] = nil
                }
                progress.lastActiveAt = snapshot.observedAt
                try db.execute(
                    sql: """
                        UPDATE reading_progress
                        SET payload_json = ?, updated_at = ?
                        WHERE space_id = ?
                        """,
                    arguments: [
                        try JSONEncoder.databaseEncoder.encode(progress),
                        progress.lastActiveAt,
                        migration.spaceID,
                    ]
                )
            }
            try Self.recordLocalSyncUpsert(
                in: db,
                key: SyncRecordKey(type: .snapshot, recordID: snapshot.id),
                at: snapshot.observedAt
            )
            try Self.recordLocalSyncUpsert(
                in: db,
                key: SyncRecordKey(type: .source, recordID: snapshot.sourceID),
                at: snapshot.observedAt
            )
            try Self.recordLocalSnapshotBlobIfNeeded(
                in: db,
                snapshot: snapshot,
                at: snapshot.observedAt
            )
            for migration in migrations.annotations {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .annotation, recordID: migration.annotationID),
                    at: snapshot.observedAt
                )
            }
            for migration in migrations.positions {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .readingProgress, recordID: migration.spaceID),
                    at: snapshot.observedAt
                )
            }
            let metadata = try JSONEncoder.databaseEncoder.encode([
                "category": "source-revision-changed",
                "sourceID": snapshot.sourceID,
                "snapshotID": snapshot.id,
            ])
            return try Self.invalidateAgentRuns(
                in: db,
                spaceIDs: spaceIDs,
                errorCategory: "source-revision-changed",
                phase: "revision",
                message: "来源版本已刷新；旧 Run 已取消。",
                metadata: metadata
            )
        }
        notifyLocalSyncMutation()
        return generations
    }

    #if DEBUG
    func commitSnapshotRefreshForTesting(
        _ snapshot: SourceSnapshot,
        migrations: SourceRevisionMigrationBatch = .empty
    ) throws {
        _ = try commitSnapshotRefreshAndInvalidateRuns(snapshot, migrations: migrations)
    }
    #endif

    func removalPlan(sourceID: String) throws -> ManagedRemovalPlan {
        try pool.read { db in
            let exists = try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM sources
                        WHERE id = ? AND managed_state != 'removed'
                    )
                    """,
                arguments: [sourceID]
            ) ?? false
            guard exists else {
                throw LibraryStorageError.missingSource(sourceID)
            }

            let paths = try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT managed_relative_path
                    FROM snapshots
                    WHERE source_id = ? AND managed_relative_path IS NOT NULL
                    ORDER BY managed_relative_path
                    """,
                arguments: [sourceID]
            )
            let exclusivePaths = try paths.filter { path in
                try !(Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(
                            SELECT 1
                            FROM snapshots
                            JOIN sources ON sources.id = snapshots.source_id
                            WHERE snapshots.managed_relative_path = ?
                              AND snapshots.source_id != ?
                              AND sources.managed_state != 'removed'
                        )
                        """,
                    arguments: [path, sourceID]
                ) ?? false)
            }
            return ManagedRemovalPlan(
                sourceID: sourceID,
                exclusiveManagedRelativePaths: exclusivePaths,
                snapshotIDs: try String.fetchAll(
                    db,
                    sql: "SELECT id FROM snapshots WHERE source_id = ? ORDER BY created_at, id",
                    arguments: [sourceID]
                )
            )
        }
    }

    func commitRemoval(sourceID: String) throws -> [String: Int] {
        let generations = try pool.write { db in
            let now = Date.now
            let spaceIDs = try String.fetchAll(
                db,
                sql: "SELECT space_id FROM space_sources WHERE source_id = ? ORDER BY space_id",
                arguments: [sourceID]
            )
            let deletedAnnotationIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM annotations WHERE source_id = ?",
                arguments: [sourceID]
            )
            let deletedTagLinkRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT l.annotation_id, l.tag_id
                    FROM annotation_tag_links l
                    JOIN annotations a ON a.id = l.annotation_id
                    WHERE a.source_id = ?
                    """,
                arguments: [sourceID]
            )
            let deletedHistoryIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM reading_history WHERE source_id = ?",
                arguments: [sourceID]
            )
            let metadata = try JSONEncoder.databaseEncoder.encode([
                "category": "source-removed",
                "sourceID": sourceID,
            ])
            let generations = try Self.invalidateAgentRuns(
                in: db,
                spaceIDs: spaceIDs,
                errorCategory: "source-removed",
                phase: "source",
                message: "来源已移除；旧 Run 已取消。",
                metadata: metadata
            )

            try db.execute(
                sql: "DELETE FROM annotations WHERE source_id = ?",
                arguments: [sourceID]
            )
            try db.execute(
                sql: "DELETE FROM reading_history WHERE source_id = ?",
                arguments: [sourceID]
            )
            try db.execute(
                sql: "DELETE FROM source_access_bookmarks WHERE source_id = ?",
                arguments: [sourceID]
            )
            var updatedProgressSpaceIDs: [String] = []
            for spaceID in spaceIDs {
                if let row = try Row.fetchOne(
                    db,
                    sql: "SELECT schema_version, payload_json FROM reading_progress WHERE space_id = ?",
                    arguments: [spaceID]
                ) {
                    let schema: Int = row["schema_version"]
                    guard schema == ReadingProgress.currentSchemaVersion else {
                        throw ReaderPersistenceError.unsupportedProgressSchema(schema)
                    }
                    let payload: Data = row["payload_json"]
                    var progress = try JSONDecoder.databaseDecoder.decode(
                        ReadingProgress.self,
                        from: payload
                    )
                    progress.sourcePositions[sourceID] = nil
                    progress.sourceRoles[sourceID] = nil
                    progress.graphVersion = nil
                    progress.currentUnitID = nil
                    progress.currentPlanStepID = nil
                    progress.units = [:]
                    progress.lastActiveAt = now
                    try db.execute(
                        sql: "UPDATE reading_progress SET payload_json = ?, updated_at = ? WHERE space_id = ?",
                        arguments: [
                            try JSONEncoder.databaseEncoder.encode(progress),
                            progress.lastActiveAt,
                            spaceID,
                        ]
                    )
                    updatedProgressSpaceIDs.append(spaceID)
                }
                try db.execute(
                    sql: "DELETE FROM reading_plans WHERE space_id = ?",
                    arguments: [spaceID]
                )
                try db.execute(
                    sql: "DELETE FROM reading_graphs WHERE space_id = ?",
                    arguments: [spaceID]
                )
            }

            try db.execute(
                sql: """
                    UPDATE sources
                    SET managed_state = 'removed', latest_snapshot_id = NULL, updated_at = ?
                    WHERE id = ? AND managed_state != 'removed'
                """,
                arguments: [now, sourceID]
            )
            guard db.changesCount == 1 else {
                throw LibraryStorageError.missingSource(sourceID)
            }
            try db.execute(
                sql: "DELETE FROM space_sources WHERE source_id = ?",
                arguments: [sourceID]
            )

            for row in deletedTagLinkRows {
                let annotationID: String = row["annotation_id"]
                let tagID: String = row["tag_id"]
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(
                        type: .annotationTagLink,
                        recordID: SyncRecordKey.tagLinkID(annotationID: annotationID, tagID: tagID)
                    ),
                    at: now
                )
            }
            for annotationID in deletedAnnotationIDs {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(type: .annotation, recordID: annotationID),
                    at: now
                )
            }
            for historyID in deletedHistoryIDs {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(type: .readingHistory, recordID: historyID),
                    at: now
                )
            }
            for spaceID in spaceIDs {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(
                        type: .spaceSource,
                        recordID: SyncRecordKey.spaceSourceID(spaceID: spaceID, sourceID: sourceID)
                    ),
                    at: now
                )
            }
            for spaceID in updatedProgressSpaceIDs {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .readingProgress, recordID: spaceID),
                    at: now
                )
            }
            try Self.recordLocalSyncDelete(
                in: db,
                key: SyncRecordKey(type: .source, recordID: sourceID),
                at: now
            )
            return generations
        }
        notifyLocalSyncMutation()
        return generations
    }

    static func invalidateAgentRuns(
        in db: Database,
        spaceIDs: [String],
        errorCategory: String,
        phase: String,
        message: String,
        metadata: Data
    ) throws -> [String: Int] {
        var generations: [String: Int] = [:]
        for spaceID in spaceIDs {
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id
                    FROM agent_runs
                    WHERE space_id = ?
                      AND state IN ('queued', 'running', 'waitingForUser', 'interrupted')
                    ORDER BY created_at, id
                    """,
                arguments: [spaceID]
            )
            for row in rows {
                let runID: String = row["id"]
                try db.execute(
                    sql: """
                        UPDATE agent_runs
                        SET state = 'cancelled', finished_at = ?, error_category = ?
                        WHERE id = ?
                          AND state IN ('queued', 'running', 'waitingForUser', 'interrupted')
                        """,
                    arguments: [Date.now, errorCategory, runID]
                )
                try db.execute(
                    sql: "UPDATE agent_outputs SET disposition = 'superseded' WHERE run_id = ?",
                    arguments: [runID]
                )
                let sequence = try Int.fetchOne(
                    db,
                    sql: "SELECT COALESCE(MAX(sequence), -1) + 1 FROM agent_events WHERE run_id = ?",
                    arguments: [runID]
                ) ?? 0
                try db.execute(
                    sql: """
                        INSERT INTO agent_events
                            (id, run_id, sequence, kind, phase, message,
                             metadata_json, created_at)
                        VALUES (?, ?, ?, 'cancelled', ?, ?, ?, ?)
                        """,
                    arguments: [
                        UUID().uuidString.lowercased(),
                        runID,
                        sequence,
                        phase,
                        message,
                        metadata,
                        Date.now,
                    ]
                )
            }
            try db.execute(
                sql: """
                    UPDATE reading_agent_sessions
                    SET generation = generation + 1,
                        transcript_json = NULL,
                        projection_json = NULL,
                        updated_at = ?
                    WHERE space_id = ?
                    """,
                arguments: [Date.now, spaceID]
            )
            generations[spaceID] = try Int.fetchOne(
                db,
                sql: "SELECT generation FROM reading_agent_sessions WHERE space_id = ?",
                arguments: [spaceID]
            ) ?? 0
        }
        return generations
    }

    static func decodeSource(_ row: Row) throws -> Source {
        let originKindValue: String = row["origin_kind"]
        let stateValue: String = row["managed_state"]
        guard let originKind = SourceOriginKind(rawValue: originKindValue) else {
            throw LibraryDatabaseError.corruptValue(
                table: "sources",
                column: "origin_kind",
                value: originKindValue
            )
        }
        guard let state = SourceManagedState(rawValue: stateValue) else {
            throw LibraryDatabaseError.corruptValue(
                table: "sources",
                column: "managed_state",
                value: stateValue
            )
        }
        let originString: String? = row["origin_url"]
        return Source(
            id: row["id"],
            displayName: row["display_name"],
            originKind: originKind,
            originURL: originString.flatMap(URL.init(string:)),
            managedState: state,
            latestSnapshotID: row["latest_snapshot_id"],
            failureReason: row["failure_reason"],
            isFavorite: row["is_favorite"],
            createdAt: row["created_at"],
            updatedAt: row["updated_at"]
        )
    }

    static func decodeSpace(_ row: Row) -> ReadingSpace {
        ReadingSpace(
            id: row["id"],
            title: row["title"],
            isFavorite: row["is_favorite"],
            createdAt: row["created_at"],
            updatedAt: row["updated_at"],
            lastOpenedAt: row["last_opened_at"],
            organizationState: SpaceOrganizationState(rawValue: row["organization_state"]) ?? .reading
        )
    }

    static func decodeSnapshot(_ row: Row) throws -> SourceSnapshot {
        let revisionKindValue: String = row["revision_kind"]
        guard let revisionKind = SourceRevisionKind(rawValue: revisionKindValue) else {
            throw LibraryDatabaseError.corruptValue(
                table: "snapshots",
                column: "revision_kind",
                value: revisionKindValue
            )
        }
        let originString: String? = row["origin_url"]
        return SourceSnapshot(
            id: row["id"],
            sourceID: row["source_id"],
            revision: row["revision"],
            revisionKind: revisionKind,
            digest: row["digest"],
            observedAt: row["created_at"],
            origin: originString.flatMap(URL.init(string:)),
            managedRelativePath: row["managed_relative_path"],
            byteCount: row["byte_count"]
        )
    }
}

extension JSONEncoder {
    static var databaseEncoder: JSONEncoder {
        SyncDateCoding.makeEncoder()
    }
}

extension JSONDecoder {
    static var databaseDecoder: JSONDecoder {
        SyncDateCoding.makeDecoder()
    }
}
