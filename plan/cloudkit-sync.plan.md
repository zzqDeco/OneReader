# Native CloudKit Cross-Device Sync (v0.5.0 Direction A)

Status: Active — Branch `feature/cloudkit-sync` from `dev` (`f5535f5`).

## Goal

Deliver full-library, local-first cross-device synchronization between macOS and
iPhone/iPad using Apple's native `CloudKit` (`CKSyncEngine`, private database
custom zone `OneReaderLibraryZone`, silent push notifications, and
content-addressed `CKAsset` snapshot blobs), with automatic foreground/edit sync,
manual "立即同步" control, deterministic conflict resolution, and safe
entitlement-gated degradation on ad-hoc macOS or Personal Team iOS builds.

## Product & Security Invariants

1. **Local-first & zero mandatory account**: Core reading remains 100% offline
   without an iCloud account or AI API key. CloudKit sync is an opt-in
   replication layer over local GRDB (`Library.sqlite`) and managed immutable
   content. Signing out of iCloud or disabling sync never deletes local data.
2. **Untrusted remote payload boundary**: Every incoming `CKRecord` and `CKAsset`
   is validated before writing to SQLite or `ManagedLibrary`:
   - Schema version, entity IDs, JSON decoding, and Locator invariants
     (`sourceID`, `snapshotID`, `adapterID`, `schemaVersion == 1`).
   - Positional `Locator` updates never silently cross `snapshotID` boundaries.
   - Snapshot `CKAsset` archives unpack into `.Staging/` with strict path
     normalization (rejecting `..`, absolute paths, symlinks, archive bombs) and
     must match the declared SHA-256 or sorted directory-tree `digest` before
     committing into content-addressed storage.
3. **Strict local-only exclusion list** (never uploaded to CloudKit):
   - `provider_profiles` and Keychain API secrets
   - `remote_provider_disclosures`, `space_provider_overrides`
   - `source_access_bookmarks` (OS-specific security-scoped bookmarks)
   - `agent_runs`, `agent_events`, `agent_artifacts`, `agent_transcript_entries`,
     `agent_context_snapshots`, `agent_model_call_metrics`, `agent_outputs`,
     `reading_agent_sessions`
   - `capture_jobs`, `migration_manifest`, `Derived/`, `Artifacts/`, `Legacy/`,
     `.Staging/`, `.RemovalRecovery/`, `Capture/`
   - `observations`, `observation_fts`, `search_documents`,
     `search_documents_fts`, `observation_index_runs`,
     `observation_index_staging`, `adapter_plans`, `active_adapter_plans`
     (receiving devices automatically rebuild deterministic adapter plans and
     v10 FTS search projections locally after materializing synced snapshots).
4. **Entitlement-safe runtime gating**: Never instantiate `CKContainer` unless
   the running binary carries valid `com.apple.developer.icloud-services` and
   `com.apple.developer.icloud-container-identifiers` entitlements (preventing
   AMFI / `NSInternalInconsistencyException` crashes in ad-hoc CI Developer
   Preview or Personal Team builds). Dedicated CloudKit entitlements plists and
   build settings allow immediate paid-team activation without breaking ad-hoc
   macOS packaging or Personal Team device tests.

## Schema & Data Model (Database Schema v15)

Migration `v15-cloudkit-sync` adds:
- `sync_metadata(key PRIMARY KEY, value BLOB)`: device UUID, sync enabled flag,
  opaque `CKSyncEngine.State.Serialization`, last sync timestamps, error summary.
- `sync_record_versions(record_type, record_id, updated_at, device_id, content_hash, system_fields)`:
  archived `CKRecord` system fields (`recordChangeTag`) plus deterministic LWW
  metadata `(updated_at, device_id)` and content digest to avoid echo loops.
- `sync_pending_changes(record_type, record_id, change_kind, enqueued_at, retry_count, last_error)`:
  durable transactional outbox written inside the same GRDB transactions as
  local mutations, plus initial full-library backfill on first enable.
- `sync_tombstones(record_type, record_id, deleted_at, device_id)`:
  deletion tombstones preventing stale offline edits from resurrecting deleted
  Spaces, Sources, SpaceMemberships, Annotations, Tags, or TagLinks.
- `sync_blob_states(digest PRIMARY KEY, snapshot_id, state, byte_count, updated_at, last_error)`:
  SHA-256 deduplicated tracking of immutable Snapshot `CKAsset` uploads/downloads.
- `sync_deferred_records(record_type, record_id, payload_json, received_at)`:
  buffers child records arriving before their parent `Source`/`Snapshot`/`Space`
  across CloudKit fetch batches and drains them once dependencies materialize.

Updates `library_metadata.database_schema = '15'` and
`Resources/ReleaseMetadata.plist` `DatabaseSchemaVersion = 15`.

## Synced Record Types (`OneReaderLibraryZone`)

