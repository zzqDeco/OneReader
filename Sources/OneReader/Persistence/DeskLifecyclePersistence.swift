import Foundation
import GRDB

extension LibraryDatabase {
    func renameSpace(id: String, title: String) throws {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw ReaderPersistenceError.invalidProgress("空间名称不能为空")
        }
        try pool.write { db in
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [id]
            ) ?? false else {
                throw LibraryStorageError.missingSpace(id)
            }
            try db.execute(
                sql: "UPDATE reading_spaces SET title = ?, updated_at = ? WHERE id = ?",
                arguments: [normalized, Date.now, id]
            )
            try Self.recordLocalSyncUpsert(
                in: db,
                key: SyncRecordKey(type: .readingSpace, recordID: id)
            )
        }
        notifyLocalSyncMutation()
    }

    func renameSource(id: String, displayName: String) throws {
        let normalized = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw ReaderPersistenceError.invalidProgress("来源名称不能为空")
        }
        try pool.write { db in
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM sources WHERE id = ? AND managed_state != 'removed')",
                arguments: [id]
            ) ?? false else {
                throw LibraryStorageError.missingSource(id)
            }
            try db.execute(
                sql: "UPDATE sources SET display_name = ?, updated_at = ? WHERE id = ?",
                arguments: [normalized, Date.now, id]
            )
            try Self.recordLocalSyncUpsert(
                in: db,
                key: SyncRecordKey(type: .source, recordID: id)
            )
        }
        notifyLocalSyncMutation()
    }

    func exclusivelyOwnedSourceIDs(inSpaceID spaceID: String) throws -> [String] {
        try pool.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT source_id
                    FROM space_sources
                    WHERE space_id = ?
                      AND source_id NOT IN (
                          SELECT source_id FROM space_sources WHERE space_id != ?
                      )
                    ORDER BY added_at ASC, source_id ASC
                    """,
                arguments: [spaceID, spaceID]
            )
        }
    }

    func attachSourceToSpace(sourceID: String, spaceID: String) throws {
        try pool.write { db in
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [spaceID]
            ) ?? false else {
                throw LibraryStorageError.missingSpace(spaceID)
            }
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM sources WHERE id = ? AND managed_state != 'removed')",
                arguments: [sourceID]
            ) ?? false else {
                throw LibraryStorageError.missingSource(sourceID)
            }
            let position = try Int.fetchOne(
                db,
                sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM space_sources WHERE space_id = ?",
                arguments: [spaceID]
            ) ?? 0
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO space_sources (space_id, source_id, position, added_at)
                    VALUES (?, ?, ?, ?)
                    """,
                arguments: [spaceID, sourceID, position, Date.now]
            )
            if db.changesCount > 0 {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(
                        type: .spaceSource,
                        recordID: SyncRecordKey.spaceSourceID(spaceID: spaceID, sourceID: sourceID)
                    )
                )
            }
        }
        notifyLocalSyncMutation()
    }

    func detachSourceFromSpace(sourceID: String, spaceID: String) throws -> Int? {
        let generation: Int? = try pool.write { db in
            let now = Date.now
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [spaceID]
            ) ?? false else {
                throw LibraryStorageError.missingSpace(spaceID)
            }
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM space_sources WHERE space_id = ? AND source_id = ?)",
                arguments: [spaceID, sourceID]
            ) ?? false else {
                throw LibraryStorageError.missingSource(sourceID)
            }

            let movedAnnotationIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM annotations WHERE space_id = ? AND source_id = ?",
                arguments: [spaceID, sourceID]
            )
            let deletedHistoryIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM reading_history WHERE space_id = ? AND source_id = ?",
                arguments: [spaceID, sourceID]
            )

            try db.execute(
                sql: "DELETE FROM space_sources WHERE space_id = ? AND source_id = ?",
                arguments: [spaceID, sourceID]
            )
            try Self.recordLocalSyncDelete(
                in: db,
                key: SyncRecordKey(
                    type: .spaceSource,
                    recordID: SyncRecordKey.spaceSourceID(spaceID: spaceID, sourceID: sourceID)
                ),
                at: now
            )

            let destinationSpaceID: String
            let createdStandaloneSpace: Bool
            if let survivingSpaceID = try String.fetchOne(
                db,
                sql: """
                    SELECT space_id
                    FROM space_sources
                    WHERE source_id = ? AND space_id != ?
                    ORDER BY added_at ASC, space_id ASC
                    LIMIT 1
                    """,
                arguments: [sourceID, spaceID]
            ) {
                destinationSpaceID = survivingSpaceID
                createdStandaloneSpace = false
            } else {
                let standaloneSpaceID = try Self.createStandaloneSpaceForDetachedSource(
                    db: db,
                    sourceID: sourceID,
                    originSpaceID: spaceID
                )
                destinationSpaceID = standaloneSpaceID
                createdStandaloneSpace = true
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .readingSpace, recordID: standaloneSpaceID),
                    at: now
                )
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(
                        type: .spaceSource,
                        recordID: SyncRecordKey.spaceSourceID(spaceID: standaloneSpaceID, sourceID: sourceID)
                    ),
                    at: now
                )
            }

            try db.execute(
                sql: "UPDATE annotations SET space_id = ?, updated_at = ? WHERE space_id = ? AND source_id = ?",
                arguments: [destinationSpaceID, now, spaceID, sourceID]
            )
            for annotationID in movedAnnotationIDs {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .annotation, recordID: annotationID),
                    at: now
                )
            }
            try Self.recordReassignedAnnotationTagLinksForSync(
                annotationIDs: movedAnnotationIDs,
                in: db,
                at: now
            )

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
                var progress = try Self.deskLifecycleDecoder.decode(
                    ReadingProgress.self,
                    from: payload
                )
                let detachedPosition = progress.sourcePositions[sourceID]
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
                        try Self.deskLifecycleEncoder.encode(progress),
                        progress.lastActiveAt,
                        spaceID,
                    ]
                )
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .readingProgress, recordID: spaceID),
                    at: now
                )

                if createdStandaloneSpace, let detachedPosition {
                    let standaloneProgress = ReadingProgress(
                        sourcePositions: [sourceID: detachedPosition],
                        lastActiveAt: detachedPosition.updatedAt
                    )
                    try db.execute(
                        sql: """
                            INSERT OR REPLACE INTO reading_progress
                                (space_id, schema_version, payload_json, updated_at)
                            VALUES (?, ?, ?, ?)
                            """,
                        arguments: [
                            destinationSpaceID,
                            standaloneProgress.schemaVersion,
                            try Self.deskLifecycleEncoder.encode(standaloneProgress),
                            standaloneProgress.lastActiveAt,
                        ]
                    )
                    try Self.recordLocalSyncUpsert(
                        in: db,
                        key: SyncRecordKey(type: .readingProgress, recordID: destinationSpaceID),
                        at: now
                    )
                }
            }

            try db.execute(
                sql: "DELETE FROM reading_plans WHERE space_id = ?",
                arguments: [spaceID]
            )
            try db.execute(
                sql: "DELETE FROM reading_graphs WHERE space_id = ?",
                arguments: [spaceID]
            )
            try db.execute(
                sql: "DELETE FROM reading_history WHERE space_id = ? AND source_id = ?",
                arguments: [spaceID, sourceID]
            )
            for historyID in deletedHistoryIDs {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(type: .readingHistory, recordID: historyID),
                    at: now
                )
            }

            let metadata = try Self.deskLifecycleEncoder.encode([
                "category": "source-detached",
                "sourceID": sourceID,
            ])
            let runRows = try Row.fetchAll(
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
            for runRow in runRows {
                let runID: String = runRow["id"]
                try db.execute(
                    sql: """
                        UPDATE agent_runs
                        SET state = 'cancelled', finished_at = ?, error_category = 'source-detached'
                        WHERE id = ?
                          AND state IN ('queued', 'running', 'waitingForUser', 'interrupted')
                        """,
                    arguments: [Date.now, runID]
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
                        VALUES (?, ?, ?, 'cancelled', 'source', '来源已移出当前阅读空间；旧 Run 已取消。', ?, ?)
                        """,
                    arguments: [
                        UUID().uuidString.lowercased(),
                        runID,
                        sequence,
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
            return try Int.fetchOne(
                db,
                sql: "SELECT generation FROM reading_agent_sessions WHERE space_id = ?",
                arguments: [spaceID]
            )
        }
        notifyLocalSyncMutation()
        return generation
    }

    func deleteSpaceRecord(id spaceID: String) throws {
        try pool.write { db in
            let now = Date.now
            guard try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_spaces WHERE id = ?)",
                arguments: [spaceID]
            ) ?? false else {
                throw LibraryStorageError.missingSpace(spaceID)
            }

            let reassignedAnnotationIDs = try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM annotations
                    WHERE space_id = ?
                      AND EXISTS (
                          SELECT 1
                          FROM space_sources
                          WHERE space_sources.source_id = annotations.source_id
                            AND space_sources.space_id != ?
                      )
                    """,
                arguments: [spaceID, spaceID]
            )

            try db.execute(
                sql: """
                    UPDATE annotations
                    SET space_id = (
                        SELECT space_id
                        FROM space_sources
                        WHERE space_sources.source_id = annotations.source_id
                          AND space_sources.space_id != ?
                        ORDER BY added_at ASC, space_id ASC
                        LIMIT 1
                    ),
                    updated_at = ?
                    WHERE space_id = ?
                      AND EXISTS (
                          SELECT 1
                          FROM space_sources
                          WHERE space_sources.source_id = annotations.source_id
                            AND space_sources.space_id != ?
                      )
                    """,
                arguments: [spaceID, now, spaceID, spaceID]
            )
            for annotationID in reassignedAnnotationIDs {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .annotation, recordID: annotationID),
                    at: now
                )
            }
            try Self.recordReassignedAnnotationTagLinksForSync(
                annotationIDs: reassignedAnnotationIDs,
                in: db,
                at: now
            )

            // Defensive safeguard: if any surviving (non-removed) source still has
            // annotations bound to this space without another space_sources entry,
            // promote it into a standalone space so ON DELETE CASCADE never drops its notes.
            let unattachedAnnotationSourceIDs = try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT annotations.source_id
                    FROM annotations
                    JOIN sources ON sources.id = annotations.source_id
                    WHERE annotations.space_id = ?
                      AND sources.managed_state != 'removed'
                      AND NOT EXISTS (
                          SELECT 1
                          FROM space_sources
                          WHERE space_sources.source_id = annotations.source_id
                            AND space_sources.space_id = ?
                      )
                    ORDER BY annotations.source_id ASC
                    """,
                arguments: [spaceID, spaceID]
            )
            for sourceID in unattachedAnnotationSourceIDs {
                let promotedAnnotationIDs = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM annotations WHERE space_id = ? AND source_id = ?",
                    arguments: [spaceID, sourceID]
                )
                let standaloneSpaceID = try Self.createStandaloneSpaceForDetachedSource(
                    db: db,
                    sourceID: sourceID,
                    originSpaceID: spaceID
                )
                try db.execute(
                    sql: "UPDATE annotations SET space_id = ?, updated_at = ? WHERE space_id = ? AND source_id = ?",
                    arguments: [standaloneSpaceID, now, spaceID, sourceID]
                )
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(type: .readingSpace, recordID: standaloneSpaceID),
                    at: now
                )
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(
                        type: .spaceSource,
                        recordID: SyncRecordKey.spaceSourceID(spaceID: standaloneSpaceID, sourceID: sourceID)
                    ),
                    at: now
                )
                for annotationID in promotedAnnotationIDs {
                    try Self.recordLocalSyncUpsert(
                        in: db,
                        key: SyncRecordKey(type: .annotation, recordID: annotationID),
                        at: now
                    )
                }
                try Self.recordReassignedAnnotationTagLinksForSync(
                    annotationIDs: promotedAnnotationIDs,
                    in: db,
                    at: now
                )
            }

            let cascadingSourceIDs = try String.fetchAll(
                db,
                sql: "SELECT source_id FROM space_sources WHERE space_id = ?",
                arguments: [spaceID]
            )
            let cascadingAnnotationIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM annotations WHERE space_id = ?",
                arguments: [spaceID]
            )
            let cascadingTagLinks = try Row.fetchAll(
                db,
                sql: """
                    SELECT l.annotation_id, l.tag_id
                    FROM annotation_tag_links l
                    JOIN annotations a ON a.id = l.annotation_id
                    WHERE a.space_id = ?
                    """,
                arguments: [spaceID]
            )
            let cascadingHistoryIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM reading_history WHERE space_id = ?",
                arguments: [spaceID]
            )
            let hadProgress = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM reading_progress WHERE space_id = ?)",
                arguments: [spaceID]
            ) ?? false

            try db.execute(
                sql: "DELETE FROM reading_spaces WHERE id = ?",
                arguments: [spaceID]
            )

            for row in cascadingTagLinks {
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
            for annotationID in cascadingAnnotationIDs {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(type: .annotation, recordID: annotationID),
                    at: now
                )
            }
            for historyID in cascadingHistoryIDs {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(type: .readingHistory, recordID: historyID),
                    at: now
                )
            }
            for sourceID in cascadingSourceIDs {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(
                        type: .spaceSource,
                        recordID: SyncRecordKey.spaceSourceID(spaceID: spaceID, sourceID: sourceID)
                    ),
                    at: now
                )
            }
            if hadProgress {
                try Self.recordLocalSyncDelete(
                    in: db,
                    key: SyncRecordKey(type: .readingProgress, recordID: spaceID),
                    at: now
                )
            }
            try Self.recordLocalSyncDelete(
                in: db,
                key: SyncRecordKey(type: .readingSpace, recordID: spaceID),
                at: now
            )
        }
        notifyLocalSyncMutation()
    }

    private static func createStandaloneSpaceForDetachedSource(
        db: Database,
        sourceID: String,
        originSpaceID: String
    ) throws -> String {
        let now = Date.now
        let sourceDisplayName = try String.fetchOne(
            db,
            sql: "SELECT display_name FROM sources WHERE id = ?",
            arguments: [sourceID]
        ) ?? sourceID
        let stem = (sourceDisplayName as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let standaloneTitle = stem.isEmpty ? sourceDisplayName : stem
        let organizationState = try String.fetchOne(
            db,
            sql: "SELECT organization_state FROM reading_spaces WHERE id = ?",
            arguments: [originSpaceID]
        ) ?? SpaceOrganizationState.reading.rawValue
        let standaloneSpaceID = UUID().uuidString.lowercased()
        try db.execute(
            sql: """
                INSERT INTO reading_spaces
                    (id, title, is_favorite, created_at, updated_at, last_opened_at, organization_state)
                VALUES (?, ?, 0, ?, ?, NULL, ?)
                """,
            arguments: [standaloneSpaceID, standaloneTitle, now, now, organizationState]
        )
        try db.execute(
            sql: """
                INSERT INTO space_sources (space_id, source_id, position, added_at)
                VALUES (?, ?, 0, ?)
                """,
            arguments: [standaloneSpaceID, sourceID, now]
        )
        return standaloneSpaceID
    }

    private static func recordReassignedAnnotationTagLinksForSync(
        annotationIDs: [String],
        in db: Database,
        at date: Date
    ) throws {
        for annotationID in annotationIDs {
            let tagIDs = try String.fetchAll(
                db,
                sql: "SELECT tag_id FROM annotation_tag_links WHERE annotation_id = ?",
                arguments: [annotationID]
            )
            for tagID in tagIDs {
                try Self.recordLocalSyncUpsert(
                    in: db,
                    key: SyncRecordKey(
                        type: .annotationTagLink,
                        recordID: SyncRecordKey.tagLinkID(annotationID: annotationID, tagID: tagID)
                    ),
                    at: date
                )
            }
        }
    }

    private static var deskLifecycleEncoder: JSONEncoder {
        SyncDateCoding.makeEncoder()
    }

    private static var deskLifecycleDecoder: JSONDecoder {
        SyncDateCoding.makeDecoder()
    }
}
