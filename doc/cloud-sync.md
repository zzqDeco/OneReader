# Native CloudKit Cross-Device Sync

OneReader provides opt-in, local-first cross-device synchronization between
macOS, iPhone, and iPad using Apple's native `CloudKit` (`CKSyncEngine`) in the
user's private iCloud database (`OneReaderLibraryZone`).

Core reading, annotations, local OCR, and Notes Center remain 100% offline
without an iCloud account. Signing out of iCloud or disabling sync never removes
local documents, annotations, or reading progress.

## Architecture and Schema v15

Database migration `v15-cloudkit-sync` adds device-local sync bookkeeping inside
`Library.sqlite` (current database schema version is `17` after `v16-ocr-foreign-key-cascade`
and `v17-index-hygiene-and-notes-fts`):

- `sync_metadata`: per-Library device UUID, opt-in toggle (`sync_enabled`,
  default `false`), opaque `CKSyncEngine.State.Serialization`, last sync
  timestamps, and last error text.
- `sync_record_versions`: archived `CKRecord` system fields (`recordChangeTag`)
  for optimistic concurrency plus `(updated_at, device_id, content_hash)`.
- `sync_pending_changes`: transactional outbox with per-mutation `mutation_token`
  compare-and-clear semantics (preserving edits made while an upload is in
  flight), populated atomically inside local write transactions and refilled
  across bounded tranches until drained.
- `sync_tombstones`: deletion records preventing stale offline edits from
  resurrecting deleted Spaces, Sources, memberships, annotations, tags, or tag
  links; preserved and re-enqueued across sync-state rebuilds.
- `sync_blob_states`: SHA-256 deduplicated tracking of immutable managed
  Snapshot `CKAsset` uploads and downloads, including retryable failure tracking
  so transient install failures (such as temporary low disk space) automatically
  re-fetch immutable blobs on subsequent syncs.
- `sync_deferred_records`: dependency buffer holding child records (including
  multi-source `ReadingProgress` waiting on missing Space memberships) until
  required parents materialize.
- `sync_tag_aliases`: persistent alias table mapping converged duplicate
  `AnnotationTag.normalized_name` IDs to their canonical local tag ID across
  separate fetch batches.

## Synced Scope vs Local-Only Boundary

Synced record types in `OneReaderLibraryZone`:

| Record type | Scope |
| --- | --- |
| `ORReadingSpace` | Space title, favorite, organization state (`inbox`/`reading`/`read`/`archived`), timestamps |
| `ORSource` | Source metadata, favorite, latest Snapshot pointer |
| `ORSnapshot` | Immutable Snapshot metadata and canonical relative path |
| `ORSnapshotBlob` | Content-addressed immutable file or sorted directory ZIP (`CKAsset`), deduplicated globally by `digest` |
| `ORSpaceSource` | Space-to-Source membership and ordering |
| `ORReadingProgress` | Field-level per-Source `SourcePosition`, per-Unit `UnitProgress`, `sourceRoles`, and reading goal |
| `ORReadingHistory` | Revision-bound reading history entries |
| `ORAnnotation` | Bookmarks, highlights, and notes with immutable `sourceID`/`snapshotID` + `Locator` |
| `ORAnnotationTag` / `ORAnnotationTagLink` | Tag catalog (with offline `normalized_name` collision convergence) and annotation links |

Strictly local-only (never uploaded to CloudKit):

- `provider_profiles` and Keychain API secrets;
- `remote_provider_disclosures` and `space_provider_overrides`;
- `source_access_bookmarks` (OS security-scoped file bookmarks);
- `agent_runs`, transcripts, context snapshots, metrics, and artifacts;
- `capture_jobs` and Share Extension staging payloads;
- `reading_graphs`, `reading_plans`, and device-local graph-route activation
  fields (`ReadingProgress.graphVersion`, `currentUnitID`, `currentPlanStepID`)
  so generated graphs and frozen plans remain device-local and require explicit
  local adoption;
- `observations`, `adapter_plans`, `active_adapter_plans`, `search_documents`,
  and `Derived/` FTS5 indexes (automatically rebuilt locally after synced
  Snapshots materialize on disk).

## Untrusted Payload Verification & Conflict Policy

Every incoming `CKRecord` and `CKAsset` is treated as untrusted data:

- `CloudKitRecordCodec` validates record prefixes, types, schema versions,
  metadata size limits (1 MiB), and `CKAsset` presence.
- `SnapshotBlobArchiver` checks archive SHA-256, rejects symlinks, absolute
  paths, and `..` traversal, enforces storage capacity and 512 MiB / 20,000
  entry limits, and recomputes the exact content or sorted directory-tree digest
  using `LocalSourceInspector.verifySyncedContainer` before promoting staged
  bytes into `Sources/<prefix>/<digest>/`.
