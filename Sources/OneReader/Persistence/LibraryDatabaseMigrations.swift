import Foundation
import GRDB

extension LibraryDatabase {
    func migrationManifest(
        kind: String
    ) throws -> [(source: String, destination: String?, detailJSON: Data)] {
        try pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT source_path, destination_path, detail_json
                    FROM migration_manifest
                    WHERE kind = ?
                    ORDER BY migrated_at
                    """,
                arguments: [kind]
            )
            return rows.map { row in
                let source: String = row["source_path"]
                let destination: String? = row["destination_path"]
                let detailJSON: Data = row["detail_json"]
                return (source, destination, detailJSON)
            }
        }
    }

    static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        registerMigrations(&migrator)
        migrator.registerMigration("v10-complete-text-search-index") { db in
            // Search is derived state. Never rewrite source versions, evidence,
            // annotations, or progress to repair a heading-only projection.
            try db.execute(sql: """
                DELETE FROM search_document_fts;
                DELETE FROM search_documents;
                DELETE FROM observation_index_staging;
                DELETE FROM observation_index_runs;
                UPDATE library_metadata SET value = '10' WHERE key = 'database_schema';
                """)
        }
        registerCaptureInboxMigration(&migrator)
        registerNotesMigration(&migrator)
        registerTranslationMigration(&migrator)
        registerOCRMigration(&migrator)
        registerCloudSyncMigration(&migrator)
        registerOCRForeignKeyCascadeMigration(&migrator)
        registerIndexHygieneAndNotesFTSMigration(&migrator)
        return migrator
    }

    private static func registerIndexHygieneAndNotesFTSMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v17-index-hygiene-and-notes-fts") { db in
            try db.execute(sql: """
                DROP INDEX IF EXISTS agent_events_run_sequence;
                DROP INDEX IF EXISTS agent_context_snapshots_run_sequence;
                DROP INDEX IF EXISTS agent_model_call_metrics_run_round;

                CREATE INDEX IF NOT EXISTS space_sources_by_source
                    ON space_sources(source_id, space_id);
                CREATE INDEX IF NOT EXISTS adapter_plans_by_snapshot
                    ON adapter_plans(snapshot_id, created_at DESC);
                CREATE INDEX IF NOT EXISTS adapter_plans_by_source
                    ON adapter_plans(source_id);
                CREATE INDEX IF NOT EXISTS reading_graphs_by_space
                    ON reading_graphs(space_id, created_at DESC);
                CREATE INDEX IF NOT EXISTS reading_plans_by_space
                    ON reading_plans(space_id, graph_version);
                CREATE INDEX IF NOT EXISTS reading_plans_by_graph
                    ON reading_plans(graph_id);
                CREATE INDEX IF NOT EXISTS annotations_by_snapshot
                    ON annotations(snapshot_id);
                CREATE INDEX IF NOT EXISTS reading_history_by_space_opened
                    ON reading_history(space_id, opened_at DESC);
                CREATE INDEX IF NOT EXISTS reading_history_by_source
                    ON reading_history(source_id);
                CREATE INDEX IF NOT EXISTS reading_history_by_snapshot
                    ON reading_history(snapshot_id);
                CREATE INDEX IF NOT EXISTS agent_artifacts_by_run
                    ON agent_artifacts(run_id);

                DROP TRIGGER IF EXISTS notes_annotation_insert;
                DROP TRIGGER IF EXISTS notes_annotation_update;
                DROP TRIGGER IF EXISTS notes_annotation_delete;
                DROP TABLE IF EXISTS annotation_note_search;
                CREATE VIRTUAL TABLE annotation_note_search USING fts5(
                    annotation_id UNINDEXED,
                    excerpt,
                    note,
                    tokenize = 'trigram'
                );
                INSERT INTO annotation_note_search(annotation_id, excerpt, note)
                    SELECT id, coalesce(selected_text, ''), coalesce(note, '') FROM annotations;
                CREATE TRIGGER notes_annotation_insert AFTER INSERT ON annotations BEGIN
                    INSERT INTO annotation_note_search(annotation_id, excerpt, note)
                        VALUES (new.id, coalesce(new.selected_text, ''), coalesce(new.note, ''));
                END;
                CREATE TRIGGER notes_annotation_update AFTER UPDATE ON annotations BEGIN
                    DELETE FROM annotation_note_search WHERE annotation_id = old.id;
                    INSERT INTO annotation_note_search(annotation_id, excerpt, note)
                        VALUES (new.id, coalesce(new.selected_text, ''), coalesce(new.note, ''));
                END;
                CREATE TRIGGER notes_annotation_delete AFTER DELETE ON annotations BEGIN
                    DELETE FROM annotation_note_search WHERE annotation_id = old.id;
                END;

                UPDATE library_metadata SET value = '17' WHERE key = 'database_schema';
                """)
        }
    }

    private static func registerMigrations(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1-library") { db in
            try db.execute(sql: """
                CREATE TABLE library_metadata (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                );

                CREATE TABLE sources (
                    id TEXT PRIMARY KEY NOT NULL,
                    display_name TEXT NOT NULL,
                    origin_kind TEXT NOT NULL,
                    origin_url TEXT,
                    managed_state TEXT NOT NULL,
                    latest_snapshot_id TEXT,
                    failure_reason TEXT,
                    is_favorite INTEGER NOT NULL DEFAULT 0,
                    created_at DATETIME NOT NULL,
                    updated_at DATETIME NOT NULL
                );

                CREATE TABLE snapshots (
                    id TEXT PRIMARY KEY NOT NULL,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    revision_kind TEXT NOT NULL,
                    revision TEXT NOT NULL,
                    digest TEXT NOT NULL,
                    origin_url TEXT,
                    managed_relative_path TEXT,
                    byte_count INTEGER NOT NULL,
                    created_at DATETIME NOT NULL
                );
                CREATE INDEX snapshots_source_created ON snapshots(source_id, created_at DESC);
                CREATE INDEX snapshots_digest ON snapshots(digest);

                CREATE TABLE reading_spaces (
                    id TEXT PRIMARY KEY NOT NULL,
                    title TEXT NOT NULL,
                    is_favorite INTEGER NOT NULL DEFAULT 0,
                    created_at DATETIME NOT NULL,
                    updated_at DATETIME NOT NULL,
                    last_opened_at DATETIME
                );

                CREATE TABLE space_sources (
                    space_id TEXT NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    position INTEGER NOT NULL,
                    added_at DATETIME NOT NULL,
                    PRIMARY KEY (space_id, source_id)
                );

                CREATE TABLE adapter_plans (
                    id TEXT PRIMARY KEY NOT NULL,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    snapshot_id TEXT NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
                    schema_version INTEGER NOT NULL,
                    payload_json BLOB NOT NULL,
                    confidence DOUBLE NOT NULL,
                    is_user_override INTEGER NOT NULL,
                    created_at DATETIME NOT NULL
                );

                CREATE TABLE observations (
                    id TEXT PRIMARY KEY NOT NULL,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    snapshot_id TEXT NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
                    adapter_id TEXT NOT NULL,
                    locator_json BLOB NOT NULL,
                    media_type TEXT NOT NULL,
                    title TEXT,
                    body TEXT,
                    content_reference TEXT,
                    digest TEXT NOT NULL,
                    truncated INTEGER NOT NULL,
                    created_at DATETIME NOT NULL
                );
                CREATE INDEX observations_snapshot ON observations(snapshot_id, adapter_id);

                CREATE VIRTUAL TABLE observation_fts USING fts5(
                    observation_id UNINDEXED,
                    source_id UNINDEXED,
                    snapshot_id UNINDEXED,
                    title,
                    body,
                    tokenize='unicode61 remove_diacritics 2'
                );

                CREATE TABLE reading_graphs (
                    id TEXT PRIMARY KEY NOT NULL,
                    space_id TEXT NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    version TEXT NOT NULL,
                    payload_json BLOB NOT NULL,
                    created_at DATETIME NOT NULL
                );

                CREATE TABLE reading_plans (
                    id TEXT PRIMARY KEY NOT NULL,
                    space_id TEXT NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    graph_id TEXT NOT NULL REFERENCES reading_graphs(id) ON DELETE CASCADE,
                    graph_version TEXT NOT NULL,
                    goal TEXT NOT NULL,
                    payload_json BLOB NOT NULL,
                    is_frozen INTEGER NOT NULL DEFAULT 1,
                    created_at DATETIME NOT NULL
                );

                CREATE TABLE annotations (
                    id TEXT PRIMARY KEY NOT NULL,
                    space_id TEXT NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    snapshot_id TEXT NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    locator_json BLOB NOT NULL,
                    anchor_state TEXT NOT NULL,
                    selected_text TEXT,
                    note TEXT,
                    color TEXT,
                    created_at DATETIME NOT NULL,
                    updated_at DATETIME NOT NULL
                );

                CREATE TABLE reading_progress (
                    space_id TEXT PRIMARY KEY NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    schema_version INTEGER NOT NULL,
                    payload_json BLOB NOT NULL,
                    updated_at DATETIME NOT NULL
                );

                CREATE TABLE reading_history (
                    id TEXT PRIMARY KEY NOT NULL,
                    space_id TEXT NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    source_id TEXT REFERENCES sources(id) ON DELETE SET NULL,
                    snapshot_id TEXT REFERENCES snapshots(id) ON DELETE SET NULL,
                    locator_json BLOB,
                    opened_at DATETIME NOT NULL,
                    duration_seconds DOUBLE NOT NULL DEFAULT 0
                );

                CREATE TABLE provider_profiles (
                    id TEXT PRIMARY KEY NOT NULL,
                    display_name TEXT NOT NULL,
                    provider_kind TEXT NOT NULL,
                    endpoint TEXT,
                    model_id TEXT NOT NULL,
                    keychain_reference TEXT,
                    is_default INTEGER NOT NULL DEFAULT 0,
                    created_at DATETIME NOT NULL,
                    updated_at DATETIME NOT NULL
                );

                CREATE TABLE agent_runs (
                    id TEXT PRIMARY KEY NOT NULL,
                    space_id TEXT NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    task TEXT NOT NULL,
                    generation INTEGER NOT NULL,
                    state TEXT NOT NULL,
                    provider_profile_id TEXT REFERENCES provider_profiles(id) ON DELETE SET NULL,
                    created_at DATETIME NOT NULL,
                    started_at DATETIME,
                    finished_at DATETIME,
                    error_category TEXT
                );

                CREATE TABLE agent_events (
                    id TEXT PRIMARY KEY NOT NULL,
                    run_id TEXT NOT NULL REFERENCES agent_runs(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL,
                    kind TEXT NOT NULL,
                    phase TEXT NOT NULL,
                    message TEXT NOT NULL,
                    metadata_json BLOB NOT NULL,
                    created_at DATETIME NOT NULL,
                    UNIQUE(run_id, sequence)
                );

                CREATE TABLE agent_artifacts (
                    id TEXT PRIMARY KEY NOT NULL,
                    run_id TEXT NOT NULL REFERENCES agent_runs(id) ON DELETE CASCADE,
                    digest TEXT NOT NULL,
                    media_type TEXT NOT NULL,
                    relative_path TEXT NOT NULL,
                    byte_count INTEGER NOT NULL,
                    summary TEXT NOT NULL,
                    created_at DATETIME NOT NULL
                );

                CREATE TABLE migration_manifest (
                    id TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    source_path TEXT NOT NULL,
                    destination_path TEXT,
                    detail_json BLOB NOT NULL,
                    migrated_at DATETIME NOT NULL
                );

                INSERT INTO library_metadata(key, value) VALUES
                    ('database_schema', '1'),
                    ('adapter_schema', '1'),
                    ('agent_runtime_schema', '1');
                """)
        }

        migrator.registerMigration("v2-agent-runtime") { db in
            try db.execute(sql: """
                ALTER TABLE provider_profiles ADD COLUMN context_window INTEGER;
                ALTER TABLE provider_profiles ADD COLUMN timeout_seconds DOUBLE NOT NULL DEFAULT 120;
                ALTER TABLE provider_profiles ADD COLUMN capabilities_json BLOB NOT NULL DEFAULT X'5B5D';
                ALTER TABLE provider_profiles ADD COLUMN last_tested_at DATETIME;
                ALTER TABLE provider_profiles ADD COLUMN last_test_succeeded INTEGER;

                ALTER TABLE agent_runs ADD COLUMN request_json BLOB;
                ALTER TABLE agent_runs ADD COLUMN resumed_from_run_id TEXT REFERENCES agent_runs(id) ON DELETE SET NULL;

                CREATE TABLE space_provider_overrides (
                    space_id TEXT PRIMARY KEY NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    provider_profile_id TEXT NOT NULL REFERENCES provider_profiles(id) ON DELETE CASCADE,
                    updated_at DATETIME NOT NULL
                );

                CREATE TABLE remote_provider_disclosures (
                    space_id TEXT NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    provider_profile_id TEXT NOT NULL REFERENCES provider_profiles(id) ON DELETE CASCADE,
                    acknowledged_at DATETIME NOT NULL,
                    PRIMARY KEY (space_id, provider_profile_id)
                );

                CREATE TABLE agent_transcript_entries (
                    id TEXT PRIMARY KEY NOT NULL,
                    run_id TEXT NOT NULL REFERENCES agent_runs(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL,
                    role TEXT NOT NULL,
                    content BLOB NOT NULL,
                    created_at DATETIME NOT NULL,
                    UNIQUE(run_id, sequence)
                );

                CREATE TABLE reading_agent_sessions (
                    space_id TEXT PRIMARY KEY NOT NULL REFERENCES reading_spaces(id) ON DELETE CASCADE,
                    provider_profile_id TEXT REFERENCES provider_profiles(id) ON DELETE SET NULL,
                    generation INTEGER NOT NULL DEFAULT 0,
                    transcript_json BLOB,
                    projection_json BLOB,
                    updated_at DATETIME NOT NULL
                );

                CREATE INDEX agent_runs_space_created
                    ON agent_runs(space_id, created_at DESC);
                CREATE INDEX agent_events_run_sequence
                    ON agent_events(run_id, sequence);

                UPDATE library_metadata SET value = '2' WHERE key = 'database_schema';
                UPDATE library_metadata SET value = '2' WHERE key = 'agent_runtime_schema';
                """)
        }

        migrator.registerMigration("v3-agent-output") { db in
            try db.execute(sql: """
                CREATE TABLE agent_outputs (
                    run_id TEXT PRIMARY KEY NOT NULL REFERENCES agent_runs(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    payload_json BLOB NOT NULL,
                    disposition TEXT NOT NULL,
                    created_at DATETIME NOT NULL
                );

                UPDATE library_metadata SET value = '3' WHERE key = 'database_schema';
                UPDATE library_metadata SET value = '2' WHERE key = 'agent_runtime_schema';
                """)
        }

        migrator.registerMigration("v4-agent-runtime-cas") { db in
            try db.execute(sql: """
                ALTER TABLE remote_provider_disclosures
                    ADD COLUMN destination_identity TEXT NOT NULL DEFAULT '';

                CREATE UNIQUE INDEX agent_runs_one_resumed_child
                    ON agent_runs(resumed_from_run_id)
                    WHERE resumed_from_run_id IS NOT NULL;

                UPDATE library_metadata SET value = '4' WHERE key = 'database_schema';
                UPDATE library_metadata SET value = '3' WHERE key = 'agent_runtime_schema';
                """)
        }

        migrator.registerMigration("v5-agent-runtime-audit") { db in
            try db.execute(sql: """
                ALTER TABLE agent_runs ADD COLUMN provider_destination_identity TEXT;
                ALTER TABLE agent_runs ADD COLUMN provider_revision_identity TEXT;

                CREATE TABLE agent_context_snapshots (
                    id TEXT PRIMARY KEY NOT NULL,
                    run_id TEXT NOT NULL REFERENCES agent_runs(id) ON DELETE CASCADE,
                    sequence INTEGER NOT NULL,
                    full_transcript_json BLOB NOT NULL,
                    projected_transcript_json BLOB NOT NULL,
                    projection_audit_json BLOB NOT NULL,
                    created_at DATETIME NOT NULL,
                    UNIQUE(run_id, sequence)
                );

                CREATE TABLE agent_model_call_metrics (
                    id TEXT PRIMARY KEY NOT NULL,
                    run_id TEXT NOT NULL REFERENCES agent_runs(id) ON DELETE CASCADE,
                    round INTEGER NOT NULL,
                    kind TEXT NOT NULL,
                    input_bytes INTEGER NOT NULL,
                    output_bytes INTEGER NOT NULL,
                    input_token_upper_bound INTEGER NOT NULL,
                    output_token_upper_bound INTEGER NOT NULL,
                    duration_milliseconds INTEGER NOT NULL,
                    created_at DATETIME NOT NULL,
                    UNIQUE(run_id, round)
                );

                CREATE INDEX agent_context_snapshots_run_sequence
                    ON agent_context_snapshots(run_id, sequence);
                CREATE INDEX agent_model_call_metrics_run_round
                    ON agent_model_call_metrics(run_id, round);

                UPDATE library_metadata SET value = '5' WHERE key = 'database_schema';
                UPDATE library_metadata SET value = '4' WHERE key = 'agent_runtime_schema';
                """)
        }

        migrator.registerMigration("v6-agent-failure-audit") { db in
            try db.execute(sql: """
                ALTER TABLE agent_transcript_entries
                    ADD COLUMN disposition TEXT NOT NULL DEFAULT 'complete';
                ALTER TABLE agent_model_call_metrics
                    ADD COLUMN outcome TEXT NOT NULL DEFAULT 'succeeded';

                UPDATE library_metadata SET value = '6' WHERE key = 'database_schema';
                UPDATE library_metadata SET value = '5' WHERE key = 'agent_runtime_schema';
                """)
        }

        migrator.registerMigration("v7-atomic-observation-index") { db in
            try db.execute(sql: """
                CREATE TABLE observation_index_runs (
                    snapshot_id TEXT PRIMARY KEY NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
                    plan_id TEXT NOT NULL REFERENCES adapter_plans(id) ON DELETE CASCADE,
                    generation_id TEXT NOT NULL,
                    state TEXT NOT NULL,
                    observation_count INTEGER NOT NULL DEFAULT 0,
                    started_at DATETIME NOT NULL,
                    completed_at DATETIME,
                    error_category TEXT
                );

                CREATE TABLE observation_index_staging (
                    generation_id TEXT NOT NULL,
                    observation_id TEXT NOT NULL,
                    source_id TEXT NOT NULL,
                    snapshot_id TEXT NOT NULL,
                    adapter_id TEXT NOT NULL,
                    locator_json BLOB NOT NULL,
                    media_type TEXT NOT NULL,
                    title TEXT,
                    body TEXT,
                    content_reference TEXT,
                    digest TEXT NOT NULL,
                    truncated INTEGER NOT NULL,
                    created_at DATETIME NOT NULL,
                    PRIMARY KEY (generation_id, observation_id)
                );
                CREATE INDEX observation_index_staging_snapshot
                    ON observation_index_staging(snapshot_id, generation_id);

                UPDATE library_metadata SET value = '7' WHERE key = 'database_schema';
                """)
        }

        migrator.registerMigration("v8-source-access-bookmarks") { db in
            try db.execute(sql: """
                CREATE TABLE source_access_bookmarks (
                    source_id TEXT PRIMARY KEY NOT NULL
                        REFERENCES sources(id) ON DELETE CASCADE,
                    bookmark_data BLOB NOT NULL,
                    updated_at DATETIME NOT NULL
                );

                UPDATE library_metadata SET value = '8' WHERE key = 'database_schema';
                """)
        }

        migrator.registerMigration("v9-plan-bound-search-projection") { db in
            try db.execute(sql: """
                CREATE TABLE active_adapter_plans (
                    snapshot_id TEXT PRIMARY KEY NOT NULL
                        REFERENCES snapshots(id) ON DELETE CASCADE,
                    plan_id TEXT NOT NULL UNIQUE
                        REFERENCES adapter_plans(id) ON DELETE CASCADE,
                    updated_at DATETIME NOT NULL
                );

                INSERT INTO active_adapter_plans (snapshot_id, plan_id, updated_at)
                SELECT snapshot_id, id, created_at
                FROM (
                    SELECT snapshot_id, id, created_at,
                           ROW_NUMBER() OVER (
                               PARTITION BY snapshot_id
                               ORDER BY is_user_override DESC, created_at DESC, id DESC
                           ) AS rank
                    FROM adapter_plans
                )
                WHERE rank = 1;

                ALTER TABLE observation_index_runs
                    RENAME TO observation_index_runs_v7;
                CREATE TABLE observation_index_runs (
                    snapshot_id TEXT NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
                    plan_id TEXT NOT NULL REFERENCES adapter_plans(id) ON DELETE CASCADE,
                    generation_id TEXT NOT NULL UNIQUE,
                    state TEXT NOT NULL,
                    observation_count INTEGER NOT NULL DEFAULT 0,
                    started_at DATETIME NOT NULL,
                    completed_at DATETIME,
                    error_category TEXT,
                    PRIMARY KEY (snapshot_id, plan_id)
                );
                DROP TABLE observation_index_runs_v7;
                DELETE FROM observation_index_staging;

                CREATE TABLE search_documents (
                    document_key TEXT PRIMARY KEY NOT NULL,
                    plan_id TEXT NOT NULL REFERENCES adapter_plans(id) ON DELETE CASCADE,
                    observation_id TEXT NOT NULL,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    snapshot_id TEXT NOT NULL REFERENCES snapshots(id) ON DELETE CASCADE,
                    adapter_id TEXT NOT NULL,
                    locator_json BLOB NOT NULL,
                    media_type TEXT NOT NULL,
                    title TEXT,
                    body TEXT,
                    content_reference TEXT,
                    digest TEXT NOT NULL,
                    truncated INTEGER NOT NULL,
                    created_at DATETIME NOT NULL,
                    UNIQUE (plan_id, observation_id)
                );
                CREATE INDEX search_documents_snapshot_plan
                    ON search_documents(snapshot_id, plan_id, adapter_id);
                CREATE VIRTUAL TABLE search_document_fts USING fts5(
                    document_key UNINDEXED,
                    plan_id UNINDEXED,
                    source_id UNINDEXED,
                    snapshot_id UNINDEXED,
                    title,
                    body,
                    tokenize = 'unicode61 remove_diacritics 2'
                );

                DROP TABLE observation_fts;

                UPDATE library_metadata SET value = '9' WHERE key = 'database_schema';
                """)
        }
    }
}

enum LegacyProgressMigration {
    static let kind = "legacy-progress-v1"

    static func backUpIfNeeded(
        layout: ApplicationSupportLayout,
        pool: DatabasePool,
        fileManager: FileManager = .default
    ) throws {
        guard fileManager.fileExists(atPath: layout.legacyProgressURL.path) else {
            return
        }

        let alreadyMigrated = try pool.read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM migration_manifest WHERE kind = ?)",
                arguments: [kind]
            ) ?? false
        }
        guard !alreadyMigrated else { return }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: .now)
        var destination = layout.legacyURL
            .appendingPathComponent("progress-v1-\(timestamp).json", isDirectory: false)
        if fileManager.fileExists(atPath: destination.path) {
            destination = layout.legacyURL.appendingPathComponent(
                "progress-v1-\(timestamp)-\(UUID().uuidString.lowercased()).json",
                isDirectory: false
            )
        }

        try fileManager.moveItem(at: layout.legacyProgressURL, to: destination)
        do {
            let detail = try JSONSerialization.data(
                withJSONObject: [
                    "boundToNewObjects": false,
                    "reason": "Legacy graph identity is not compatible with Library v2",
                ],
                options: [.sortedKeys]
            )
            try pool.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO migration_manifest
                            (id, kind, source_path, destination_path, detail_json, migrated_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        UUID().uuidString.lowercased(),
                        kind,
                        "progress-v1.json",
                        try layout.relativePath(for: destination),
                        detail,
                        Date.now,
                    ]
                )
            }
        } catch {
            try? fileManager.moveItem(at: destination, to: layout.legacyProgressURL)
            throw error
        }
    }
}
