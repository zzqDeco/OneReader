# Sync Subsystem

Owns native CloudKit (`CKSyncEngine`) cross-device synchronization and local
conflict-safe replication boundaries across:

- `Sources/OneReader/Domain/SyncModels.swift`: shared record keys, envelopes,
  payload contracts, blob state, availability, and status snapshots.
- `Sources/OneReader/Persistence/SyncPersistence.swift`: Database Schema v15
  migration (`sync_metadata`, `sync_record_versions`, `sync_pending_changes`
  with `mutation_token`, `sync_tombstones`, `sync_blob_states` with retryable
  status, `sync_deferred_records`, `sync_tag_aliases`), transactional local
  outbox capture, and initial full-Library backfill.
- `Sources/OneReader/Sync/SnapshotBlobArchiver.swift`: SHA-256 deduplicated
  single-file and sorted-ZIP `CKAsset` packing/unpacking with path-traversal,
  symlink, capacity, and cryptographic digest verification.
- `Sources/OneReader/Sync/SyncMergeEngine.swift`: topological remote batch
  application, deferred-dependency buffering, per-source `ReadingProgress`
  merge, offline `AnnotationTag.normalized_name` convergence, and tombstone
  enforcement.
- `Sources/OneReader/Sync/CloudKitRecordCodec.swift`: strict `SyncEnvelope` <->
  `CKRecord` serialization preserving archived `CKRecord` system fields
  (`recordChangeTag`).
- `Sources/OneReader/Sync/CloudSyncTransport.swift`: `CloudSyncTransport`
  protocol, inert `DisabledCloudSyncTransport` for isolated test/preview
  Libraries, and safe runtime `CloudKitEntitlementChecker` (including iOS
  Simulator exclusion and structured CMS `<plist>` `Entitlements` parsing).
  Deterministic `InMemoryCloudSyncServer` and `InMemoryCloudSyncTransport`
  test doubles live in `Tests/OneReaderTests/Support/InMemoryCloudSyncTransport.swift`.
- `Sources/OneReader/Sync/CloudKitSyncTransport.swift`: Apple `CKSyncEngine` +
  `CKSyncEngineDelegate` implementation bound to `OneReaderLibraryZone` in the
  user's private iCloud database, paired with a persisted per-zone
  `CKServerChangeToken` incremental `recordZoneChanges(inZoneWith:since:)` pull
  during explicit `syncNow()` runs so cold starts, foreground activations, and
  manual syncs recover missed best-effort APNs silent pushes.
- `Sources/OneReader/Sync/LiveCloudKitAcceptanceHarness.swift`: `#if DEBUG`-only
  isolated ephemeral-zone (`OneReaderLiveAcceptance_<runID>`) Mac ↔ physical
  iPhone round-trip acceptance harness invoked by
  `scripts/verify-live-cloudkit-sync.sh` and
  `Tests/OneReaderiOSTests/LiveCloudKitCrossDeviceTests.swift`.
- `Sources/OneReader/Sync/SyncCoordinator.swift` and
  `Sources/OneReader/App/AppModel+Sync.swift`: startup, foreground, silent-push,
  debounced local-edit, and manual sync orchestration plus automatic local
  adapter/FTS rebuild after synced Snapshots materialize.
- `Sources/OneReader/UI/Settings/CloudSyncSettingsView.swift`: native macOS/iOS Sync
  settings and status surface.

## Invariants

- Never instantiate `CKContainer` unless `CloudKitEntitlementChecker` confirms
  valid binary entitlements and container ID.
- Never upload Provider secrets, local file access bookmarks, capture staging,
  Agent audit/session tables, or rebuildable FTS indexes.
- Never commit an unverified synced Snapshot blob or rewrite a positional
  `Locator` onto a mismatched `snapshotID`.