- `SyncMergeEngine` merges `ReadingProgress` per `sourceID` and per `unitID`
  (never overwriting an entire Space JSON blob blindly or applying a positional
  `Locator` across mismatched `snapshotID` revisions), converges duplicate
  offline `AnnotationTag.normalized_name` creations deterministically, and
  enforces deletion precedence via `sync_tombstones`.

## Paid Apple Developer Team Activation & Safe Degradation

Apple's `CloudKit` (`com.apple.developer.icloud-services`) and silent push
(`aps-environment`) entitlements require a paid Apple Developer Program Team and
matching provisioning profiles.

- Default ad-hoc macOS Developer Preview and Personal Team iOS builds keep
  `ONEREADER_CLOUDKIT_ENABLED=NO` and standard Sandbox/App-Group entitlements.
  `CloudKitEntitlementChecker` verifies the running binary before instantiating
  `CKContainer`, degrading safely to offline mode with an explicit explanation
  in Settings -> 「同步」 and the Library toolbar status indicator.
- To enable live CloudKit locally in Xcode with a paid Apple Developer Team
  (without committing any Team ID), run:

```bash
scripts/setup-local-signing.sh --team <PAID_TEAM_ID>
```

  This writes gitignored `Config/Local.xcconfig` (included optionally by
  `Config/Base.xcconfig`) with `CODE_SIGN_STYLE = Automatic`,
  `ONEREADER_CLOUDKIT_ENABLED = YES`, and the development CloudKit entitlements.
  Both `Resources/OneReader-CloudKit.entitlements` (macOS) and
  `Resources/OneReader-iOS-CloudKit.entitlements` (iOS/iPadOS) explicitly
  declare `com.apple.developer.icloud-container-environment = Development` so
  macOS `cloudd` and iOS target the same CloudKit Development environment during
  local runs. For direct `codesign` macOS Developer ID packaging
  (`scripts/package-app.sh` with `ONEREADER_MACOS_PROVISIONING_PROFILE`) or
  manual-signing distribution builds, use
  `Resources/OneReader-CloudKit-Production.entitlements` (macOS) and
  `Resources/OneReader-iOS-CloudKit-Production.entitlements` (iOS/iPadOS); for
  Xcode Automatic Signing TestFlight / App Store archives (`scripts/export-appstore.sh`),
  the base CloudKit entitlements are used during `archive` and automatically
  promoted to `Production` / `production` during `-exportArchive`. Always deploy
  the CloudKit container schema to Production in CloudKit Console before shipping
  production builds.

- During explicit lifecycle and manual syncs (`SyncCoordinator.syncNow()`),
  `CloudKitSyncTransport` pairs `CKSyncEngine.fetchChanges()` with a direct
  incremental `CKDatabase.recordZoneChanges(inZoneWith:since:)` delta pull
  backed by a persisted per-zone `CKServerChangeToken` in `sync_metadata`. This
  guarantees cold starts, foreground activations, and manual 「立即同步」 pulls
  always observe remote changes even if best-effort APNs silent pushes were
  missed while the app was closed or offline.

- To run a repeatable, opt-in live `Mac → iCloud → physical iPhone → iCloud → Mac`
  round-trip acceptance verification against `iCloud.io.github.zzqDeco.OneReader`
  (covering all 10 `OR*` record types and `CKAsset` SHA-256 verification inside
  an ephemeral `OneReaderLiveAcceptance_<RUN_ID>` zone deleted automatically on
  teardown, leaving `OneReaderLibraryZone` and `~/Library/Application Support/OneReader`
  untouched):

```bash
scripts/verify-live-cloudkit-sync.sh
```

- Explicit command-line overrides remain supported:

```bash
# macOS (paid Team, Development)
xcodebuild -project OneReader.xcodeproj -scheme OneReader-macOS \
  DEVELOPMENT_TEAM=<PAID_TEAM_ID> \
  CODE_SIGN_STYLE=Automatic \
  ONEREADER_MACOS_ENTITLEMENTS=Resources/OneReader-CloudKit.entitlements \
  ONEREADER_CLOUDKIT_CONTAINER_ID=iCloud.io.github.zzqDeco.OneReader \
  build

# iOS / iPadOS (paid Team, Development)
xcodebuild -project OneReader.xcodeproj -scheme OneReader-iOS \
  DEVELOPMENT_TEAM=<PAID_TEAM_ID> \
  CODE_SIGN_STYLE=Automatic \
  ONEREADER_IOS_ENTITLEMENTS=Resources/OneReader-iOS-CloudKit.entitlements \
  ONEREADER_CLOUDKIT_ENABLED=YES \
  ONEREADER_CLOUDKIT_CONTAINER_ID=iCloud.io.github.zzqDeco.OneReader \
  build
```

See [Native CloudKit sync plan](../plan/cloudkit-sync.plan.md) for current
validation gates and rollout boundaries.