1. `ORReadingSpace` (`space:<id>`)
2. `ORSource` (`source:<id>`)
3. `ORSnapshot` (`snapshot:<id>`)
4. `ORSnapshotBlob` (`blob:<digest>` — SHA-256 deduplicated `CKAsset`)
5. `ORSpaceSource` (`spaceSource:<spaceID>::<sourceID>`)
6. `ORReadingProgress` (`progress:<spaceID>` — field-level per-source & per-unit merge)
7. `ORReadingHistory` (`history:<id>`)
8. `ORAnnotation` (`annotation:<id>`)
9. `ORAnnotationTag` (`tag:<id>` — `normalized_name` offline-collision deduplication)
10. `ORAnnotationTagLink` (`tagLink:<annotationID>::<tagID>`)

## Merge & Conflict Policy

- **Spaces / Sources / SpaceMemberships**: Deterministic LWW by
  `(updatedAt, modifiedByDeviceID)` bounded by `sync_tombstones` (a delete newer
  than an edit wins).
- **ReadingProgress**: Never overwrites the entire Space JSON wholesale; merges
  `sourcePositions` per `sourceID` (keeping the newer `updatedAt` with valid
  Snapshot-bound `Locator`), merges `units` per `unitID`, merges `sourceRoles`
  per `sourceID`, and selects `activeGoal`/`currentUnitID`/`currentPlanStepID`
  by newest `lastActiveAt`.
- **Annotations**: Object-level union; concurrent edits on the same ID resolve
  via `(updatedAt, modifiedByDeviceID)` while preserving `sourceID`/`snapshotID`
  invariants (allowing valid cross-space reassignment when `detachSourceFromSpace`
  moves an unshared source's annotations).
- **Annotation Tags**: Offline duplicate `normalized_name` creation converges to
  a canonical tag ID and remaps tag links cleanly without SQLite UNIQUE failures.
- **Immutable Snapshots & Blobs**: Deduplicated by `digest`. Single files upload
  directly as `CKAsset`; directory / web-snapshot containers archive into
  deterministic sorted ZIPs via `ZIPFoundation` and verify exact tree digest
  after staging extraction.

## Implementation Slices

1. Sync domain contracts (`Sources/OneReader/Domain/SyncModels.swift`) and
   Database Schema v15 (`Sources/OneReader/Persistence/SyncPersistence.swift`).
2. Atomic local mutation change-tracking hooks across `ManagedLibrary`,
   `ReaderPersistence`, `DeskLifecyclePersistence`, `CapturePersistence`, and
   `NotesPersistence`.
3. `SnapshotBlobArchiver` (pack/unpack, zip-slip/symlink/capacity guards,
   SHA-256 & tree-digest verification) and `SyncMergeEngine` (topological apply,
   deferred-dependency queue, per-source progress merge, tag collision merge,
   post-sync FTS rebuild trigger).
4. `CloudSyncTransport` protocol, `CloudKitEntitlementChecker`,
   `CloudKitRecordCodec`, and real Apple `CKSyncEngine` transport
   (`CloudKitSyncTransport`), plus deterministic `InMemoryCloudSyncTransport`
   for multi-device automated testing.
5. `SyncCoordinator` wired into `AppModel` (startup, foreground `scenePhase`,
   debounced local-edit push, manual sync, account-change handling) and native
   macOS/iOS Sync UI (Library header status pill + Settings 「同步」 tab +
   remote-notification app-delegate hooks).
6. Paid-team CloudKit entitlements plists, `project.yml` CloudKit configuration
   settings, regenerated `OneReader.xcodeproj`, and documentation sync
   (`doc/cloud-sync.md`, `doc/architecture.md`, `doc/apple-platforms.md`,
   `doc/src/README.md`, `doc/README.md`, `README.md`).
7. Comprehensive unit/multi-device integration tests, full `scripts/validate-native.sh`,
   and connected physical iPhone regression verification.

## Verification Gates

- `swift test` passes all existing + new sync tests (schema v14->v15 migration,
  `ReleaseMetadataTests`, codec round-trip & untrusted rejection, blob archiver
  integrity & traversal defense, two-device offline concurrent merge/conflict/
  tombstone/tag-collision/local-only-exclusion/FTS-rebuild tests, coordinator
  lifecycle & entitlement degradation tests).
- `scripts/validate-native.sh` passes (28-pin lock unchanged, doc index, Apple
  metadata, XcodeGen drift, release build, Sandboxed macOS packaging &
  entitlements, universal iPhone/iPad Simulator build).
- Connected physical iPhone (`OneReader-iOSLayoutTests` + `OneReader-iOSUITests`)
  passes with safe entitlement-gated degradation under Personal Team signing.
- Real live CloudKit server round-trip requires a paid Apple Developer Team
  provisioning profile with `iCloud.io.github.zzqDeco.OneReader` enabled; until
  signed with a paid team, live iCloud server acceptance is explicitly marked as
  requiring paid-team provisioning rather than claimed as run.
