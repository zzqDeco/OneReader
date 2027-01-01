import Foundation
import GRDB
import OSLog

extension LibraryDatabase {
    private static let syncLogger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "SyncPersistence"
    )

    static let syncMetadataDeviceIDKey = "device_id"
    static let syncMetadataEnabledKey = "sync_enabled"
    static let syncMetadataEngineStateKey = "engine_state_serialization"
    static let syncMetadataLastSyncAtKey = "last_sync_at"
    static let syncMetadataLastErrorKey = "last_error"

    static func registerCloudSyncMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v15-cloudkit-sync") { db in
            try db.execute(sql: """
                CREATE TABLE sync_metadata (
                    key TEXT PRIMARY KEY NOT NULL,
                    value BLOB NOT NULL
                );

                CREATE TABLE sync_record_versions (
                    record_type TEXT NOT NULL,
                    record_id TEXT NOT NULL,
                    updated_at DATETIME NOT NULL,
                    device_id TEXT NOT NULL,
                    content_hash TEXT NOT NULL,
                    system_fields BLOB,
                    PRIMARY KEY (record_type, record_id)
                );

                CREATE TABLE sync_pending_changes (
                    record_type TEXT NOT NULL,
                    record_id TEXT NOT NULL,
                    change_kind TEXT NOT NULL CHECK (change_kind IN ('upsert', 'delete')),
                    enqueued_at DATETIME NOT NULL,
                    mutation_token TEXT NOT NULL DEFAULT '',
                    retry_count INTEGER NOT NULL DEFAULT 0,
                    last_error TEXT,
                    PRIMARY KEY (record_type, record_id)
                );
                CREATE INDEX sync_pending_changes_order
                    ON sync_pending_changes(enqueued_at ASC, record_type, record_id);

                CREATE TABLE sync_tombstones (
                    record_type TEXT NOT NULL,
                    record_id TEXT NOT NULL,
                    deleted_at DATETIME NOT NULL,
                    device_id TEXT NOT NULL,
                    PRIMARY KEY (record_type, record_id)
                );

                CREATE TABLE sync_blob_states (
                    digest TEXT PRIMARY KEY NOT NULL,
                    snapshot_id TEXT,
                    state TEXT NOT NULL CHECK (
                        state IN ('localOnly', 'uploading', 'uploaded', 'missingLocal', 'downloading', 'available', 'failed')
                    ),
                    byte_count INTEGER NOT NULL DEFAULT 0,
                    updated_at DATETIME NOT NULL,
                    last_error TEXT,
                    is_retryable INTEGER NOT NULL DEFAULT 1
                );
                CREATE INDEX sync_blob_states_state ON sync_blob_states(state, updated_at);

                CREATE TABLE sync_deferred_records (
                    record_type TEXT NOT NULL,
                    record_id TEXT NOT NULL,
                    payload_json BLOB NOT NULL,
                    received_at DATETIME NOT NULL,
                    PRIMARY KEY (record_type, record_id)
                );

                CREATE TABLE sync_tag_aliases (
                    alias_tag_id TEXT PRIMARY KEY NOT NULL,
                    canonical_tag_id TEXT NOT NULL REFERENCES annotation_tags(id) ON DELETE CASCADE,
                    updated_at DATETIME NOT NULL
                );
                CREATE INDEX sync_tag_aliases_canonical ON sync_tag_aliases(canonical_tag_id);

                ALTER TABLE annotation_tags ADD COLUMN updated_at DATETIME;
                UPDATE annotation_tags SET updated_at = created_at WHERE updated_at IS NULL;

                UPDATE library_metadata SET value = '15' WHERE key = 'database_schema';
                """)

            let deviceID = UUID().uuidString.lowercased()
            try db.execute(
                sql: "INSERT INTO sync_metadata (key, value) VALUES (?, ?)",
                arguments: [syncMetadataDeviceIDKey, Data(deviceID.utf8)]
            )
            try db.execute(
                sql: "INSERT INTO sync_metadata (key, value) VALUES (?, ?)",
                arguments: [syncMetadataEnabledKey, Data("false".utf8)]
            )
        }
    }

    // MARK: - Sync Metadata

    func syncDeviceID() throws -> String {
        if let existing = try pool.read({ db in
            try Self.existingSyncDeviceID(in: db)
        }) {
            return existing
        }
        return try pool.write { db in
            try Self.syncDeviceID(in: db)
        }
    }

    static func existingSyncDeviceID(in db: Database) throws -> String? {
        guard let data = try Data.fetchOne(
            db,
            sql: "SELECT value FROM sync_metadata WHERE key = ?",
            arguments: [syncMetadataDeviceIDKey]
        ),
              let id = String(data: data, encoding: .utf8),
              !id.isEmpty else {
            return nil
        }
        return id
    }

    static func syncDeviceID(in db: Database) throws -> String {
        if let existing = try existingSyncDeviceID(in: db) {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        try db.execute(
            sql: "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?)",
            arguments: [syncMetadataDeviceIDKey, Data(generated.utf8)]
        )
        return generated
    }

    func isCloudSyncEnabled() throws -> Bool {
        try pool.read { db in
            try Self.isCloudSyncEnabled(in: db)
        }
    }

    static func isCloudSyncEnabled(in db: Database) throws -> Bool {
        guard let data = try Data.fetchOne(
            db,
            sql: "SELECT value FROM sync_metadata WHERE key = ?",
            arguments: [syncMetadataEnabledKey]
        ),
              let raw = String(data: data, encoding: .utf8) else {
            return false
        }
        return raw == "true"
    }

    func setCloudSyncEnabled(_ enabled: Bool) throws {
        try pool.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?)",
                arguments: [Self.syncMetadataEnabledKey, Data((enabled ? "true" : "false").utf8)]
            )
        }
    }

    func loadSyncEngineStateData() throws -> Data? {
        try pool.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT value FROM sync_metadata WHERE key = ?",
                arguments: [Self.syncMetadataEngineStateKey]
            )
        }
    }

    func saveSyncEngineStateData(_ data: Data?) throws {
        try pool.write { db in
            if let data {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?)",
                    arguments: [Self.syncMetadataEngineStateKey, data]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM sync_metadata WHERE key = ?",
                    arguments: [Self.syncMetadataEngineStateKey]
                )
            }
        }
    }

    static func syncZoneChangeTokenMetadataKey(zoneName: String) -> String {
        "zone_change_token_\(zoneName)"
    }

    func loadSyncZoneChangeTokenData(zoneName: String) throws -> Data? {
        let key = Self.syncZoneChangeTokenMetadataKey(zoneName: zoneName)
        return try pool.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT value FROM sync_metadata WHERE key = ?",
                arguments: [key]
            )
        }
    }

    func saveSyncZoneChangeTokenData(_ data: Data?, zoneName: String) throws {
        let key = Self.syncZoneChangeTokenMetadataKey(zoneName: zoneName)
        try pool.write { db in
            if let data {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?)",
                    arguments: [key, data]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM sync_metadata WHERE key = ?",
                    arguments: [key]
                )
            }
        }
    }

    func loadLastSyncDate() throws -> Date? {
        try pool.read { db in
            guard let data = try Data.fetchOne(
                db,
                sql: "SELECT value FROM sync_metadata WHERE key = ?",
                arguments: [Self.syncMetadataLastSyncAtKey]
            ),
                  let raw = String(data: data, encoding: .utf8),
                  let interval = TimeInterval(raw) else {
                return nil
            }
            return Date(timeIntervalSince1970: interval)
        }
    }

    func saveLastSyncDate(_ date: Date?) throws {
        try pool.write { db in
            if let date {
                let raw = String(date.timeIntervalSince1970)
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?)",
                    arguments: [Self.syncMetadataLastSyncAtKey, Data(raw.utf8)]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM sync_metadata WHERE key = ?",
                    arguments: [Self.syncMetadataLastSyncAtKey]
                )
            }
        }
    }

    func loadLastSyncError() throws -> String? {
        try pool.read { db in
            guard let data = try Data.fetchOne(
                db,
                sql: "SELECT value FROM sync_metadata WHERE key = ?",
                arguments: [Self.syncMetadataLastErrorKey]
            ),
                  let text = String(data: data, encoding: .utf8),
                  !text.isEmpty else {
                return nil
            }
            return text
        }
    }

    func saveLastSyncError(_ message: String?) throws {
        try pool.write { db in
            if let message, !message.isEmpty {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?)",
                    arguments: [Self.syncMetadataLastErrorKey, Data(message.utf8)]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM sync_metadata WHERE key = ?",
                    arguments: [Self.syncMetadataLastErrorKey]
                )
            }
        }
    }

    /// Clears only CloudKit server sync tokens/versions/outbox (e.g., on iCloud account switch),
    /// strictly preserving all local Library content, notes, and reading progress.
    func resetCloudSyncMetadataPreservingLibrary() throws {
        try pool.write { db in
            try db.execute(sql: """
                DELETE FROM sync_pending_changes;
                DELETE FROM sync_record_versions;
                DELETE FROM sync_deferred_records;
                UPDATE sync_blob_states
                SET state = CASE
                    WHEN state IN ('uploaded', 'uploading', 'available') THEN 'localOnly'
                    ELSE state
                END,
                last_error = NULL,
                updated_at = ?;
                DELETE FROM sync_metadata
                WHERE key IN (?, ?, ?) OR key GLOB 'zone_change_token_*';
                """, arguments: [
                    Date.now,
                    Self.syncMetadataEngineStateKey,
                    Self.syncMetadataLastSyncAtKey,
                    Self.syncMetadataLastErrorKey,
                ])
        }
    }

    // MARK: - Transactional Change Tracking

    static func recordLocalSyncUpsert(
        in db: Database,
        key: SyncRecordKey,
        at date: Date = .now
    ) throws {
        try db.execute(
            sql: "DELETE FROM sync_tombstones WHERE record_type = ? AND record_id = ?",
            arguments: [key.type.rawValue, key.recordID]
        )
        guard try isCloudSyncEnabled(in: db) else { return }
        try enqueuePendingSyncChange(in: db, key: key, kind: .upsert, at: date)
    }

    static func recordLocalSyncDelete(
        in db: Database,
        key: SyncRecordKey,
        at date: Date = .now
    ) throws {
        let deviceID = try syncDeviceID(in: db)
        try db.execute(
            sql: """
                INSERT INTO sync_tombstones (record_type, record_id, deleted_at, device_id)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(record_type, record_id) DO UPDATE SET
                    deleted_at = excluded.deleted_at,
                    device_id = excluded.device_id
                """,
            arguments: [key.type.rawValue, key.recordID, date, deviceID]
        )
        guard try isCloudSyncEnabled(in: db) else { return }
        try enqueuePendingSyncChange(in: db, key: key, kind: .delete, at: date)
    }

    static func recordLocalSnapshotBlobIfNeeded(
        in db: Database,
        snapshot: SourceSnapshot,
        at date: Date = .now
    ) throws {
        guard let relativePath = snapshot.managedRelativePath,
              !relativePath.isEmpty,
              !snapshot.digest.isEmpty else {
            return
        }
        let existingState = try String.fetchOne(
            db,
            sql: "SELECT state FROM sync_blob_states WHERE digest = ?",
            arguments: [snapshot.digest]
        )
        if existingState == SyncBlobStateKind.uploaded.rawValue
            || existingState == SyncBlobStateKind.available.rawValue {
            return
        }
        try upsertSyncBlobState(
            SyncBlobStateRecord(
                digest: snapshot.digest,
                snapshotID: snapshot.id,
                state: .localOnly,
                byteCount: snapshot.byteCount,
                updatedAt: date,
                lastError: nil
            ),
            in: db
        )
        guard try isCloudSyncEnabled(in: db) else { return }
        try enqueuePendingSyncChange(
            in: db,
            key: SyncRecordKey(type: .snapshotBlob, recordID: snapshot.digest),
            kind: .upsert,
            at: date
        )
    }

    static func enqueuePendingSyncChange(
        in db: Database,
        key: SyncRecordKey,
        kind: SyncChangeKind,
        at date: Date = .now
    ) throws {
        let token = UUID().uuidString.lowercased()
        try db.execute(
            sql: """
                INSERT INTO sync_pending_changes
                    (record_type, record_id, change_kind, enqueued_at, mutation_token, retry_count, last_error)
                VALUES (?, ?, ?, ?, ?, 0, NULL)
                ON CONFLICT(record_type, record_id) DO UPDATE SET
                    change_kind = excluded.change_kind,
                    enqueued_at = excluded.enqueued_at,
                    mutation_token = excluded.mutation_token,
                    retry_count = 0,
                    last_error = NULL
                """,
            arguments: [key.type.rawValue, key.recordID, kind.rawValue, date, token]
        )
    }

    func enqueuePendingSyncChange(_ key: SyncRecordKey, kind: SyncChangeKind) throws {
        try pool.write { db in
            try Self.enqueuePendingSyncChange(in: db, key: key, kind: kind)
        }
    }

    func pendingSyncChange(for key: SyncRecordKey) throws -> SyncPendingChange? {
        try pool.read { db in
            try Self.pendingSyncChange(for: key, in: db)
        }
    }

    static func pendingSyncChange(for key: SyncRecordKey, in db: Database) throws -> SyncPendingChange? {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT * FROM sync_pending_changes WHERE record_type = ? AND record_id = ?",
            arguments: [key.type.rawValue, key.recordID]
        ) else {
            return nil
        }
        return Self.decodePendingSyncChange(row)
    }

    /// Returns the canonical local record timestamp matching `buildOutgoingSyncEnvelope(for:)`,
    /// or `nil` when the record does not exist locally (or is removed / a content-addressed blob).
    static func localRecordUpdatedAt(for key: SyncRecordKey, in db: Database) throws -> Date? {
        switch key.type {
        case .readingSpace:
            return try Date.fetchOne(
                db,
                sql: "SELECT updated_at FROM reading_spaces WHERE id = ?",
                arguments: [key.recordID]
            )
        case .source:
            return try Date.fetchOne(
                db,
                sql: "SELECT updated_at FROM sources WHERE id = ? AND managed_state != 'removed'",
                arguments: [key.recordID]
            )
        case .snapshot:
            return try Date.fetchOne(
                db,
                sql: """
                    SELECT sn.observed_at FROM snapshots sn
                    JOIN sources s ON s.id = sn.source_id
                    WHERE sn.id = ? AND s.managed_state != 'removed'
                    """,
                arguments: [key.recordID]
            )
        case .snapshotBlob:
            return nil
        case .spaceSource:
            guard let (spaceID, sourceID) = SyncRecordKey.parseSpaceSourceID(key.recordID) else {
                return nil
            }
            return try Date.fetchOne(
                db,
                sql: """
                    SELECT ss.added_at FROM space_sources ss
                    JOIN sources s ON s.id = ss.source_id
                    WHERE ss.space_id = ? AND ss.source_id = ? AND s.managed_state != 'removed'
                    """,
                arguments: [spaceID, sourceID]
            )
        case .readingProgress:
            return try Date.fetchOne(
                db,
                sql: "SELECT updated_at FROM reading_progress WHERE space_id = ?",
                arguments: [key.recordID]
            )
        case .readingHistory:
            return try Date.fetchOne(
                db,
                sql: "SELECT opened_at FROM reading_history WHERE id = ?",
                arguments: [key.recordID]
            )
        case .annotation:
            return try Date.fetchOne(
                db,
                sql: "SELECT updated_at FROM annotations WHERE id = ?",
                arguments: [key.recordID]
            )
        case .annotationTag:
            return try Date.fetchOne(
                db,
                sql: "SELECT COALESCE(updated_at, created_at) FROM annotation_tags WHERE id = ?",
                arguments: [key.recordID]
            )
        case .annotationTagLink:
            guard let (annotationID, tagID) = SyncRecordKey.parseTagLinkID(key.recordID),
                  try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM annotation_tag_links WHERE annotation_id = ? AND tag_id = ?)",
                    arguments: [annotationID, tagID]
                  ) == true else {
                return nil
            }
            return try Date.fetchOne(
                db,
                sql: "SELECT updated_at FROM annotations WHERE id = ?",
                arguments: [annotationID]
            )
        }
    }

    func pendingSyncChanges(limit: Int = 500) throws -> [SyncPendingChange] {
        try pool.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM sync_pending_changes
                    ORDER BY enqueued_at ASC, record_type ASC, record_id ASC
                    LIMIT ?
                    """,
                arguments: [max(1, limit)]
            ).compactMap(Self.decodePendingSyncChange)
        }
    }

    func pendingSyncChangeCount() throws -> Int {
        try pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_pending_changes") ?? 0
        }
    }

    /// Clears a pending outbox row only when its `mutation_token` still matches the submitted
    /// generation, preserving any newer local edit or deletion made while the upload was in flight.
    @discardableResult
    func clearPendingSyncChange(_ key: SyncRecordKey, expectedToken: String) throws -> Bool {
        try pool.write { db in
            try db.execute(
                sql: """
                    DELETE FROM sync_pending_changes
                    WHERE record_type = ? AND record_id = ? AND mutation_token = ?
                    """,
                arguments: [key.type.rawValue, key.recordID, expectedToken]
            )
            return db.changesCount > 0
        }
    }

    func markPendingSyncChangeFailed(_ key: SyncRecordKey, error: String) throws {
        try pool.write { db in
            try db.execute(
                sql: """
                    UPDATE sync_pending_changes
                    SET retry_count = retry_count + 1, last_error = ?
                    WHERE record_type = ? AND record_id = ?
                    """,
                arguments: [error, key.type.rawValue, key.recordID]
            )
        }
    }

    // MARK: - Versions, Tombstones, Blobs, Deferred Queue

    func syncRecordVersion(for key: SyncRecordKey) throws -> SyncRecordVersion? {
        try pool.read { db in
            try Self.syncRecordVersion(for: key, in: db)
        }
    }

    static func syncRecordVersion(for key: SyncRecordKey, in db: Database) throws -> SyncRecordVersion? {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT * FROM sync_record_versions WHERE record_type = ? AND record_id = ?",
            arguments: [key.type.rawValue, key.recordID]
        ) else {
            return nil
        }
        return SyncRecordVersion(
            key: key,
            updatedAt: row["updated_at"],
            deviceID: row["device_id"],
            contentHash: row["content_hash"],
            systemFields: row["system_fields"]
        )
    }

    func saveSyncRecordVersion(_ version: SyncRecordVersion) throws {
        try pool.write { db in
            try Self.saveSyncRecordVersion(version, in: db)
        }
    }

    static func saveSyncRecordVersion(_ version: SyncRecordVersion, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO sync_record_versions
                    (record_type, record_id, updated_at, device_id, content_hash, system_fields)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(record_type, record_id) DO UPDATE SET
                    updated_at = excluded.updated_at,
                    device_id = excluded.device_id,
                    content_hash = excluded.content_hash,
                    system_fields = COALESCE(excluded.system_fields, sync_record_versions.system_fields)
                """,
            arguments: [
                version.key.type.rawValue,
                version.key.recordID,
                version.updatedAt,
                version.deviceID,
                version.contentHash,
                version.systemFields,
            ]
        )
    }

    func syncTombstone(for key: SyncRecordKey) throws -> SyncTombstone? {
        try pool.read { db in
            try Self.syncTombstone(for: key, in: db)
        }
    }

    static func syncTombstone(for key: SyncRecordKey, in db: Database) throws -> SyncTombstone? {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT * FROM sync_tombstones WHERE record_type = ? AND record_id = ?",
            arguments: [key.type.rawValue, key.recordID]
        ) else {
            return nil
        }
        return SyncTombstone(
            key: key,
            deletedAt: row["deleted_at"],
            deviceID: row["device_id"]
        )
    }

    static func saveSyncTombstone(_ tombstone: SyncTombstone, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO sync_tombstones (record_type, record_id, deleted_at, device_id)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(record_type, record_id) DO UPDATE SET
                    deleted_at = excluded.deleted_at,
                    device_id = excluded.device_id
                """,
            arguments: [
                tombstone.key.type.rawValue,
                tombstone.key.recordID,
                tombstone.deletedAt,
                tombstone.deviceID,
            ]
        )
    }

    func upsertSyncBlobState(_ record: SyncBlobStateRecord) throws {
        try pool.write { db in
            try Self.upsertSyncBlobState(record, in: db)
        }
    }

    static func upsertSyncBlobState(_ record: SyncBlobStateRecord, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO sync_blob_states
                    (digest, snapshot_id, state, byte_count, updated_at, last_error, is_retryable)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(digest) DO UPDATE SET
                    snapshot_id = COALESCE(excluded.snapshot_id, sync_blob_states.snapshot_id),
                    state = excluded.state,
                    byte_count = excluded.byte_count,
                    updated_at = excluded.updated_at,
                    last_error = excluded.last_error,
                    is_retryable = excluded.is_retryable
                """,
            arguments: [
                record.digest,
                record.snapshotID,
                record.state.rawValue,
                record.byteCount,
                record.updatedAt,
                record.lastError,
                record.isRetryable,
            ]
        )
    }

    func retryableMissingBlobDigests(limit: Int = 64) throws -> [String] {
        try pool.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT digest FROM sync_blob_states
                    WHERE state IN ('missingLocal', 'failed') AND is_retryable = 1
                    ORDER BY updated_at ASC, digest ASC
                    LIMIT ?
                    """,
                arguments: [max(1, limit)]
            )
        }
    }

    static func saveSyncTagAlias(
        aliasTagID: String,
        canonicalTagID: String,
        in db: Database,
        at date: Date = .now
    ) throws {
        guard aliasTagID != canonicalTagID else { return }
        // Collapse transitive aliases that previously pointed to `aliasTagID`.
        try db.execute(
            sql: """
                UPDATE sync_tag_aliases
                SET canonical_tag_id = ?, updated_at = ?
                WHERE canonical_tag_id = ?
                """,
            arguments: [canonicalTagID, date, aliasTagID]
        )
        try db.execute(
            sql: """
                INSERT INTO sync_tag_aliases (alias_tag_id, canonical_tag_id, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(alias_tag_id) DO UPDATE SET
                    canonical_tag_id = excluded.canonical_tag_id,
                    updated_at = excluded.updated_at
                """,
            arguments: [aliasTagID, canonicalTagID, date]
        )
    }

    static func resolveCanonicalTagID(_ tagID: String, in db: Database) throws -> String {
        var current = tagID
        var visited = Set<String>([current])
        while let next = try String.fetchOne(
            db,
            sql: "SELECT canonical_tag_id FROM sync_tag_aliases WHERE alias_tag_id = ?",
            arguments: [current]
        ) {
            if !visited.insert(next).inserted { break }
            current = next
        }
        return current
    }

    func syncBlobState(digest: String) throws -> SyncBlobStateRecord? {
        try pool.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM sync_blob_states WHERE digest = ?",
                arguments: [digest]
            ) else {
                return nil
            }
            return Self.decodeBlobState(row)
        }
    }

    func syncBlobStats() throws -> (pendingCount: Int, syncedCount: Int, syncedBytes: Int64) {
        try pool.read { db in
            let pending = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM sync_blob_states WHERE state IN ('localOnly', 'uploading', 'missingLocal', 'downloading', 'failed')"
            ) ?? 0
            let syncedRow = try Row.fetchOne(
                db,
                sql: "SELECT COUNT(*) AS count, COALESCE(SUM(byte_count), 0) AS bytes FROM sync_blob_states WHERE state IN ('uploaded', 'available')"
            )
            let syncedCount: Int = syncedRow?["count"] ?? 0
            let syncedBytes: Int64 = syncedRow?["bytes"] ?? 0
            return (pending, syncedCount, syncedBytes)
        }
    }

    static func saveDeferredSyncEnvelopeData(
        _ data: Data,
        key: SyncRecordKey,
        in db: Database
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO sync_deferred_records (record_type, record_id, payload_json, received_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(record_type, record_id) DO UPDATE SET
                    payload_json = excluded.payload_json,
                    received_at = excluded.received_at
                """,
            arguments: [key.type.rawValue, key.recordID, data, Date.now]
        )
    }

    func fetchDeferredSyncEnvelopes() throws -> [SyncEnvelope] {
        try pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT record_type, record_id, payload_json FROM sync_deferred_records ORDER BY received_at ASC"
            )
            return try rows.map { row in
                let recordType: String = row["record_type"]
                let recordID: String = row["record_id"]
                let data: Data = row["payload_json"]
                do {
                    return try Self.syncJSONDecoder.decode(SyncEnvelope.self, from: data)
                } catch {
                    let identifier = "\(recordType):\(recordID)"
                    Self.syncLogger.error(
                        "Failed to decode deferred sync envelope \(identifier, privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                    throw LibraryDatabaseError.corruptValue(
                        table: "sync_deferred_records",
                        column: "payload_json",
                        value: identifier
                    )
                }
            }
        }
    }

    func deferredSyncRecordCount() throws -> Int {
        try pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_deferred_records") ?? 0
        }
    }

    // MARK: - Full-Library Initial Backfill

    /// Enqueues all sync-eligible local records (excluding local-only secrets, bookmarks,
    /// derived indexes, capture staging, and agent internals) that do not yet have a matching
    /// synced version hash.
    @discardableResult
    func enqueueAllLocalRecordsForSync() throws -> Int {
        try pool.write { db in
            let now = Date.now
            var enqueued = 0

            func enqueueIfNeeded(_ key: SyncRecordKey) throws {
                let alreadyQueued = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM sync_pending_changes WHERE record_type = ? AND record_id = ?)",
                    arguments: [key.type.rawValue, key.recordID]
                ) ?? false
                if !alreadyQueued {
                    try Self.enqueuePendingSyncChange(in: db, key: key, kind: .upsert, at: now)
                    enqueued += 1
                }
            }

            // 1. Active (non-removed) sources
            let sourceIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM sources WHERE managed_state != 'removed'"
            )
            for id in sourceIDs {
                try enqueueIfNeeded(SyncRecordKey(type: .source, recordID: id))
            }

            // 2. Snapshots belonging to active sources + deduplicated immutable blobs
            let snapshotRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT sn.id, sn.digest, sn.managed_relative_path, sn.byte_count
                    FROM snapshots sn
                    JOIN sources s ON s.id = sn.source_id
                    WHERE s.managed_state != 'removed'
                    """
            )
            var seenDigests = Set<String>()
            for row in snapshotRows {
                let snapshotID: String = row["id"]
                let digest: String = row["digest"]
                let relativePath: String? = row["managed_relative_path"]
                let byteCount: Int64 = row["byte_count"]
                try enqueueIfNeeded(SyncRecordKey(type: .snapshot, recordID: snapshotID))
                if let relativePath, !relativePath.isEmpty, !digest.isEmpty, seenDigests.insert(digest).inserted {
                    let existingState = try String.fetchOne(
                        db,
                        sql: "SELECT state FROM sync_blob_states WHERE digest = ?",
                        arguments: [digest]
                    )
                    if existingState != SyncBlobStateKind.uploaded.rawValue
                        && existingState != SyncBlobStateKind.available.rawValue {
                        try Self.upsertSyncBlobState(
                            SyncBlobStateRecord(
                                digest: digest,
                                snapshotID: snapshotID,
                                state: .localOnly,
                                byteCount: byteCount,
                                updatedAt: now,
                                lastError: nil
                            ),
                            in: db
                        )
                        try enqueueIfNeeded(SyncRecordKey(type: .snapshotBlob, recordID: digest))
                    }
                }
            }

            // 3. Reading spaces
            let spaceIDs = try String.fetchAll(db, sql: "SELECT id FROM reading_spaces")
            for id in spaceIDs {
                try enqueueIfNeeded(SyncRecordKey(type: .readingSpace, recordID: id))
            }

            // 4. Space-source memberships
            let membershipRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT ss.space_id, ss.source_id
                    FROM space_sources ss
                    JOIN sources s ON s.id = ss.source_id
                    WHERE s.managed_state != 'removed'
                    """
            )
            for row in membershipRows {
                let spaceID: String = row["space_id"]
                let sourceID: String = row["source_id"]
                try enqueueIfNeeded(
                    SyncRecordKey(
                        type: .spaceSource,
                        recordID: SyncRecordKey.spaceSourceID(spaceID: spaceID, sourceID: sourceID)
                    )
                )
            }

            // 5. Reading progress
            let progressSpaceIDs = try String.fetchAll(db, sql: "SELECT space_id FROM reading_progress")
            for spaceID in progressSpaceIDs {
                try enqueueIfNeeded(SyncRecordKey(type: .readingProgress, recordID: spaceID))
            }

            // 6. Reading history
            let historyIDs = try String.fetchAll(db, sql: "SELECT id FROM reading_history")
            for id in historyIDs {
                try enqueueIfNeeded(SyncRecordKey(type: .readingHistory, recordID: id))
            }

            // 7. Annotation tags
            let tagIDs = try String.fetchAll(db, sql: "SELECT id FROM annotation_tags")
            for id in tagIDs {
                try enqueueIfNeeded(SyncRecordKey(type: .annotationTag, recordID: id))
            }

            // 8. Annotations
            let annotationIDs = try String.fetchAll(db, sql: "SELECT id FROM annotations")
            for id in annotationIDs {
                try enqueueIfNeeded(SyncRecordKey(type: .annotation, recordID: id))
            }

            // 9. Annotation tag links
            let tagLinkRows = try Row.fetchAll(
                db,
                sql: "SELECT annotation_id, tag_id FROM annotation_tag_links"
            )
            for row in tagLinkRows {
                let annotationID: String = row["annotation_id"]
                let tagID: String = row["tag_id"]
                try enqueueIfNeeded(
                    SyncRecordKey(
                        type: .annotationTagLink,
                        recordID: SyncRecordKey.tagLinkID(annotationID: annotationID, tagID: tagID)
                    )
                )
            }

            // 10. Requeue all retained local tombstones that do not conflict with an active
            //     record enqueued above (preserving pending deletions even after sync metadata reset).
            let tombstoneRows = try Row.fetchAll(
                db,
                sql: "SELECT record_type, record_id FROM sync_tombstones"
            )
            for row in tombstoneRows {
                guard let type = SyncRecordType(rawValue: row["record_type"]) else { continue }
                let recordID: String = row["record_id"]
                let key = SyncRecordKey(type: type, recordID: recordID)
                let alreadyQueuedUpsert = try Bool.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(
                            SELECT 1 FROM sync_pending_changes
                            WHERE record_type = ? AND record_id = ? AND change_kind = 'upsert'
                        )
                        """,
                    arguments: [key.type.rawValue, key.recordID]
                ) ?? false
                if !alreadyQueuedUpsert {
                    try Self.enqueuePendingSyncChange(in: db, key: key, kind: .delete, at: now)
                    enqueued += 1
                }
            }

            return enqueued
        }
    }

    // MARK: - Build Outgoing Sync Envelope From Local Database

    func buildOutgoingSyncEnvelope(
        for key: SyncRecordKey,
        blobProvider: ((SourceSnapshot) throws -> SyncSnapshotBlobPayload)? = nil
    ) throws -> SyncEnvelope? {
        let deviceID = try syncDeviceID()

        if key.type == .snapshotBlob {
            let pendingBlob: (snapshot: SourceSnapshot, systemFields: Data?)? = try pool.read { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT sn.* FROM snapshots sn
                        JOIN sources s ON s.id = sn.source_id
                        WHERE sn.digest = ? AND s.managed_state != 'removed'
                          AND sn.managed_relative_path IS NOT NULL
                        ORDER BY sn.created_at ASC, sn.id ASC
                        LIMIT 1
                        """,
                    arguments: [key.recordID]
                ) else { return nil }
                let snapshot = try Self.decodeSnapshotForSync(row)
                let version = try Self.syncRecordVersion(for: key, in: db)
                return (snapshot, version?.systemFields)
            }
            guard let (snapshot, systemFields) = pendingBlob else { return nil }
            guard let blobProvider else {
                throw SyncError.missingManagedContent("未提供快照打包器：\(snapshot.digest)")
            }
            let blobPayload = try blobProvider(snapshot)
            return SyncEnvelope(
                key: key,
                updatedAt: snapshot.observedAt,
                modifiedByDeviceID: deviceID,
                payload: .snapshotBlob(blobPayload),
                systemFields: systemFields
            )
        }

        return try pool.read { db in
            let version = try Self.syncRecordVersion(for: key, in: db)

            switch key.type {
            case .readingSpace:
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM reading_spaces WHERE id = ?",
                    arguments: [key.recordID]
                ) else { return nil }
                let space = Self.decodeSpaceForSync(row)
                return SyncEnvelope(
                    key: key,
                    updatedAt: space.updatedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .readingSpace(space),
                    systemFields: version?.systemFields
                )

            case .source:
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM sources WHERE id = ? AND managed_state != 'removed'",
                    arguments: [key.recordID]
                ) else { return nil }
                let source = try Self.decodeSourceForSync(row)
                return SyncEnvelope(
                    key: key,
                    updatedAt: source.updatedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .source(source),
                    systemFields: version?.systemFields
                )

            case .snapshot:
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT sn.* FROM snapshots sn
                        JOIN sources s ON s.id = sn.source_id
                        WHERE sn.id = ? AND s.managed_state != 'removed'
                        """,
                    arguments: [key.recordID]
                ) else { return nil }
                let snapshot = try Self.decodeSnapshotForSync(row)
                return SyncEnvelope(
                    key: key,
                    updatedAt: snapshot.observedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .snapshot(snapshot),
                    systemFields: version?.systemFields
                )

            case .snapshotBlob:
                return nil

            case .spaceSource:
                guard let (spaceID, sourceID) = SyncRecordKey.parseSpaceSourceID(key.recordID),
                      let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT ss.* FROM space_sources ss
                            JOIN sources s ON s.id = ss.source_id
                            WHERE ss.space_id = ? AND ss.source_id = ? AND s.managed_state != 'removed'
                            """,
                        arguments: [spaceID, sourceID]
                      ) else { return nil }
                let payload = SyncSpaceSourcePayload(
                    spaceID: row["space_id"],
                    sourceID: row["source_id"],
                    position: row["position"],
                    addedAt: row["added_at"]
                )
                return SyncEnvelope(
                    key: key,
                    updatedAt: payload.addedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .spaceSource(payload),
                    systemFields: version?.systemFields
                )

            case .readingProgress:
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM reading_progress WHERE space_id = ?",
                    arguments: [key.recordID]
                ) else { return nil }
                let payloadData: Data = row["payload_json"]
                let updatedAt: Date = row["updated_at"]
                let progress = try Self.syncJSONDecoder.decode(ReadingProgress.self, from: payloadData)
                let syncedProgress = progress.cloudSyncedProjection()
                return SyncEnvelope(
                    key: key,
                    updatedAt: max(updatedAt, syncedProgress.lastActiveAt),
                    modifiedByDeviceID: deviceID,
                    payload: .readingProgress(
                        SyncReadingProgressPayload(spaceID: key.recordID, progress: syncedProgress)
                    ),
                    systemFields: version?.systemFields
                )

            case .readingHistory:
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM reading_history WHERE id = ?",
                    arguments: [key.recordID]
                ) else { return nil }
                let locatorData: Data? = row["locator_json"]
                let locator = try locatorData.map { try Self.syncJSONDecoder.decode(Locator.self, from: $0) }
                let entry = ReadingHistoryEntry(
                    id: row["id"],
                    spaceID: row["space_id"],
                    sourceID: row["source_id"],
                    snapshotID: row["snapshot_id"],
                    locator: locator,
                    openedAt: row["opened_at"],
                    durationSeconds: row["duration_seconds"]
                )
                return SyncEnvelope(
                    key: key,
                    updatedAt: entry.openedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .readingHistory(entry),
                    systemFields: version?.systemFields
                )

            case .annotation:
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM annotations WHERE id = ?",
                    arguments: [key.recordID]
                ) else { return nil }
                let annotation = try Self.decodeAnnotationForSync(row)
                return SyncEnvelope(
                    key: key,
                    updatedAt: annotation.updatedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .annotation(annotation),
                    systemFields: version?.systemFields
                )

            case .annotationTag:
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM annotation_tags WHERE id = ?",
                    arguments: [key.recordID]
                ) else { return nil }
                let createdAt: Date = row["created_at"]
                let updatedAt: Date = row["updated_at"] ?? createdAt
                let payload = SyncAnnotationTagPayload(
                    id: row["id"],
                    name: row["name"],
                    normalizedName: row["normalized_name"],
                    createdAt: createdAt,
                    updatedAt: updatedAt
                )
                return SyncEnvelope(
                    key: key,
                    updatedAt: payload.updatedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .annotationTag(payload),
                    systemFields: version?.systemFields
                )

            case .annotationTagLink:
                guard let (annotationID, tagID) = SyncRecordKey.parseTagLinkID(key.recordID),
                      try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM annotation_tag_links WHERE annotation_id = ? AND tag_id = ?)",
                        arguments: [annotationID, tagID]
                      ) == true else { return nil }
                let annotationUpdatedAt: Date = try Date.fetchOne(
                    db,
                    sql: "SELECT updated_at FROM annotations WHERE id = ?",
                    arguments: [annotationID]
                ) ?? .now
                return SyncEnvelope(
                    key: key,
                    updatedAt: annotationUpdatedAt,
                    modifiedByDeviceID: deviceID,
                    payload: .annotationTagLink(
                        SyncAnnotationTagLinkPayload(annotationID: annotationID, tagID: tagID)
                    ),
                    systemFields: version?.systemFields
                )
            }
        }
    }

    // MARK: - Private Decoders

    static var syncJSONEncoder: JSONEncoder {
        SyncDateCoding.makeEncoder()
    }

    static var syncJSONDecoder: JSONDecoder {
        SyncDateCoding.makeDecoder()
    }

    private static func decodePendingSyncChange(_ row: Row) -> SyncPendingChange? {
        guard let type = SyncRecordType(rawValue: row["record_type"]),
              let kind = SyncChangeKind(rawValue: row["change_kind"]) else {
            return nil
        }
        return SyncPendingChange(
            key: SyncRecordKey(type: type, recordID: row["record_id"]),
            changeKind: kind,
            enqueuedAt: row["enqueued_at"],
            mutationToken: row["mutation_token"],
            retryCount: row["retry_count"],
            lastError: row["last_error"]
        )
    }

    private static func decodeBlobState(_ row: Row) -> SyncBlobStateRecord? {
        guard let state = SyncBlobStateKind(rawValue: row["state"]) else {
            return nil
        }
        let rawRetryable: Int? = row["is_retryable"]
        return SyncBlobStateRecord(
            digest: row["digest"],
            snapshotID: row["snapshot_id"],
            state: state,
            byteCount: row["byte_count"],
            updatedAt: row["updated_at"],
            lastError: row["last_error"],
            isRetryable: (rawRetryable ?? 1) != 0
        )
    }

    static func decodeSpaceForSync(_ row: Row) -> ReadingSpace {
        let rawState: String? = row["organization_state"]
        return ReadingSpace(
            id: row["id"],
            title: row["title"],
            isFavorite: (row["is_favorite"] as Int) != 0,
            createdAt: row["created_at"],
            updatedAt: row["updated_at"],
            lastOpenedAt: row["last_opened_at"],
            organizationState: rawState.flatMap(SpaceOrganizationState.init(rawValue:)) ?? .reading
        )
    }

    static func decodeSourceForSync(_ row: Row) throws -> Source {
        let rawOriginKind: String = row["origin_kind"]
        let rawManagedState: String = row["managed_state"]
        guard let originKind = SourceOriginKind(rawValue: rawOriginKind) else {
            throw LibraryDatabaseError.corruptValue(table: "sources", column: "origin_kind", value: rawOriginKind)
        }
        guard let managedState = SourceManagedState(rawValue: rawManagedState) else {
            throw LibraryDatabaseError.corruptValue(table: "sources", column: "managed_state", value: rawManagedState)
        }
        let originURLString: String? = row["origin_url"]
        return Source(
            id: row["id"],
            displayName: row["display_name"],
            originKind: originKind,
            originURL: originURLString.flatMap(URL.init(string:)),
            managedState: managedState,
            latestSnapshotID: row["latest_snapshot_id"],
            failureReason: row["failure_reason"],
            isFavorite: (row["is_favorite"] as Int) != 0,
            createdAt: row["created_at"],
            updatedAt: row["updated_at"]
        )
    }

    static func decodeSnapshotForSync(_ row: Row) throws -> SourceSnapshot {
        let rawRevisionKind: String = row["revision_kind"]
        guard let revisionKind = SourceRevisionKind(rawValue: rawRevisionKind) else {
            throw LibraryDatabaseError.corruptValue(table: "snapshots", column: "revision_kind", value: rawRevisionKind)
        }
        let originURLString: String? = row["origin_url"]
        return SourceSnapshot(
            id: row["id"],
            sourceID: row["source_id"],
            revision: row["revision"],
            revisionKind: revisionKind,
            digest: row["digest"],
            observedAt: row["created_at"],
            origin: originURLString.flatMap(URL.init(string:)),
            managedRelativePath: row["managed_relative_path"],
            byteCount: row["byte_count"]
        )
    }

    static func decodeAnnotationForSync(_ row: Row) throws -> Annotation {
        let rawKind: String = row["kind"]
        let rawAnchorState: String = row["anchor_state"]
        guard let kind = AnnotationKind(rawValue: rawKind) else {
            throw LibraryDatabaseError.corruptValue(table: "annotations", column: "kind", value: rawKind)
        }
        guard let anchorState = AnnotationAnchorState(rawValue: rawAnchorState) else {
            throw LibraryDatabaseError.corruptValue(table: "annotations", column: "anchor_state", value: rawAnchorState)
        }
        let locatorData: Data = row["locator_json"]
        let locator = try syncJSONDecoder.decode(Locator.self, from: locatorData)
        return Annotation(
            id: row["id"],
            spaceID: row["space_id"],
            sourceID: row["source_id"],
            snapshotID: row["snapshot_id"],
            kind: kind,
            locator: locator,
            anchorState: anchorState,
            selectedText: row["selected_text"],
            note: row["note"],
            color: row["color"],
            createdAt: row["created_at"],
            updatedAt: row["updated_at"]
        )
    }

    // MARK: - Maintenance & Garbage Collection

    @discardableResult
    func pruneAgedSyncTombstones(olderThan cutoff: Date) throws -> Int {
        try pool.write { db in
            try db.execute(
                sql: """
                    DELETE FROM sync_tombstones
                    WHERE deleted_at < ?
                      AND NOT EXISTS (
                          SELECT 1 FROM sync_pending_changes p
                          WHERE p.record_type = sync_tombstones.record_type
                            AND p.record_id = sync_tombstones.record_id
                      )
                    """,
                arguments: [cutoff]
            )
            return db.changesCount
        }
    }

    /// Returns every content-addressed 64-hex container digest still referenced by
    /// snapshots or CloudKit blob sync metadata so startup GC never deletes live data.
    func protectedManagedContentDigests() throws -> Set<String> {
        try pool.read { db in
            var digests = Set<String>()
            for digest in try String.fetchAll(db, sql: "SELECT digest FROM snapshots") {
                digests.insert(digest.lowercased())
            }
            for relativePath in try String.fetchAll(
                db,
                sql: "SELECT managed_relative_path FROM snapshots WHERE managed_relative_path IS NOT NULL"
            ) {
                let components = relativePath.split(separator: "/").map(String.init)
                if components.count >= 3,
                   components[0] == "Sources",
                   components[1].count == 2,
                   components[2].count == 64 {
                    digests.insert(components[2].lowercased())
                }
            }
            for digest in try String.fetchAll(db, sql: "SELECT digest FROM sync_blob_states") {
                digests.insert(digest.lowercased())
            }
            return digests
        }
    }
}
